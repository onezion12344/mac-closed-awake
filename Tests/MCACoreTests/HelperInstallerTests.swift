import Foundation
import Testing
@testable import MCACore

/// A recording stand-in for launchctl/sudo/osascript. Responses are matched on
/// substrings of the full command line, which pins *which* call was stubbed
/// rather than only counting calls.
final class FakeCommandRunner: HelperCommandRunning, @unchecked Sendable {
    struct Call: Equatable {
        let executable: String
        let arguments: [String]

        var text: String {
            ([executable] + arguments).joined(separator: " ")
        }
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var stubs: [(needle: String, result: CommandResult)] = []

    func stub(_ needle: String, status: Int32 = 0, output: String = "") {
        lock.lock()
        defer { lock.unlock() }
        stubs.append((needle, CommandResult(status: status, output: output)))
    }

    func run(_ executable: String, _ arguments: [String]) -> CommandResult {
        let call = Call(executable: executable, arguments: arguments)
        lock.lock()
        recorded.append(call)
        let match = stubs.reversed().first { call.text.contains($0.needle) }?.result
        lock.unlock()
        return match ?? CommandResult(status: 0, output: "")
    }

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func calls(to executable: String) -> [Call] {
        calls.filter { $0.executable == executable }
    }
}

struct HelperInstallerTests {
    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mca-installer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    @Test("LaunchAgent plist names v3, points at the helper, and keeps it alive")
    func launchAgentPlist() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let installer = HelperInstaller(home: home, runner: FakeCommandRunner(), uid: 501)

        let plist = installer.launchAgentPlist(helperPath: "/Users/me/.mca/mca-helper")

        #expect(plist.contains("<string>com.mca.helper.v3</string>"))
        #expect(plist.contains("<string>/Users/me/.mca/mca-helper</string>"))
        #expect(plist.contains("<key>RunAtLoad</key>"))
        #expect(plist.contains("<key>KeepAlive</key>"))
        #expect(plist.contains("<string>Background</string>"))
    }

    @Test("Sudoers rules grant exactly the helper's binaries")
    func sudoersRules() {
        #expect(HelperInstaller.pmsetRule(user: "me") == "me ALL=(ALL) NOPASSWD: /usr/bin/pmset\n")
        #expect(HelperInstaller.shutdownRule(user: "me") == "me ALL=(ALL) NOPASSWD: /sbin/shutdown\n")
    }

