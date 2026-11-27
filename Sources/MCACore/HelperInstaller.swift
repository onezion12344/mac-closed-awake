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
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return CommandResult(status: -1, output: error.localizedDescription)
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data + errorData, as: UTF8.self)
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

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        runner: HelperCommandRunning = ProcessCommandRunner(),
        uid: uid_t = getuid()
    ) {
        self.home = home
        self.runner = runner
        self.uid = uid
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
    /// about one of the exact calls the helper makes, not the bare binary:
    /// `sudo -l` matches arguments literally, so a rule granting only
    /// `pmset -g` would otherwise look sufficient while Low Power still fails.
    public func passwordlessPMSetAvailable() -> Bool {
        runner.run(
            "/usr/bin/sudo",
            ["-n", "-l", "/usr/bin/pmset", "-a", "lowpowermode", "1"]
        ).ok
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

    /// One admin prompt installs both rules. Each is validated in /tmp first:
    /// a malformed sudoers file can lock the machine out of sudo entirely.
    public func installPrivilegedRules(user: String) -> HelperInstallOutcome {
        let pmsetNeed = !passwordlessPMSetAvailable()
        let shutdownNeed = !passwordlessShutdownAvailable()
        guard pmsetNeed || shutdownNeed else {
            return HelperInstallOutcome(ok: true, message: "Passwordless rules already present.")
        }

        var lines: [String] = []
        if pmsetNeed {
            lines.append(contentsOf: ruleInstallScript(
                Self.pmsetRule(user: user),
                temp: "/tmp/mca-pmset.sudo",
                destination: Self.pmsetSudoers
            ))
        }
        if shutdownNeed {
            lines.append(contentsOf: ruleInstallScript(
                Self.shutdownRule(user: user),
                temp: "/tmp/mca-shutdown.sudo",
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
    /// The old binary is removed first so a failed copy cannot leave a
    /// half-rewritten executable that launchd will happily run.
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
            if manager.fileExists(atPath: helperURL.path) {
                try manager.removeItem(at: helperURL)
            }
            try manager.copyItem(at: source, to: helperURL)
            try manager.setAttributes(
                [.posixPermissions: NSNumber(value: 0o755)],
                ofItemAtPath: helperURL.path
            )
            let plist = launchAgentPlist(helperPath: helperURL.path)
            try plist.write(to: launchAgentURL, atomically: true, encoding: .utf8)
            return HelperInstallOutcome(ok: true, message: "Helper files installed.")
        } catch {
            return HelperInstallOutcome(ok: false, message: error.localizedDescription)
        }
    }

    // MARK: - launchd

    /// Replaces v2/v1 only once v3's files are in place. Callers verify the
    /// socket after this returns and may call `restorePrevious()` on failure.
    public func activate() -> HelperInstallOutcome {
        for label in [Self.currentLabel, Self.previousLabel, Self.legacyLabel] {
            _ = runner.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"])
        }
        let result = runner.run(
            "/bin/launchctl",
            ["bootstrap", "gui/\(uid)", launchAgentURL.path]
        )
        guard result.ok else {
            _ = restorePrevious()
            return HelperInstallOutcome(
                ok: false,
                message: "launchctl bootstrap failed: \(result.output)"
            )
        }
        return HelperInstallOutcome(ok: true, message: "Helper v3 bootstrapped.")
    }

    public func restorePrevious() -> HelperInstallOutcome {
        _ = runner.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(Self.currentLabel)"])
        guard FileManager.default.fileExists(atPath: previousAgentURL.path) else {
            return HelperInstallOutcome(ok: false, message: "No previous helper to restore.")
        }
        let result = runner.run(
            "/bin/launchctl",
            ["bootstrap", "gui/\(uid)", previousAgentURL.path]
        )
        return HelperInstallOutcome(
            ok: result.ok,
            message: result.ok ? "Restored helper v2." : "Could not restore v2: \(result.output)"
        )
    }

    // MARK: - Nuclear

    public func installShutdownRule(user: String) -> HelperInstallOutcome {
        guard !passwordlessShutdownAvailable() else {
            return HelperInstallOutcome(ok: true, message: "Shutdown rule already present.")
        }
        let script = """
        set -e
        \(ruleInstallScript(
            Self.shutdownRule(user: user),
            temp: "/tmp/mca-shutdown.sudo",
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
    private func ruleInstallScript(
        _ rule: String,
        temp: String,
        destination: String
    ) -> [String] {
        let encoded = Data(rule.utf8).base64EncodedString()
        return [
            "printf '%s' '\(encoded)' | base64 -d > \(temp)",
            "chmod 0440 \(temp) && chown root:wheel \(temp)",
            "visudo -cf \(temp)",
            "install -m 0440 -o root -g wheel \(temp) \(destination)",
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
}
