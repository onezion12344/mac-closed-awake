import AppKit
import Foundation

public struct CleanupCandidate: Equatable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    /// Only a cache the owning tool can rebuild is ever deleted by us.
    public let cleanPath: String?

    public var cleanable: Bool { cleanPath != nil }

    public init(id: String, name: String, path: String, cleanPath: String? = nil) {
        self.id = id
        self.name = name
        self.path = path
        self.cleanPath = cleanPath
    }
}

public struct CleanupItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let kb: Int64
    public let cleanable: Bool

    public var size: String { DiskCleanup.format(kb: kb) }

    public init(id: String, name: String, path: String, kb: Int64, cleanable: Bool) {
        self.id = id
        self.name = name
        self.path = path
        self.kb = kb
        self.cleanable = cleanable
    }
}

public enum CleanupError: LocalizedError {
    case unknownCandidate
    case outsideHome
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unknownCandidate: return "Not a cleanable cache."
        case .outsideHome: return "Refusing to delete outside your home folder."
        case .failed(let detail): return detail
        }
    }
}

/// Same static list as the frozen 1.12 app. The renderer never supplies a
/// path: deletion is driven by an id from this list, resolved and confined to
/// the home directory.
public enum DiskCleanup {
    public static let candidates: [CleanupCandidate] = [
        CleanupCandidate(
            id: "wechat",
            name: "WeChat (微信 cache & downloads)",
            path: "~/Library/Containers/com.tencent.xinWeChat"
        ),
        CleanupCandidate(
            id: "qq",
            name: "QQ container",
            path: "~/Library/Containers/com.tencent.qq"
        ),
        CleanupCandidate(
            id: "edge",
            name: "Microsoft Edge",
            path: "~/Library/Application Support/Microsoft Edge"
        ),
        CleanupCandidate(
            id: "notion",
            name: "Notion cache",
            path: "~/Library/Application Support/Notion"
        ),
        CleanupCandidate(
            id: "docker",
            name: "Docker containers",
            path: "~/Library/Containers/com.docker.docker"
        ),
        CleanupCandidate(id: "colima", name: "Colima VM", path: "~/.colima"),
        CleanupCandidate(id: "ollama", name: "Ollama models", path: "~/.ollama"),
        CleanupCandidate(
            id: "brew",
            name: "Homebrew cache",
            path: "~/Library/Caches/Homebrew",
            cleanPath: "~/Library/Caches/Homebrew"
        ),
        CleanupCandidate(
            id: "pnpm",
            name: "pnpm store",
            path: "~/Library/pnpm",
            cleanPath: "~/Library/pnpm"
        ),
        CleanupCandidate(
            id: "npm",
            name: "npm cache",
            path: "~/.npm",
            cleanPath: "~/.npm/_cacache"
        ),
        CleanupCandidate(
            id: "pip",
            name: "pip cache",
            path: "~/.cache/pip",
            cleanPath: "~/.cache/pip"
        ),
        CleanupCandidate(
            id: "caches",
            name: "User Caches",
            path: "~/Library/Caches",
            cleanPath: "~/Library/Caches"
        ),
        CleanupCandidate(
            id: "logs",
            name: "System logs (older)",
            path: "~/Library/Logs/DiagnosticReports",
            cleanPath: "~/Library/Logs/DiagnosticReports"
        ),
    ]

    public static func format(kb: Int64) -> String {
        if kb >= 1_048_576 { return String(format: "%.1f GB", Double(kb) / 1_048_576) }
        if kb >= 1_024 { return String(format: "%.1f MB", Double(kb) / 1_024) }
        return "\(kb) KB"
    }

    public static func expand(_ path: String, home: URL) -> URL {
        if path.hasPrefix("~/") {
            return home.appendingPathComponent(String(path.dropFirst(2)))
        }
        return URL(fileURLWithPath: path)
    }

    /// Sizes are measured with `du -sk` in parallel waves of four, the same
    /// budget 1.12 used so one slow container cannot freeze the panel.
    public static func scan(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        candidates: [CleanupCandidate] = candidates
    ) async -> [CleanupItem] {
        let existing = candidates.filter {
            FileManager.default.fileExists(atPath: expand($0.path, home: home).path)
        }
        var items: [CleanupItem] = []
        var index = 0
        while index < existing.count {
            let wave = Array(existing[index ..< min(index + 4, existing.count)])
            index += wave.count
            let measured = await withTaskGroup(of: CleanupItem?.self) { group in
                for candidate in wave {
                    let url = expand(candidate.path, home: home)
                    group.addTask {
                        guard let kb = await duKB(url) else { return nil }
                        return CleanupItem(
                            id: candidate.id,
                            name: candidate.name,
                            path: url.path,
                            kb: kb,
                            cleanable: candidate.cleanable
                        )
                    }
                }
                var results: [CleanupItem] = []
                for await item in group {
                    if let item { results.append(item) }
                }
                return results
            }
            items.append(contentsOf: measured)
        }
        return items.sorted { $0.kb > $1.kb }
    }

    /// Returns the number of kilobytes that existed before deletion.
    public static func delete(
        id: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> Int64 {
        guard let candidate = candidates.first(where: { $0.id == id }),
              let cleanPath = candidate.cleanPath
        else { throw CleanupError.unknownCandidate }

        let real = expand(cleanPath, home: home)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let homeReal = home.resolvingSymlinksInPath().standardizedFileURL
        guard real.path != homeReal.path,
              real.path.hasPrefix(homeReal.path + "/")
        else { throw CleanupError.outsideHome }

        let freed = duKBSync(real) ?? 0
        do {
            try FileManager.default.removeItem(at: real)
        } catch {
            throw CleanupError.failed(error.localizedDescription)
        }
        return freed
    }

    /// `purge` only empties the disk buffer cache; anonymous memory and swap
    /// are untouched. macOS has no API to push a process out of memory.
    public static func purgeCaches() async -> Result<String, CleanupError> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = [
                    "-e",
                    "do shell script \"/usr/sbin/purge\" with administrator privileges",
                ]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: .failure(.failed(error.localizedDescription)))
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let text = String(decoding: data, as: UTF8.self)
                if process.terminationStatus == 0 {
                    continuation.resume(returning: .success(text))
                } else {
                    continuation.resume(
                        returning: .failure(.failed(text.isEmpty ? "purge failed" : text))
                    )
                }
            }
        }
    }

    // MARK: - du

    private static func duKB(_ url: URL) async -> Int64? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: duKBSync(url))
            }
        }
    }

    private static func duKBSync(_ url: URL) -> Int64? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        process.arguments = ["-sk", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let deadline = Date().addingTimeInterval(8)
        while process.isRunning && Date() < deadline {
            usleep(50_000)
        }
        if process.isRunning {
            process.terminate()
            usleep(100_000)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let output = String(decoding: data, as: UTF8.self)
        guard let token = output.split(whereSeparator: { $0.isWhitespace }).first,
              let kb = Int64(token)
        else { return nil }
        return kb
    }
}
