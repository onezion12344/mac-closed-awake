import Darwin
import Foundation

/// The harnesses this build recognises. Detection is an exact basename
/// allowlist, so `opencode-cli` is a different binary and stays a plain
/// process row; `claude.exe` counts as `claude` because harnesses launched
/// through a Windows shim keep their name once the extension is stripped.
public enum AgentHarness: String, Codable, CaseIterable, Sendable {
    case claude
    case codex
    case opencode
    case unknown

    public static let detected: [AgentHarness] = [.claude, .codex, .opencode]

    public var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .opencode: return "OpenCode"
        case .unknown: return "Unknown"
        }
    }

    public static func detect(executablePath: String) -> AgentHarness? {
        var name = (executablePath as NSString).lastPathComponent.lowercased()
        if name.hasSuffix(".exe") { name.removeLast(4) }
        guard let harness = AgentHarness(rawValue: name), harness != .unknown else {
            return nil
        }
        return harness
    }
}

/// One agent run: the harness root plus every descendant at sample time.
///
/// `id` is `"<rootPid>:<startSeconds>"`, so a recycled pid from a later launch
/// cannot inherit a rule aimed at the old session. `cpu` is deliberately 0 in
/// this slice — the memory panel already computes CPU deltas, and a second
/// sampler here would need its own previous-reading state for no UI gain yet.
public struct AgentSession: Identifiable, Equatable, Sendable {
    public let id: String
    public let rootPid: pid_t
    public let startedAt: Date?
    public let harness: AgentHarness
    public let executable: String
    public let projectPath: String
    public let projectName: String
    /// The outermost app that launched this session — Orca, Terminal, iTerm,
    /// VS Code. A bare launchd job has no app; it is labelled "launchd".
    public let sourceName: String
    public let sourceBundleId: String?
    public let pids: [pid_t]
    public let cpu: Double
    public let memoryMB: Int

    public init(
        id: String,
        rootPid: pid_t,
        startedAt: Date?,
        harness: AgentHarness,
        executable: String,
        projectPath: String,
        projectName: String,
        sourceName: String = "launchd",
        sourceBundleId: String? = nil,
        pids: [pid_t],
        cpu: Double,
        memoryMB: Int
    ) {
        self.id = id
        self.rootPid = rootPid
        self.startedAt = startedAt
        self.harness = harness
        self.executable = executable
        self.projectPath = projectPath
        self.projectName = projectName
        self.sourceName = sourceName
        self.sourceBundleId = sourceBundleId
        self.pids = pids
        self.cpu = cpu
        self.memoryMB = memoryMB
    }

    public static func identifier(rootPid: pid_t, startedAt: Date?) -> String {
        let seconds = Int64(startedAt?.timeIntervalSince1970 ?? 0)
        return "\(rootPid):\(seconds)"
    }
}

/// Path handling shared by discovery and project rules. Rules are keyed by
/// the canonical cwd, never by a display name: two checkouts can share a
/// last path component, and `..` in a hand-edited rule must not create a
/// second spelling of the same project.
public enum AgentProjectPath {
    public static func canonical(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var result = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result
    }

    public static func name(for path: String) -> String {
        guard !path.isEmpty else { return "" }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }

    /// Prefix matching is path-component aware: `/repo/a` covers `/repo/a` and
    /// `/repo/a/sub`, but never `/repo/ab`.
    public static func matches(rule value: String, path: String) -> Bool {
        guard !value.isEmpty, !path.isEmpty else { return false }
        return path == value || path.hasPrefix(value + "/")
    }
}

public protocol ProcessCwdReading: Sendable {
    func cwd(of pid: pid_t) -> String?
}

/// The current working directory from the kernel, not from `lsof`. This is
/// the process's `pvi_cdir`, so it follows `chdir` and is available without
/// any extra tool or permission.
public struct LibprocProcessCwd: ProcessCwdReading {
    public init() {}

