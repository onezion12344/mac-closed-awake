import Foundation
import Testing
@testable import MCACore

private func temporaryConfigURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("MCACoreTests-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("config.json")
}

private actor RecordingHelper: HelperSending {
    private(set) var commands: [String] = []
    var failure: Error?

    func send(_ command: String) async throws -> String {
        commands.append(command)
        if let failure { throw failure }
        switch command {
        case "STATUS", "LOWPOWER_STATUS": return "0"
        default: return "OK"
        }
    }

    func recorded() -> [String] { commands }
}

private struct FailingHelper: HelperSending {
    struct Failure: LocalizedError {
        var errorDescription: String? { "sudo unavailable" }
    }
    func send(_ command: String) async throws -> String { throw Failure() }
}

private struct FixedPower: PowerReading {
    let value: PowerSnapshot
    func snapshot() async -> PowerSnapshot { value }
}

@MainActor
private final class FakeDisplay: DisplayAsserting {
    private(set) var isDisplayAwake = false
    func setDisplayAwake(_ awake: Bool, reason: String) { isDisplayAwake = awake }
}

@Suite("Battery and power")
struct PowerTests {
    @Test("pmset battery output parses AC and percentage")
    func parsesBattery() {
        let ac = PMSetPowerReader.parseBattery(
            "Now drawing from 'AC Power'\n -InternalBattery-0 (id=1)\t100%; charged; 0:00 remaining present: true"
        )
        #expect(ac == PowerSnapshot(onAC: true, percent: 100))

        let battery = PMSetPowerReader.parseBattery(
            "Now drawing from 'Battery Power'\n -InternalBattery-0 (id=1)\t2%; discharging; 0:08 remaining present: true"
        )
        #expect(battery == PowerSnapshot(onAC: false, percent: 2))
    }

    @Test("critical battery starts grace, not an immediate stop")
    func criticalStartsGrace() {
        let action = BatteryGuard.evaluate(
            PowerSnapshot(onAC: false, percent: 2),
            protect: true,
            graceEnabled: true,
            graceActive: false
        )
        #expect(action == .beginGrace)
    }

    @Test("plugging in cancels grace")
    func pluggingInCancelsGrace() {
        let action = BatteryGuard.evaluate(
            PowerSnapshot(onAC: true, percent: 4),
            protect: true,
            graceEnabled: true,
            graceActive: true
        )
        #expect(action == .cancelGrace)
    }

    @Test("grace disabled restores sleep immediately")
    func noGraceRestoresImmediately() {
        let action = BatteryGuard.evaluate(
            PowerSnapshot(onAC: false, percent: 1),
            protect: true,
            graceEnabled: false,
            graceActive: false
        )
        #expect(action == .restoreNow)
    }

    @Test("disabling protection cancels a running grace")
    func protectionOffCancelsGrace() {
        let action = BatteryGuard.evaluate(
            PowerSnapshot(onAC: false, percent: 1),
            protect: false,
            graceEnabled: true,
            graceActive: true
        )
        #expect(action == .cancelGrace)
    }
}

@Suite("Session engine")
struct SessionEngineTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    @Test("timed session decrements by elapsed wall time, not tick count")
    func elapsedTimeDecrements() {
        var engine = SessionEngine()
        engine.startTimed(seconds: 60, now: start)
        #expect(engine.remaining == 60)

        #expect(engine.advance(to: start.addingTimeInterval(2.9)) == false)
        #expect(engine.remaining == 58)
        #expect(engine.advance(to: start.addingTimeInterval(3.1)) == false)
        #expect(engine.remaining == 57)
    }

    @Test("timed session expires exactly once")
    func expiresOnce() {
        var engine = SessionEngine()
        engine.startTimed(seconds: 5, now: start)
        #expect(engine.advance(to: start.addingTimeInterval(10)) == true)
        #expect(engine.snapshot == SessionSnapshot(kind: .idle, remaining: 0, totalDuration: 0))
        #expect(engine.advance(to: start.addingTimeInterval(20)) == false)
    }

    @Test("forever never expires and persists as -1")
    func foreverNeverExpires() {
        var engine = SessionEngine()
        engine.startForever(now: start)
        #expect(engine.advance(to: start.addingTimeInterval(86_400)) == false)
        #expect(engine.kind == .forever)
        #expect(engine.remaining == -1)
    }

    @Test("restore resumes a crash-interrupted timed session")
    func restoreTimed() {
        var engine = SessionEngine()
        engine.restore(isAwake: true, remaining: 42, totalDuration: 100, now: start)
        #expect(engine.kind == .timed)
        #expect(engine.remaining == 42)
        #expect(engine.totalDuration == 100)
    }
}