    @Test("PMSET probe asks about the Low Power call, not the bare binary")
    func pmsetProbe() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)

        #expect(installer.passwordlessPMSetAvailable())

        let probe = try #require(runner.calls.first { $0.executable == "/usr/bin/sudo" })
        #expect(probe.arguments == ["-n", "-l", "/usr/bin/pmset", "-a", "lowpowermode", "1"])
    }

    @Test("Existing grants skip the administrator prompt entirely")
    func existingGrantsSkipPrompt() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)

        let outcome = installer.installPrivilegedRules(user: "me")

        #expect(outcome.ok)
        #expect(runner.calls(to: "/usr/bin/osascript").isEmpty)
    }

    @Test("Missing grants prompt once, validate with visudo, then install both files")
    func promptInstallsBothRules() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        runner.stub("/usr/bin/pmset -a lowpowermode 1", status: 1)
        runner.stub("/sbin/shutdown", status: 1)
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)

        let outcome = installer.installPrivilegedRules(user: "me")

        #expect(outcome.ok)
        let prompts = runner.calls(to: "/usr/bin/osascript")
        #expect(prompts.count == 1)
        let script = try #require(prompts.first?.arguments.last)
        #expect(script.contains("with administrator privileges"))
        #expect(script.contains("visudo -cf /tmp/mca-pmset.sudo"))
        #expect(script.contains("visudo -cf /tmp/mca-shutdown.sudo"))
        #expect(script.contains(HelperInstaller.pmsetSudoers))
        #expect(script.contains(HelperInstaller.shutdownSudoers))
        #expect(script.contains("install -m 0440 -o root -g wheel"))
        // Both rules are base64 payloads, so no raw rule text reaches the shell.
        #expect(script.contains("ALL=(ALL) NOPASSWD") == false)
    }

    @Test("Only the missing grant is written")
    func onlyMissingGrantWritten() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        runner.stub("/usr/bin/pmset -a lowpowermode 1", status: 0)
        runner.stub("/sbin/shutdown", status: 1)
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)

        let outcome = installer.installPrivilegedRules(user: "me")

        #expect(outcome.ok)
        let script = try #require(runner.calls(to: "/usr/bin/osascript").first?.arguments.last)
        #expect(script.contains(HelperInstaller.shutdownSudoers))
        #expect(script.contains(HelperInstaller.pmsetSudoers) == false)
    }

    @Test("A quote in the username travels only inside the encoded payload")
    func quoteInUsernameIsEncoded() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        runner.stub("/usr/bin/pmset -a lowpowermode 1", status: 1)
        runner.stub("/sbin/shutdown", status: 1)
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)

        _ = installer.installPrivilegedRules(user: "bad\"name")

        let script = try #require(runner.calls(to: "/usr/bin/osascript").first?.arguments.last)
        // The raw name never reaches the shell or the AppleScript source.
        #expect(script.contains("bad\"name") == false)
        let marker = "printf '%s' '"
        let start = try #require(script.range(of: marker)?.upperBound)
        let end = try #require(script[start...].firstIndex(of: "'"))
        let decoded = try #require(Data(base64Encoded: String(script[start..<end])))
        #expect(String(decoding: decoded, as: UTF8.self) == "bad\"name ALL=(ALL) NOPASSWD: /usr/bin/pmset\n")
    }

    @Test("The encoded payload decodes to the exact sudoers line")
    func payloadRoundTrips() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        runner.stub("/usr/bin/pmset -a lowpowermode 1", status: 1)
        runner.stub("/sbin/shutdown", status: 0)
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)

        _ = installer.installPrivilegedRules(user: "me")

        let script = try #require(runner.calls(to: "/usr/bin/osascript").first?.arguments.last)
        let marker = "printf '%s' '"
        let start = try #require(script.range(of: marker)?.upperBound)
        let end = try #require(script[start...].firstIndex(of: "'"))
        let encoded = String(script[start..<end])
        let decoded = try #require(Data(base64Encoded: encoded))
        #expect(String(decoding: decoded, as: UTF8.self) == "me ALL=(ALL) NOPASSWD: /usr/bin/pmset\n")
    }

    @Test("installFiles copies an executable helper and writes its agent")
    func installFiles() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source-helper")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: source)
        let installer = HelperInstaller(home: home, runner: FakeCommandRunner(), uid: 501)

        let outcome = installer.installFiles(source: source)

        #expect(outcome.ok)
        let attributes = try FileManager.default.attributesOfItem(atPath: installer.helperURL.path)
        let mode = try #require(attributes[.posixPermissions] as? NSNumber)
        #expect(mode.intValue & 0o111 != 0)
        #expect(FileManager.default.fileExists(atPath: installer.launchAgentURL.path))
        let plist = try String(contentsOf: installer.launchAgentURL, encoding: .utf8)
        #expect(plist.contains(installer.helperURL.path))
    }

    @Test("An empty bundled helper is refused before it replaces a working one")
    func emptySourceRefused() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("empty-helper")
        try Data().write(to: source)
        let installer = HelperInstaller(home: home, runner: FakeCommandRunner(), uid: 501)

        let outcome = installer.installFiles(source: source)

        #expect(outcome.ok == false)
        #expect(FileManager.default.fileExists(atPath: installer.launchAgentURL.path) == false)
    }

    @Test("activate retires v3, v2 and v1 before bootstrapping the new agent")
    func activateOrder() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)
        try FileManager.default.createDirectory(
            at: installer.launchAgentURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try installer.launchAgentPlist(helperPath: "/tmp/helper").write(
            to: installer.launchAgentURL,
            atomically: true,
            encoding: .utf8
        )

        let outcome = installer.activate()

        #expect(outcome.ok)
        let launchctl = runner.calls(to: "/bin/launchctl").map(\.text)
        let firstBootstrap = try #require(launchctl.firstIndex { $0.contains("bootstrap") })
        for label in ["com.mca.helper.v3", "com.mca.helper.v2", "/com.mca.helper"] {
            let bootout = try #require(launchctl.firstIndex { $0.contains("bootout") && $0.contains(label) })
            #expect(bootout < firstBootstrap)
        }
        #expect(launchctl[firstBootstrap].contains(installer.launchAgentURL.path))
    }

    @Test("A failed bootstrap restores the previous helper instead of leaving none")
    func failedBootstrapRollsBack() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)
        try FileManager.default.createDirectory(
            at: installer.launchAgentURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try installer.launchAgentPlist(helperPath: "/tmp/helper").write(
            to: installer.launchAgentURL,
            atomically: true,
            encoding: .utf8
        )
        try Data("v2".utf8).write(to: installer.previousAgentURL)
        runner.stub("com.mca.helper.v3.plist", status: 1, output: "Bootstrap failed: 5")

        let outcome = installer.activate()

        #expect(outcome.ok == false)
        #expect(outcome.message.contains("Bootstrap failed"))
        let launchctl = runner.calls(to: "/bin/launchctl").map(\.text)
        #expect(launchctl.contains { $0.contains("bootstrap") && $0.contains("com.mca.helper.v2.plist") })
    }

    @Test("Rollback without a v2 agent reports the truth")
    func rollbackWithoutPrevious() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let installer = HelperInstaller(home: home, runner: FakeCommandRunner(), uid: 501)

        let outcome = installer.restorePrevious()

        #expect(outcome.ok == false)
        #expect(outcome.message.contains("No previous helper"))
    }

    @Test("Installing the shutdown rule is skipped when the grant already exists")
    func shutdownRuleSkipped() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)

        let outcome = installer.installShutdownRule(user: "me")

        #expect(outcome.ok)
        #expect(runner.calls(to: "/usr/bin/osascript").isEmpty)
    }

    @Test("Shutdown invokes sudo non-interactively with the chosen flag")
    func shutdownArguments() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)

        _ = installer.shutdown(false)
        _ = installer.shutdown(true)

        let calls = runner.calls(to: "/usr/bin/sudo").map(\.arguments)
        #expect(calls == [
            ["-n", "/sbin/shutdown", "-h", "now"],
            ["-n", "/sbin/shutdown", "-r", "now"],
        ])
    }
}
