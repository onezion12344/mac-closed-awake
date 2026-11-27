import Darwin
import Foundation

/// Runs privileged or launchd commands. Injected so the installer's ordering,
/// rollback and sudoers content can be tested without touching the real system.
public protocol HelperCommandRunning: Sendable {
    func run(_ executable: String, _ arguments: [String]) -> CommandResult
}

public struct CommandResult: Equatable, Sendable {
    public var status: Int32
    public var output: String

    public init(status: Int32, output: String) {
        self.status = status
        self.output = output
    }

    public var ok: Bool { status == 0 }
}

public struct ProcessCommandRunner: HelperCommandRunning {
    public init() {}

    public func run(_ executable: String, _ arguments: [String]) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        // One pipe for both streams. Reading two pipes sequentially can
        // deadlock when the child fills the one we are not draining.
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
        } catch {
            return CommandResult(status: -1, output: error.localizedDescription)
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return CommandResult(status: process.terminationStatus, output: text)
    }
}

public struct HelperInstallOutcome: Equatable, Sendable {
    public var ok: Bool
    public var message: String

    public init(ok: Bool, message: String) {
        self.ok = ok
        self.message = message
    }
}

/// Installs the compiled helper as a user LaunchAgent and provisions the two
/// passwordless rules it needs. Nothing here needs root except the sudoers
/// files, which are validated by `visudo -cf` before they are moved into place
/// and never overwrite an existing unrelated file.
public struct HelperInstaller: Sendable {
    public static let currentLabel = "com.mca.helper.v3"
    public static let previousLabel = "com.mca.helper.v2"
    public static let legacyLabel = "com.mca.helper"
    public static let pmsetSudoers = "/etc/sudoers.d/mac-closed-awake-native-pmset"
    public static let shutdownSudoers = "/etc/sudoers.d/mac-closed-awake-shutdown"