@Suite("Session store")
@MainActor
struct SessionStoreTests {
    @Test("start persists, sends DISABLE and stop sends ENABLE")
    func startAndStop() async throws {
        let url = temporaryConfigURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let helper = RecordingHelper()
        let display = FakeDisplay()
        let store = SessionStore(
            helper: helper,
            configURL: url,
            power: FixedPower(value: PowerSnapshot(onAC: true, percent: 100)),
            display: display,
            automaticallyTicks: false
        )

        try await store.start(60)
        #expect(store.snapshot.kind == .timed)
        #expect(store.remaining == 60)
        #expect(display.isDisplayAwake)
        #expect(await helper.recorded() == ["DISABLE"])

        let saved = try AppConfig.load(from: url)
        #expect(saved.isAwake)
        #expect(saved.remaining == 60)
        #expect(saved.totalDuration == 60)

        await store.stop()
        #expect(store.snapshot.kind == .idle)
        #expect(display.isDisplayAwake == false)
        #expect(await helper.recorded() == ["DISABLE", "ENABLE"])
        #expect(try AppConfig.load(from: url).isAwake == false)
    }

    @Test("quitting an idle copy does not restore someone else's sleep session")
    func quitIdleLeavesSleepAlone() async throws {
        let url = temporaryConfigURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let helper = RecordingHelper()
        let store = SessionStore(
            helper: helper,
            configURL: url,
            power: FixedPower(value: PowerSnapshot(onAC: true, percent: 100)),
            display: FakeDisplay(),
            automaticallyTicks: false
        )

        await store.shutdown()

        #expect(await helper.recorded().isEmpty)
    }

    @Test("forever is stored as remaining -1")
    func foreverPersists() async throws {
        let url = temporaryConfigURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = SessionStore(
            helper: RecordingHelper(),
            configURL: url,
            power: FixedPower(value: PowerSnapshot(onAC: true, percent: 100)),
            display: FakeDisplay(),
            automaticallyTicks: false
        )
        try await store.startForever()
        #expect(store.forever)
        #expect(try AppConfig.load(from: url).remaining == -1)
    }

    @Test("resume loads a session left by a previous process")
    func resumePreviousSession() async throws {
        let url = temporaryConfigURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var config = AppConfig()
        config.isAwake = true
        config.remaining = 42
        config.totalDuration = 100
        try config.save(to: url)

        let helper = RecordingHelper()
        let store = SessionStore(
            helper: helper,
            configURL: url,
            power: FixedPower(value: PowerSnapshot(onAC: true, percent: 100)),
            display: FakeDisplay(),
            automaticallyTicks: false
        )
        await store.resumeIfNeeded()
        #expect(store.remaining == 42)
        #expect(await helper.recorded() == ["DISABLE"])
    }

    @Test("an expired timed session left on disk restores sleep on resume")
    func resumeExpiredSession() async throws {
        let url = temporaryConfigURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var config = AppConfig()
        config.isAwake = true
        config.remaining = 0
        config.totalDuration = 100
        try config.save(to: url)

        let helper = RecordingHelper()
        let store = SessionStore(
            helper: helper,
            configURL: url,
            power: FixedPower(value: PowerSnapshot(onAC: true, percent: 100)),
            display: FakeDisplay(),
            automaticallyTicks: false
        )
        await store.resumeIfNeeded()
        #expect(store.snapshot.kind == .idle)
        #expect(await helper.recorded() == ["ENABLE"])
        #expect(try AppConfig.load(from: url).isAwake == false)
    }

    @Test("a failed DISABLE rolls back rather than claiming an active session")
    func failedStartRollsBack() async throws {
        let url = temporaryConfigURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = SessionStore(
            helper: FailingHelper(),
            configURL: url,
            power: FixedPower(value: PowerSnapshot(onAC: true, percent: 100)),
            display: FakeDisplay(),
            automaticallyTicks: false
        )
        await #expect(throws: SessionError.self) {
            try await store.start(60)
        }
        #expect(store.snapshot.kind == .idle)
        #expect(try AppConfig.load(from: url).isAwake == false)
    }
}

@Suite("Helper client parsing")
struct HelperClientParsingTests {
    @Test("STATUS letters map to booleans and junk is rejected")
    func parsesFlags() throws {
        #expect(try HelperClient.parseFlag("1\n") == true)
        #expect(try HelperClient.parseFlag("0") == false)
        #expect(throws: HelperError.self) { try HelperClient.parseFlag("OK") }
    }

    @Test("a missing socket is reported as the helper not running")
    func missingSocket() async {
        let client = HelperClient(
            socketPath: FileManager.default.temporaryDirectory
                .appendingPathComponent("missing-\(UUID().uuidString).sock").path
        )
        await #expect(throws: HelperError.notRunning) {
            try await client.send("STATUS")
        }
    }
}
