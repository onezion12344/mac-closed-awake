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
    private let statusValue: String

    init(statusValue: String = "0") {
        self.statusValue = statusValue
    }

    func send(_ command: String) async throws -> String {
        commands.append(command)
        if let failure { throw failure }
        switch command {
        case "STATUS", "LOWPOWER_STATUS": return statusValue
        default: return "OK"
        }
    }

    func recorded() -> [String] { commands }
}

/// Blocks inside DISABLE so a stop can be interleaved deterministically.
private actor GatedHelper: HelperSending {
    private(set) var commands: [String] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func send(_ command: String) async throws -> String {
        commands.append(command)
        if command == "DISABLE" {
            await withCheckedContinuation { waiters.append($0) }
        }
        return command == "STATUS" ? "0" : "OK"
    }

    func waitUntilDisable() async {
        while !commands.contains("DISABLE") { await Task.yield() }
    }

    func recorded() -> [String] { commands }

    func release() {
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

/// Blocks inside the power read so checkBattery's await can overlap a stop.
private actor GatedPower: PowerReading {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var observers: [CheckedContinuation<Void, Never>] = []

    func snapshot() async -> PowerSnapshot {
        if !released {
            await withCheckedContinuation { waiter in
                waiters.append(waiter)
                // Wake waitUntilSuspended only after the waiter exists.
                for observer in observers { observer.resume() }
                observers.removeAll()
            }
        }
        return PowerSnapshot(onAC: false, percent: 1)
    }

    func waitUntilSuspended() async {
        if !waiters.isEmpty { return }
        await withCheckedContinuation { observer in
            observers.append(observer)
        }
    }

    func release() {
        released = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

/// Blocks inside the first call to an armed command, so a race can be
/// interleaved deterministically after a session already exists.
private actor GateHelper: HelperSending {
    private(set) var commands: [String] = []
    private var armed: String?
    private var reached = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var observers: [CheckedContinuation<Void, Never>] = []

    func arm(_ command: String) { armed = command }

    func send(_ command: String) async throws -> String {
        commands.append(command)
        if command == armed {
            armed = nil
            reached = true
            for observer in observers { observer.resume() }
            observers.removeAll()
            await withCheckedContinuation { waiters.append($0) }
        }
        return command == "STATUS" ? "0" : "OK"
    }

    func waitUntilGated() async {
        if reached { return }
        await withCheckedContinuation { observers.append($0) }
    }

    func recorded() -> [String] { commands }

    func release() {
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

private final class ClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var now: Date

    init(_ start: Date) { now = start }

    func read() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return now
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        now = now.addingTimeInterval(seconds)
        lock.unlock()
    }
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

    @Test("battery notice copy follows the armed protections")
    func batteryNoticeCopy() {
        #expect(
            BatteryNoticeBuilder.warning(percent: 3, protect: true).body
                .contains("2%")
        )
        #expect(
            BatteryNoticeBuilder.warning(percent: 3, protect: false).body
                .contains("off")
        )
        #expect(
            BatteryNoticeBuilder.critical(
                percent: 2,
                protect: false,
                forceSleep: true,
                grace: false
            ).body.contains("off")
        )
        #expect(
            BatteryNoticeBuilder.critical(
                percent: 2,
                protect: true,
                forceSleep: true,
                grace: true
            ).title.contains("60 seconds")
        )
        #expect(
            BatteryNoticeBuilder.critical(
                percent: 2,
                protect: true,
                forceSleep: true,
                grace: false
            ).title.contains("sleeping now")
        )
        #expect(
            BatteryNoticeBuilder.critical(
                percent: 2,
                protect: true,
                forceSleep: false,
                grace: false
            ).title.contains("restoring sleep")
        )
        #expect(
            BatteryNoticeBuilder.graceEnded(forceSleep: true).title
                .contains("sleeping now")
        )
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

    @Test("a stop during an in-flight DISABLE is not undone by the start")
    func stopDuringDisableWins() async throws {
        let url = temporaryConfigURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let helper = GatedHelper()
        let store = SessionStore(
            helper: helper,
            configURL: url,
            power: FixedPower(value: PowerSnapshot(onAC: true, percent: 100)),
            display: FakeDisplay(),
            automaticallyTicks: false
        )

        let starting = Task { try await store.start(60) }
        await helper.waitUntilDisable()
        await store.stop()
        await helper.release()

        switch await starting.result {
        case .success:
            Issue.record("start succeeded even though stop ran first")
        case .failure:
            break
        }
        #expect(store.snapshot.kind == .idle)
        #expect(store.currentConfig.isAwake == false)
        // The stop's ENABLE, then the start's compensating ENABLE. Without the
        // compensation the last privileged call would leave sleep disabled.
        #expect(await helper.recorded() == ["DISABLE", "ENABLE", "ENABLE"])
    }

    @Test("a stop during the battery read cannot leave an orphan grace")
    func stopDuringBatteryRead() async throws {
        let url = temporaryConfigURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let power = GatedPower()
        let store = SessionStore(
            helper: RecordingHelper(),
            configURL: url,
            power: power,
            display: FakeDisplay(),
            automaticallyTicks: false
        )
        try await store.start(60)

        // The battery check runs on every fifth tick (tickCount % 5), so the
        // gate is only reached on the fifth call.
        let ticking = Task {
            for _ in 0..<5 { await store.tickForTesting() }
        }
        await power.waitUntilSuspended()
        await store.stop()
        await power.release()
        await ticking.value

        #expect(store.graceActive == false)
        #expect(store.snapshot.kind == .idle)
    }

    @Test("a stop during reconcile's DISABLE does not leave sleep disabled")
    func stopDuringReconcile() async throws {
        let url = temporaryConfigURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let helper = GateHelper()
        let store = SessionStore(
            helper: helper,
            configURL: url,
            power: FixedPower(value: PowerSnapshot(onAC: true, percent: 100)),
            display: FakeDisplay(),
            automaticallyTicks: false
        )
        try await store.start(60)
        await helper.arm("DISABLE")

        let reconciling = Task { await store.reconcile() }
        await helper.waitUntilGated()
        await store.stop()
        await helper.release()
        await reconciling.value

        #expect(store.snapshot.kind == .idle)
        #expect(store.currentConfig.isAwake == false)
        // DISABLE(start), DISABLE(reconcile), ENABLE(stop), then reconcile's
        // compensating ENABLE because its DISABLE landed last.
        #expect(await helper.recorded() == ["DISABLE", "DISABLE", "ENABLE", "ENABLE"])
    }

    @Test("a stop during resume's DISABLE does not leave sleep disabled")
    func stopDuringResume() async throws {
        let url = temporaryConfigURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var config = AppConfig()
        config.isAwake = true
        config.remaining = 42
        config.totalDuration = 100
        try config.save(to: url)

        let helper = GateHelper()
        let store = SessionStore(
            helper: helper,
            configURL: url,
            power: FixedPower(value: PowerSnapshot(onAC: true, percent: 100)),
            display: FakeDisplay(),
            automaticallyTicks: false
        )
        await helper.arm("DISABLE")

        let resuming = Task { await store.resumeIfNeeded() }
        await helper.waitUntilGated()
        await store.stop()
        await helper.release()
        await resuming.value

        #expect(store.snapshot.kind == .idle)
        #expect(store.currentConfig.isAwake == false)
        #expect(await helper.recorded() == ["DISABLE", "ENABLE", "ENABLE"])
    }

    @Test("an expiry cannot wipe a session started while its ENABLE was in flight")
    func startDuringExpire() async throws {
        let url = temporaryConfigURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let clock = ClockBox(Date(timeIntervalSince1970: 1_000_000))
        let helper = GateHelper()
        let store = SessionStore(
            helper: helper,
            configURL: url,
            power: FixedPower(value: PowerSnapshot(onAC: true, percent: 100)),
            display: FakeDisplay(),
            clock: { clock.read() },
            automaticallyTicks: false
        )
        try await store.start(1)
        await helper.arm("ENABLE")
        clock.advance(5)

        let ticking = Task { await store.tickForTesting() }
        await helper.waitUntilGated()
        try await store.start(60)
        await helper.release()
        await ticking.value

        // The new session owns the Mac, and its DISABLE is the last word.
        #expect(store.snapshot.kind == .timed)
        #expect(store.remaining > 0)
        #expect(store.currentConfig.isAwake)
        let recorded = await helper.recorded()
        #expect(recorded.last == "DISABLE")
        #expect(try AppConfig.load(from: url).isAwake)
    }

    @Test("a leftover sleep-disabled flag with no session is cleared at startup")
    func staleFlagCleared() async throws {
        // The cleanup is deliberately disabled under MCA_CONFIG_DIR so smoke
        // copies cannot clear the installed app's live session.
        guard ProcessInfo.processInfo.environment["MCA_CONFIG_DIR"] == nil else { return }
        let url = temporaryConfigURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let helper = RecordingHelper(statusValue: "1")
        let store = SessionStore(
            helper: helper,
            configURL: url,
            power: FixedPower(value: PowerSnapshot(onAC: true, percent: 100)),
            display: FakeDisplay(),
            automaticallyTicks: false
        )

        await store.resumeIfNeeded()

        #expect(await helper.recorded() == ["STATUS", "ENABLE"])
        #expect(store.currentConfig.isAwake == false)
        #expect(store.snapshot.kind == .idle)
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
        // ENABLE restores sleep for the expired session; STATUS is the idle
        // copy's stale-flag probe, which finds nothing left to clear.
        #expect(await helper.recorded() == ["ENABLE", "STATUS"])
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

    @Test("ERR replies surface the helper's own detail")
    func parsesCommandErrors() {
        do {
            _ = try HelperClient.parseResponse("ERR: Command timed out after 4 s.")
            Issue.record("An ERR reply was accepted as success")
        } catch let error as HelperError {
            #expect(error == .command("Command timed out after 4 s."))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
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