    public func cwd(of pid: pid_t) -> String? {
        guard pid > 1 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else {
            return nil
        }
        var path = info.pvi_cdir.vip_path
        let text = withUnsafePointer(to: &path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                String(cString: $0)
            }
        }
        return text.isEmpty ? nil : text
    }
}

public protocol AgentSessionReading: Sendable {
    func sessions() -> [AgentSession]
}

/// Finds harness roots in the live process table and groups each one with its
/// descendants. Only the topmost process of a harness tree is a session: a
/// wrapper `claude` that execs another `claude` (or a re-exec after an
/// update) must not produce two overlapping sessions that fight over the same
/// pids.
public struct LibprocAgentSessionReader: AgentSessionReading {
    private let listing: ProcessListing
    private let tree: ProcessTreeReading
    private let cwd: ProcessCwdReading
    private let environment: ProcessEnvironmentReading

    public init(
        listing: ProcessListing = LibprocProcessListing(),
        tree: ProcessTreeReading = LibprocProcessTree(),
        cwd: ProcessCwdReading = LibprocProcessCwd(),
        environment: ProcessEnvironmentReading = LibprocProcessEnvironment()
    ) {
        self.listing = listing
        self.tree = tree
        self.cwd = cwd
        self.environment = environment
    }

    public func sessions() -> [AgentSession] {
        var records: [pid_t: ProcessRecord] = [:]
        for pid in listing.allPids() where pid > 1 {
            // One libproc read per pid, the same pass the Sampler makes. The
            // records are reused for harness detection and memory totals.
            if let record = listing.record(for: pid) {
                records[pid] = record
            }
        }

        var harnessByPid: [pid_t: AgentHarness] = [:]
        for (pid, record) in records where !record.path.isEmpty {
            if let harness = AgentHarness.detect(executablePath: record.path) {
                harnessByPid[pid] = harness
            }
        }
        guard !harnessByPid.isEmpty else { return [] }

        var roots: [pid_t] = []
        for (pid, harness) in harnessByPid {
            if hasHarnessAncestor(pid: pid, harness: harness, harnessByPid: harnessByPid) {
                continue
            }
            roots.append(pid)
        }

        return roots.compactMap { root -> AgentSession? in
            guard let record = records[root], let harness = harnessByPid[root] else {
                return nil
            }
            let pids = tree.descendants(of: root).sorted()
            let projectPath = AgentProjectPath.canonical(cwd.cwd(of: root) ?? "")
            let source = sourceApp(pid: root, records: records, projectPath: projectPath)
            let bytes = pids.reduce(UInt64(0)) { total, pid in
                total &+ (records[pid]?.footprintBytes ?? 0)
            }
            return AgentSession(
                id: AgentSession.identifier(rootPid: root, startedAt: record.startedAt),
                rootPid: root,
                startedAt: record.startedAt,
                harness: harness,
                executable: record.path,
                projectPath: projectPath,
                projectName: AgentProjectPath.name(for: projectPath),
                sourceName: source.name,
                sourceBundleId: source.bundleId,
                pids: pids,
                cpu: 0,
                memoryMB: Int((Double(bytes) / 1_048_576).rounded())
            )
        }
        .sorted { lhs, rhs in
            let left = lhs.startedAt ?? .distantPast
            let right = rhs.startedAt ?? .distantPast
            if left != right { return left < right }
            return lhs.rootPid < rhs.rootPid
        }
    }