    public let home: URL
    public let runner: HelperCommandRunning
    public let uid: uid_t
    /// Reads one STATUS reply from a socket path. Injected in tests so they
    /// never touch the live helper socket.
    public let probe: @Sendable (String) -> String?
    /// Spawns the candidate helper on a private socket and returns whether it
    /// answered STATUS. Injected in tests; the default runs the real binary.
    private let verifyCandidate: (@Sendable (URL, String) -> Bool)?

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        runner: HelperCommandRunning = ProcessCommandRunner(),
        uid: uid_t = getuid(),
        probe: @escaping @Sendable (String) -> String? = { HelperInstaller.statusOverSocket($0) },
        verifyCandidate: (@Sendable (URL, String) -> Bool)? = nil
    ) {
        self.home = home
        self.runner = runner
        self.uid = uid
        self.probe = probe
        self.verifyCandidate = verifyCandidate
    }

    public var helperURL: URL {
        home.appendingPathComponent(".mca/mca-helper", isDirectory: false)
    }

    public var launchAgentURL: URL {
        home.appendingPathComponent("Library/LaunchAgents/\(Self.currentLabel).plist", isDirectory: false)
    }

    public var previousAgentURL: URL {
        home.appendingPathComponent("Library/LaunchAgents/\(Self.previousLabel).plist", isDirectory: false)
    }

    // MARK: - Sudoers

    /// True when the helper's `sudo -n pmset` already works. The probe asks
    /// about the exact calls the helper makes, not the bare binary:
    /// `sudo -l` matches arguments literally, so a rule granting only
    /// `pmset -a lowpowermode 1` would otherwise look sufficient while
    /// `disablesleep` — the whole point of the app — still fails.
    public func passwordlessPMSetAvailable() -> Bool {
        let sudo = "/usr/bin/sudo"
        let pmset = "/usr/bin/pmset"
        return runner.run(sudo, ["-n", "-l", pmset, "-a", "disablesleep", "1"]).ok
            && runner.run(sudo, ["-n", "-l", pmset, "-a", "lowpowermode", "1"]).ok
            && runner.run(sudo, ["-n", "-l", pmset, "-g"]).ok
    }

    public func passwordlessShutdownAvailable() -> Bool {
        runner.run("/usr/bin/sudo", ["-n", "-l", "/sbin/shutdown"]).ok
    }

    public static func pmsetRule(user: String) -> String {
        "\(user) ALL=(ALL) NOPASSWD: /usr/bin/pmset\n"
    }

    public static func shutdownRule(user: String) -> String {
        "\(user) ALL=(ALL) NOPASSWD: /sbin/shutdown\n"
    }

    /// A sudoers user field is an account name, not shell text. Reject
    /// anything that could broaden the grant (`ALL`, whitespace, commas) even
    /// though base64 protects the payload from shell injection.
    public static func validUser(_ user: String) -> Bool {
        guard !user.isEmpty, user.uppercased() != "ALL" else { return false }
        return user.allSatisfy { character in
            character.isASCII
                && (character.isLetter || character.isNumber || "._-".contains(character))
        }
    }

    /// One admin prompt installs both rules. Each is validated in a private
    /// `mktemp` file first: a malformed sudoers file can lock the machine out
    /// of sudo entirely.
    public func installPrivilegedRules(user: String) -> HelperInstallOutcome {
        guard Self.validUser(user) else {
            return HelperInstallOutcome(
                ok: false,
                message: "Unsupported account name; refusing to write sudoers."
            )
        }
        let pmsetNeed = !passwordlessPMSetAvailable()
        let shutdownNeed = !passwordlessShutdownAvailable()
        guard pmsetNeed || shutdownNeed else {
            return HelperInstallOutcome(ok: true, message: "Passwordless rules already present.")
        }

        var lines: [String] = []
        if pmsetNeed {
            lines.append(contentsOf: ruleInstallScript(
                Self.pmsetRule(user: user),
                destination: Self.pmsetSudoers
            ))
        }
        if shutdownNeed {
            lines.append(contentsOf: ruleInstallScript(
                Self.shutdownRule(user: user),
                destination: Self.shutdownSudoers
            ))
        }
        let script = "set -e\n" + lines.joined(separator: "\n")
        let result = runner.run(
            "/usr/bin/osascript",
            ["-e", "do shell script \(appleScriptLiteral(script)) with administrator privileges"]
        )
        guard result.ok else {
            return HelperInstallOutcome(
                ok: false,
                message: "Administrator approval failed: \(result.output)"
            )
        }
        return HelperInstallOutcome(ok: true, message: "Passwordless rules installed.")
    }

    // MARK: - Files

    public func launchAgentPlist(helperPath: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(Self.currentLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(helperPath)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>ProcessType</key>
            <string>Background</string>
            <key>StandardOutPath</key>
            <string>/tmp/mca-helper.log</string>
            <key>StandardErrorPath</key>
            <string>/tmp/mca-helper.err</string>
        </dict>
        </plist>
        """
    }

    /// Copies the bundled binary into `~/.mca` and writes the LaunchAgent.
    /// The copy lands in a staging file first and is moved into place only
    /// after it is executable, so a failed copy cannot leave a truncated
    /// binary that launchd will run. Quarantine is stripped: the helper is
    /// executed directly, and a copy extracted from a downloaded DMG would
    /// otherwise be blocked on first launch.
    public func installFiles(source: URL) -> HelperInstallOutcome {
        let manager = FileManager.default
        do {
            let attributes = try manager.attributesOfItem(atPath: source.path)
            guard (attributes[.size] as? NSNumber)?.intValue ?? 0 > 0 else {
                return HelperInstallOutcome(ok: false, message: "Bundled helper is empty.")
            }
            try manager.createDirectory(
                at: helperURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try manager.createDirectory(
                at: launchAgentURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let staging = helperURL.appendingPathExtension("new")
            try? manager.removeItem(at: staging)
            try manager.copyItem(at: source, to: staging)
            try manager.setAttributes(
                [.posixPermissions: NSNumber(value: 0o755)],
                ofItemAtPath: staging.path
            )
            removexattr(staging.path, "com.apple.quarantine", 0)
            if manager.fileExists(atPath: helperURL.path) {
                _ = try manager.replaceItemAt(helperURL, withItemAt: staging)
            } else {
                try manager.moveItem(at: staging, to: helperURL)
            }
            let plist = launchAgentPlist(helperPath: helperURL.path)
            try plist.write(to: launchAgentURL, atomically: true, encoding: .utf8)
            return HelperInstallOutcome(ok: true, message: "Helper files installed.")
        } catch {
            return HelperInstallOutcome(ok: false, message: error.localizedDescription)
        }
    }

    // MARK: - launchd

    /// Proves the new binary can start and answer STATUS on a private socket
    /// before the working helper is touched. A candidate that fails here never
    /// causes a v2 outage.
    private func candidateAnswers() -> Bool {
        let socket = "/tmp/mca-verify-\(UUID().uuidString.prefix(8)).sock"
        defer { _ = unlink(socket) }
        if let verifyCandidate {
            return verifyCandidate(helperURL, socket)
        }
        return Self.verifyHelper(binary: helperURL, socketPath: socket, probe: probe)
    }

    /// Replaces v2/v1 only after v3 has answered STATUS. If bootstrap still
    /// fails, v2 is enabled and re-bootstrapped, and its failure — not just
    /// the bootstrap error — is reported.
    public func activate() -> HelperInstallOutcome {
        guard FileManager.default.fileExists(atPath: helperURL.path) else {
            return HelperInstallOutcome(ok: false, message: "Helper binary is missing.")
        }
        guard candidateAnswers() else {
            return HelperInstallOutcome(
                ok: false,
                message: "New helper did not answer STATUS; the previous helper was left running."
            )
        }

        _ = runner.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(Self.currentLabel)"])
        _ = runner.run("/bin/launchctl", ["enable", "gui/\(uid)/\(Self.currentLabel)"])
        let result = runner.run(
            "/bin/launchctl",
            ["bootstrap", "gui/\(uid)", launchAgentURL.path]
        )
        guard result.ok else {
            _ = runner.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(Self.currentLabel)"])
            let restored = restorePrevious()
            return HelperInstallOutcome(
                ok: false,
                message: "launchctl bootstrap failed: \(result.output). \(restored.message)"
            )
        }

        // The new helper owns the socket. Retire the old agents so they do not
        // come back at login and race for it.
        for label in [Self.previousLabel, Self.legacyLabel] {
            _ = runner.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"])
        }
        return HelperInstallOutcome(ok: true, message: "Helper v3 bootstrapped.")
    }

    /// Persistently disables the v2/v1 labels after v3 has been verified over
    /// the socket. `bootout` alone does not survive a reboot; `disable` does.
    /// The plists stay for a manual rollback.
    public func retireLegacyHelpers() {
        for label in [Self.previousLabel, Self.legacyLabel] {
            _ = runner.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"])
            _ = runner.run("/bin/launchctl", ["disable", "gui/\(uid)/\(label)"])
        }
    }

    public func restorePrevious() -> HelperInstallOutcome {
        _ = runner.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(Self.currentLabel)"])
        guard FileManager.default.fileExists(atPath: previousAgentURL.path) else {
            return HelperInstallOutcome(ok: false, message: "No previous helper to restore.")
        }
        _ = runner.run("/bin/launchctl", ["enable", "gui/\(uid)/\(Self.previousLabel)"])
        let result = runner.run(
            "/bin/launchctl",
            ["bootstrap", "gui/\(uid)", previousAgentURL.path]
        )
        guard result.ok else {
            return HelperInstallOutcome(ok: false, message: "Could not restore v2: \(result.output)")
        }
        // bootstrap success is not the same as the helper answering.
        for _ in 0..<40 {
            if let reply = probe("/tmp/com.mca.helper.sock"), reply == "0" || reply == "1" {
                return HelperInstallOutcome(ok: true, message: "Restored helper v2.")
            }
            usleep(50_000)
        }
        return HelperInstallOutcome(ok: false, message: "v2 bootstrapped but did not answer STATUS.")
    }

    // MARK: - Nuclear

    public func installShutdownRule(user: String) -> HelperInstallOutcome {
        guard Self.validUser(user) else {
            return HelperInstallOutcome(
                ok: false,
                message: "Unsupported account name; refusing to write sudoers."
            )
        }
        guard !passwordlessShutdownAvailable() else {
            return HelperInstallOutcome(ok: true, message: "Shutdown rule already present.")
        }
        let script = """
        set -e
        \(ruleInstallScript(
            Self.shutdownRule(user: user),
            destination: Self.shutdownSudoers
        ).joined(separator: "\n"))
        """
        let result = runner.run(
            "/usr/bin/osascript",
            ["-e", "do shell script \(appleScriptLiteral(script)) with administrator privileges"]
        )
        return HelperInstallOutcome(
            ok: result.ok,
            message: result.ok ? "Shutdown rule installed." : result.output
        )
    }

    public func shutdown(_ restart: Bool) -> CommandResult {
        runner.run("/usr/bin/sudo", ["-n", "/sbin/shutdown", restart ? "-r" : "-h", "now"])
    }

    /// The rule travels base64-encoded: base64's alphabet contains no shell
    /// metacharacter, so an unusual directory-services username cannot break
    /// out of the quoted argument and inject a second sudoers line.
    ///
    /// The temp path comes from `mktemp`, which creates it `O_EXCL` as the
    /// calling user's own file inside a `0700` directory. A fixed name in
    /// `/tmp` would let any local account pre-create it as a symlink, and the
    /// root-run redirect would then truncate whatever it pointed at.
    private func ruleInstallScript(
        _ rule: String,
        destination: String
    ) -> [String] {
        let encoded = Data(rule.utf8).base64EncodedString()
        return [
            "work=$(/usr/bin/mktemp -d /tmp/mca-sudoers.XXXXXXXX)",
            "trap '/bin/rm -rf \"$work\"' EXIT",
            "printf '%s' '\(encoded)' | /usr/bin/base64 -d > \"$work/rule\"",
            "/bin/chmod 0440 \"$work/rule\" && /usr/sbin/chown root:wheel \"$work/rule\"",
            "/usr/sbin/visudo -cf \"$work/rule\"",
            "/usr/bin/install -m 0440 -o root -g wheel \"$work/rule\" \(destination)",
        ]
    }

    /// AppleScript string literal: quoted with backslashes and double quotes
    /// escaped. Without this, a username containing a quote would break out of
    /// the `do shell script` argument.
    private func appleScriptLiteral(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    // MARK: - Socket probes

    /// One STATUS round trip. Returns nil when nothing is listening or the
    /// reply does not arrive within a second.
    public static func statusOverSocket(_ path: String) -> String? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        bytes.withUnsafeBytes { source in
            withUnsafeMutableBytes(of: &address.sun_path) { destination in
                destination.copyMemory(from: source)
            }
        }
        let length = socklen_t(MemoryLayout<sa_family_t>.size + bytes.count)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, length)
            }
        }
        guard connected == 0 else { return nil }
        guard write(fd, "STATUS\n", 7) == 7 else { return nil }

        var buffer = [UInt8](repeating: 0, count: 256)
        let count = read(fd, &buffer, buffer.count)
        guard count > 0 else { return nil }
        return String(decoding: buffer[0..<count], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Starts `binary` on a throwaway socket and waits for STATUS. The process
    /// is killed before returning either way; the real socket is never used.
    public static func verifyHelper(
        binary: URL,
        socketPath: String,
        probe: @Sendable (String) -> String?
    ) -> Bool {
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--socket", socketPath]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        for _ in 0..<40 {
            if let reply = probe(socketPath), reply == "0" || reply == "1" {
                return true
            }
            usleep(50_000)
        }
        return false
    }
}
