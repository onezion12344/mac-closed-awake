import Darwin
import Foundation

/// Reads a same-uid process's environment through `KERN_PROCARGS2`.
///
/// Orca starts agent sessions detached, so their process parent is launchd,
/// not Orca. The environment still names the host (`TERM_PROGRAM`,
/// `__CFBundleIdentifier`, `ORCA_*`), which is what the Source column needs.
/// Reading another user's environment is not permitted and returns empty.
public protocol ProcessEnvironmentReading: Sendable {
    func environment(of pid: pid_t) -> [String: String]
}

public struct LibprocProcessEnvironment: ProcessEnvironmentReading {
    public init() {}

    public func environment(of pid: pid_t) -> [String: String] {
        guard pid > 1 else { return [:] }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else {
            return [:]
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else {
            return [:]
        }

        var index = 4
        func nextString() -> String? {
            guard index < size else { return nil }
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            guard index < size else { return nil }
            let bytes = buffer[start ..< index]
            index += 1 // skip NUL
            return String(bytes: bytes, encoding: .utf8)
        }

        // The first four bytes are argc. Then the executable path, argv
        // strings, and finally the environment. Empty padding NULs can appear
        // between argv and env, so skip them before collecting KEY=VALUE.
        let argc = buffer.withUnsafeBytes { raw -> Int in
            Int(raw.load(as: Int32.self))
        }
        _ = nextString()
        for _ in 0 ..< max(0, argc) { _ = nextString() }
        while index < size, buffer[index] == 0 { index += 1 }

        var result: [String: String] = [:]
        while let entry = nextString() {
            guard let equals = entry.firstIndex(of: "=") else { continue }
            let key = String(entry[..<equals])
            let value = String(entry[entry.index(after: equals)...])
            if !key.isEmpty { result[key] = value }
        }
        return result
    }
}