    /// The app that owns the terminal/session. Orca detaches its agents, so
    /// the parent is launchd even though Orca launched them; the environment
    /// and the Orca project path are checked before the ancestor walk.
    private func sourceApp(
        pid: pid_t,
        records: [pid_t: ProcessRecord],
        projectPath: String
    ) -> (name: String, bundleId: String?) {
        let env = environment.environment(of: pid)
        if !env.isEmpty {
            if env.keys.contains(where: { $0.hasPrefix("ORCA") })
                || env["TERM_PROGRAM"]?.lowercased() == "orca" {
                return ("Orca", "com.stablyai.orca")
            }
            if let term = env["TERM_PROGRAM"]?.lowercased() {
                if let known = Self.knownTerminals[term] { return known }
            }
            if let bundle = env["__CFBundleIdentifier"], !bundle.isEmpty {
                if let known = Self.knownApplications[bundle] { return known }
                return (bundle, bundle)
            }
        }

        // Orca keeps its worktrees under ~/orca/projects. The path is a
        // reliable second signal when the environment has been scrubbed.
        if projectPath.contains("/orca/projects/") {
            return ("Orca", "com.stablyai.orca")
        }

        var candidates: [String] = []
        if let record = records[pid] { candidates.append(record.path) }
        var current = pid
        var seen: Set<pid_t> = [pid]
        for _ in 0 ..< 32 {
            guard let parent = listing.parent(of: current),
                  parent > 1,
                  !seen.contains(parent)
            else { break }
            if let record = records[parent] { candidates.append(record.path) }
            seen.insert(parent)
            current = parent
        }
        for path in candidates {
            guard let bundlePath = BundleIdentity.bundlePath(forProcessPath: path) else {
                continue
            }
            var name = (bundlePath as NSString).lastPathComponent
            if name.hasSuffix(".app") { name.removeLast(4) }
            return (name.isEmpty ? "app" : name, BundleIdentity.bundleId(bundlePath: bundlePath))
        }
        return ("launchd", nil)
    }

    /// Host names emitted by the common terminals. Bundle ids are the same
    /// identity the app rules use, so the Source column can link them later.
    private static let knownTerminals: [String: (String, String?)] = [
        "apple_terminal": ("Terminal", "com.apple.Terminal"),
        "iterm.app": ("iTerm2", "com.googlecode.iterm2"),
        "vscode": ("Visual Studio Code", "com.microsoft.VSCode"),
        "warpterminal": ("Warp", "dev.warp.Warp-Stable"),
        "ghostty": ("Ghostty", "com.mitchellh.ghostty"),
        "wezterm": ("WezTerm", "com.github.wez.wezterm"),
        "kitty": ("kitty", "net.kovidgoyal.kitty"),
        "alacritty": ("Alacritty", "org.alacritty"),
        "hyper": ("Hyper", "co.zeit.hyper"),
        "orca": ("Orca", "com.stablyai.orca"),
        "tmux": ("tmux", nil),
    ]

    private static let knownApplications: [String: (String, String?)] = [
        "com.stablyai.orca": ("Orca", "com.stablyai.orca"),
        "com.apple.Terminal": ("Terminal", "com.apple.Terminal"),
        "com.googlecode.iterm2": ("iTerm2", "com.googlecode.iterm2"),
        "com.microsoft.VSCode": ("Visual Studio Code", "com.microsoft.VSCode"),
        "com.microsoft.VSCodeInsiders": ("Visual Studio Code", "com.microsoft.VSCodeInsiders"),
        "dev.warp.Warp-Stable": ("Warp", "dev.warp.Warp-Stable"),
        "com.mitchellh.ghostty": ("Ghostty", "com.mitchellh.ghostty"),
        "com.github.wez.wezterm": ("WezTerm", "com.github.wez.wezterm"),
        "net.kovidgoyal.kitty": ("kitty", "net.kovidgoyal.kitty"),
        "org.alacritty": ("Alacritty", "org.alacritty"),
        "co.zeit.hyper": ("Hyper", "co.zeit.hyper"),
    ]

    private func hasHarnessAncestor(
        pid: pid_t,
        harness: AgentHarness,
        harnessByPid: [pid_t: AgentHarness]
    ) -> Bool {
        var seen: Set<pid_t> = [pid]
        var current = pid
        for _ in 0 ..< 32 {
            guard let parent = listing.parent(of: current),
                  parent > 1,
                  !seen.contains(parent)
            else { return false }
            if harnessByPid[parent] == harness { return true }
            seen.insert(parent)
            current = parent
        }
        return false
    }
}
