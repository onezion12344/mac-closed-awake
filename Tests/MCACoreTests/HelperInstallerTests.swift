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

    /// A home that already has a helper binary and a v3 agent, so `activate()`
    /// reaches the launchd sequence. The candidate check and the STATUS probe
    /// are injected: these tests must never start a real helper.
    private func makeActivatable(
        verify: Bool = true,
        probeReply: String? = "0"
    ) throws -> (home: URL, runner: FakeCommandRunner, installer: HelperInstaller) {
        let home = try makeHome()
        let runner = FakeCommandRunner()
        let helperPath = home.appendingPathComponent(".mca/mca-helper").path
        let installer = HelperInstaller(
            home: home,
            runner: runner,
            uid: 501,
            probe: { _ in probeReply },
            verifyCandidate: { _, _ in verify },
            processPath: { _ in helperPath },
            socketPresent: { _ in false },
            servingAttempts: 3
        )
        try FileManager.default.createDirectory(
            at: installer.launchAgentURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try installer.launchAgentPlist(helperPath: "/tmp/helper").write(
            to: installer.launchAgentURL,
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createDirectory(
            at: installer.helperURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: installer.helperURL)
        try Data("1234".utf8).write(to: installer.pidFileURL)
        return (home, runner, installer)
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
        #expect(plist.contains("<key>ThrottleInterval</key>"))
        #expect(plist.contains("<string>Background</string>"))
    }

    @Test("Sudoers rules grant exactly the helper's binaries")
    func sudoersRules() {
        #expect(HelperInstaller.pmsetRule(user: "me") == "me ALL=(ALL) NOPASSWD: /usr/bin/pmset\n")
        #expect(HelperInstaller.shutdownRule(user: "me") == "me ALL=(ALL) NOPASSWD: /sbin/shutdown\n")
    }

    @Test("PMSET probe asks about every exact call the helper makes")
    func pmsetProbe() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)

        #expect(installer.passwordlessPMSetAvailable())

        let probes = runner.calls(to: "/usr/bin/sudo")
            .map(\.arguments)
            .filter { Array($0.prefix(2)) == ["-n", "-l"] }
        #expect(probes == [
            ["-n", "-l", "/usr/bin/pmset", "-a", "disablesleep", "1"],
            ["-n", "-l", "/usr/bin/pmset", "-a", "lowpowermode", "1"],
            ["-n", "-l", "/usr/bin/pmset", "-g"],
        ])
    }

    @Test("Any missing pmset call means the grant is not sufficient")
    func pmsetProbeIsConjunctive() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        // disablesleep is granted, but the Low Power call is not.
        runner.stub("/usr/bin/pmset -a lowpowermode 1", status: 1)
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)

        #expect(installer.passwordlessPMSetAvailable() == false)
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
        // Both files are staged in a private mktemp directory, validated there,
        // then installed with install(1). No fixed path in /tmp is ever written.
        #expect(script.contains("mktemp -d /tmp/mca-sudoers.XXXXXXXX"))
        #expect(script.contains("trap '/bin/rm -rf"))
        #expect(script.contains("visudo -cf"))
        #expect(script.contains("$work/rule"))
        #expect(script.contains(HelperInstaller.pmsetSudoers))
        #expect(script.contains(HelperInstaller.shutdownSudoers))
        #expect(script.contains("install -m 0440 -o root -g wheel"))
        #expect(script.contains("/tmp/mca-pmset.sudo") == false)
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

    @Test("Account names that could broaden a grant are refused before any prompt")
    func unsafeUsernameRejected() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        runner.stub("/usr/bin/pmset", status: 1)
        runner.stub("/sbin/shutdown", status: 1)
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)

        for user in ["bad\"name", "ALL", "all", "a, b", "me all", ""] {
            let outcome = installer.installPrivilegedRules(user: user)
            #expect(outcome.ok == false, "\(user) must be refused")
            #expect(outcome.message.contains("Unsupported account name"))
        }
        #expect(runner.calls(to: "/usr/bin/osascript").isEmpty)
    }

    @Test("validUser accepts only plain account names")
    func validUserPolicy() {
        #expect(HelperInstaller.validUser("onezion12344"))
        #expect(HelperInstaller.validUser("first.last-name_1"))
        #expect(HelperInstaller.validUser("ALL") == false)
        #expect(HelperInstaller.validUser("all") == false)
        #expect(HelperInstaller.validUser("me all") == false)
        #expect(HelperInstaller.validUser("me,other") == false)
        #expect(HelperInstaller.validUser("me\nroot") == false)
        #expect(HelperInstaller.validUser("") == false)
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

    @Test("installFiles replaces an older helper and leaves no staging file")
    func installFilesReplaces() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source-helper")
        try Data("#!/bin/sh\necho new\n".utf8).write(to: source)
        let installer = HelperInstaller(home: home, runner: FakeCommandRunner(), uid: 501)
        try FileManager.default.createDirectory(
            at: installer.helperURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("#!/bin/sh\necho old\n".utf8).write(to: installer.helperURL)

        let outcome = installer.installFiles(source: source)

        #expect(outcome.ok)
        let installed = try String(contentsOf: installer.helperURL, encoding: .utf8)
        #expect(installed.contains("echo new"))
        let staging = installer.helperURL.appendingPathExtension("new")
        #expect(FileManager.default.fileExists(atPath: staging.path) == false)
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

    @Test("activate retires v2 and v1 before v3 binds, then verifies v3 serves")
    func activateOrder() throws {
        let (home, runner, installer) = try makeActivatable()
        defer { try? FileManager.default.removeItem(at: home) }

        let outcome = installer.activate()

        #expect(outcome.ok)
        let launchctl = runner.calls(to: "/bin/launchctl").map(\.text)
        #expect(launchctl.contains { $0.contains("enable") && $0.hasSuffix("com.mca.helper.v3") })
        let bootstrap = try #require(launchctl.firstIndex { $0.contains(" bootstrap ") })
        #expect(launchctl[bootstrap].contains(installer.launchAgentURL.path))
        // v2 and v1 go first on purpose: the frozen Electron helper unlinks
        // the shared socket path on exit, and booting it out after v3 bound
        // the path would delete v3's socket.
        for label in ["com.mca.helper.v2", "gui/501/com.mca.helper"] {
            let bootout = try #require(launchctl.firstIndex { $0.contains("bootout") && $0.hasSuffix(label) })
            #expect(bootout < bootstrap)
        }
    }

    @Test("v3Serving requires this binary behind the pid file and an answer")
    func v3Serving() throws {
        let (home, _, installer) = try makeActivatable()
        defer { try? FileManager.default.removeItem(at: home) }

        #expect(installer.v3Serving())
    }

    @Test("A socket answered by another process is not v3 serving")
    func v3ServingRejectsForeignProcess() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let installer = HelperInstaller(
            home: home,
            runner: FakeCommandRunner(),
            uid: 501,
            probe: { _ in "0" },
            processPath: { _ in "/usr/local/bin/node" }
        )
        try FileManager.default.createDirectory(
            at: installer.pidFileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("6607".utf8).write(to: installer.pidFileURL)

        #expect(installer.v3Serving() == false)
    }

    @Test("No pid file means v3 is not serving, whatever answers the socket")
    func v3ServingWithoutPidFile() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let installer = HelperInstaller(
            home: home,
            runner: FakeCommandRunner(),
            uid: 501,
            probe: { _ in "0" },
            processPath: { _ in home.appendingPathComponent(".mca/mca-helper").path }
        )

        #expect(installer.v3Serving() == false)
    }

    @Test("A bootstrapped v3 that never serves rolls back to v2")
    func bootstrappedButNotServingRollsBack() throws {
        let (home, runner, installer) = try makeActivatable(probeReply: nil)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("v2".utf8).write(to: installer.previousAgentURL)

        let outcome = installer.activate()

        #expect(outcome.ok == false)
        #expect(outcome.message.contains("never answered on its own socket"))
        let launchctl = runner.calls(to: "/bin/launchctl").map(\.text)
        #expect(launchctl.contains { $0.contains("bootstrap") && $0.contains("com.mca.helper.v2.plist") })
    }

    @Test("A candidate that cannot answer STATUS aborts before launchd is touched")
    func candidateFailureAborts() throws {
        let (home, runner, installer) = try makeActivatable(verify: false)
        defer { try? FileManager.default.removeItem(at: home) }

        let outcome = installer.activate()

        #expect(outcome.ok == false)
        #expect(outcome.message.contains("previous helper was left running"))
        #expect(runner.calls(to: "/bin/launchctl").isEmpty)
    }

    @Test("activate refuses to run when the helper binary is missing")
    func activateWithoutBinary() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let installer = HelperInstaller(home: home, runner: FakeCommandRunner(), uid: 501)

        let outcome = installer.activate()

        #expect(outcome.ok == false)
        #expect(outcome.message.contains("missing"))
    }

    @Test("A failed bootstrap restores the previous helper instead of leaving none")
    func failedBootstrapRollsBack() throws {
        let (home, runner, installer) = try makeActivatable(probeReply: "0")
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("v2".utf8).write(to: installer.previousAgentURL)
        runner.stub("com.mca.helper.v3.plist", status: 1, output: "Bootstrap failed: 5")

        let outcome = installer.activate()

        #expect(outcome.ok == false)
        #expect(outcome.message.contains("Bootstrap failed"))
        #expect(outcome.message.contains("Restored helper v2"))
        let launchctl = runner.calls(to: "/bin/launchctl").map(\.text)
        #expect(launchctl.contains { $0.contains("bootstrap") && $0.contains("com.mca.helper.v2.plist") })
    }

    @Test("Rollback that bootstraps but never answers is reported as a failure")
    func rollbackWithoutAnswer() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        let installer = HelperInstaller(home: home, runner: runner, uid: 501, probe: { _ in nil })
        try FileManager.default.createDirectory(
            at: installer.previousAgentURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("v2".utf8).write(to: installer.previousAgentURL)

        let outcome = installer.restorePrevious()

        #expect(outcome.ok == false)
        #expect(outcome.message.contains("did not answer STATUS"))
    }

    @Test("retireLegacyHelpers bootouts and persistently disables v2 and v1")
    func retireLegacyHelpers() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeCommandRunner()
        let installer = HelperInstaller(home: home, runner: runner, uid: 501)

        installer.retireLegacyHelpers()

        let launchctl = runner.calls(to: "/bin/launchctl").map(\.text)
        for label in ["com.mca.helper.v2", "gui/501/com.mca.helper"] {
            #expect(launchctl.contains { $0.contains("bootout") && $0.hasSuffix(label) })
            #expect(launchctl.contains { $0.contains("disable") && $0.hasSuffix(label) })
        }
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
