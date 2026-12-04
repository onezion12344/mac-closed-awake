import Foundation
import Testing
@testable import MCACore

// MARK: - Doubles

private struct FakeProcessListing: ProcessListing {
    var records: [pid_t: ProcessRecord] = [:]
    var parents: [pid_t: pid_t] = [:]

    func allPids() -> [pid_t] { records.keys.sorted() }
    func record(for pid: pid_t) -> ProcessRecord? { records[pid] }
    func parent(of pid: pid_t) -> pid_t? { parents[pid] }
}

private final class MutableProcessListing: ProcessListing, @unchecked Sendable {
    var records: [pid_t: ProcessRecord]
    var parents: [pid_t: pid_t]

    init(records: [pid_t: ProcessRecord], parents: [pid_t: pid_t] = [:]) {
        self.records = records
        self.parents = parents
    }

    func allPids() -> [pid_t] { records.keys.sorted() }
    func record(for pid: pid_t) -> ProcessRecord? { records[pid] }
    func parent(of pid: pid_t) -> pid_t? { parents[pid] }
}

/// A process table that behaves like the kernel for the signals the freeze
/// and kill paths use: SIGSTOP sets SSTOP, SIGCONT clears it, SIGTERM removes
/// the process unless it ignores the signal, SIGKILL always removes it. Tests
/// can make a process refuse a signal to model an unkillable helper.
private final class FakeKernel: ProcessListing, @unchecked Sendable {
    struct Proc {
        var path: String
        var status: Int32 = 2
        var priority: Int32 = 31
        var footprintMB: UInt64 = 10
        var cpuSeconds: Double = 0
        var started: Date?
        var parent: pid_t?
        var ignoresTerm = false
        var refusesStop = false
        var refusesContinue = false
    }

    private let lock = NSLock()
    private var procs: [pid_t: Proc]
    private var recorded: [(pids: [pid_t], signal: Int32)] = []

    init(_ procs: [pid_t: Proc]) { self.procs = procs }

    func allPids() -> [pid_t] { lock.withLock { procs.keys.sorted() } }

    func record(for pid: pid_t) -> ProcessRecord? {
        lock.withLock {
            guard let p = procs[pid] else { return nil }
            return ProcessRecord(
                pid: pid,
                path: p.path,
                footprintBytes: p.footprintMB * 1_048_576,
                residentBytes: 0,
                cpuTimeNanos: UInt64(p.cpuSeconds * 1_000_000_000),
                status: p.status,
                priority: p.priority,
                startedAt: p.started
            )
        }
    }

    func parent(of pid: pid_t) -> pid_t? { lock.withLock { procs[pid]?.parent } }

    @discardableResult
    func apply(_ pids: [pid_t], _ signal: Int32) -> Int {
        lock.withLock {
            recorded.append((pids.sorted(), signal))
            var count = 0
            for pid in Set(pids) {
                guard var p = procs[pid] else { continue }
                switch signal {
                case SIGSTOP:
                    if p.refusesStop { continue }
                    p.status = 4
                    procs[pid] = p
                    count += 1
                case SIGCONT:
                    if p.refusesContinue { continue }
                    p.status = 2
                    procs[pid] = p
                    count += 1
                case SIGTERM:
                    if p.ignoresTerm { continue }
                    procs.removeValue(forKey: pid)
                    count += 1
                case SIGKILL:
                    procs.removeValue(forKey: pid)
                    count += 1
                default:
                    break
                }
            }
            return count
        }
    }

    var signals: [(pids: [pid_t], signal: Int32)] { lock.withLock { recorded } }

    func status(of pid: pid_t) -> Int32? { lock.withLock { procs[pid]?.status } }

    func spawn(_ pid: pid_t, _ proc: Proc) {
        lock.withLock { procs[pid] = proc }
    }

    func isAlive(_ pid: pid_t) -> Bool { lock.withLock { procs[pid] != nil } }
}

private func kernelProc(
    _ path: String,
    parent: pid_t? = nil,
    status: Int32 = 2,
    ignoresTerm: Bool = false,
    refusesStop: Bool = false,
    refusesContinue: Bool = false
) -> FakeKernel.Proc {
    FakeKernel.Proc(
        path: path,
        status: status,
        started: Date(timeIntervalSince1970: 1_000_000),
        parent: parent,
        ignoresTerm: ignoresTerm,
        refusesStop: refusesStop,
        refusesContinue: refusesContinue
    )
}

/// A mutable flag for signaler closures that need to fire once.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func take() -> Bool {
        lock.withLock {
            if value { return false }
            value = true
            return true
        }
    }
}

private struct FakeMetrics: SystemMetricsReading {
    func metrics() -> SystemMetrics {
        SystemMetrics(
            totalRAMMB: 16_384,
            pressureFreePct: 42,
            swap: SwapMetrics(usedMB: 0, totalMB: 0),
            disk: DiskUsage(totalGB: 500, freeGB: 20, usedPct: 96),
            vm: nil
        )
    }
}

private final class RecordingRunner: TaskpolicyRunning, @unchecked Sendable {
    struct Call: Equatable {
        let mode: RuleMode
        let pid: pid_t
    }

    private let lock = NSLock()
    private var asyncCalls: [Call] = []
    private var syncCalls: [Call] = []
    var succeeds = true

    func apply(_ mode: RuleMode, to pid: pid_t) async -> Bool {
        lock.withLock {
            asyncCalls.append(Call(mode: mode, pid: pid))
            return succeeds
        }
    }

    func applySync(_ mode: RuleMode, to pid: pid_t) -> Bool {
        lock.withLock {
            syncCalls.append(Call(mode: mode, pid: pid))
            return succeeds
        }
    }

    var calls: [Call] {
        lock.withLock { asyncCalls }
    }

    var restored: [Call] {
        lock.withLock { syncCalls }
    }

    func modes(for pid: pid_t) -> [RuleMode] {
        lock.withLock { asyncCalls.filter { $0.pid == pid }.map(\.mode) }
    }
}

/// Records a call when it finishes, not when it starts. The stale pid is slow
/// so a quit that does not wait for the restore is visible as an out-of-order
/// full promotion.
private final class SlowStaleRunner: TaskpolicyRunning, @unchecked Sendable {
    struct Call: Equatable {
        let mode: RuleMode
        let pid: pid_t
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    let staleStart: AsyncStream<Void>
    private let staleStartContinuation: AsyncStream<Void>.Continuation

    init() {
        (staleStart, staleStartContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    func apply(_ mode: RuleMode, to pid: pid_t) async -> Bool {
        if pid == 999 {
            staleStartContinuation.yield()
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        lock.withLock { recorded.append(Call(mode: mode, pid: pid)) }
        return true
    }

    func applySync(_ mode: RuleMode, to pid: pid_t) -> Bool { false }

    var calls: [Call] {
        lock.withLock { recorded }
    }
}

private struct FakeApps: RunningAppListing {
    let apps: [RunningApp]

    @MainActor
    func runningApps() -> [RunningApp] { apps }
}

private struct FakeTree: ProcessTreeReading {
    let map: [pid_t: Set<pid_t>]

    func descendants(of root: pid_t) -> Set<pid_t> { map[root] ?? [root] }
}

/// A tree whose members change between ticks, the way a live app spawns
/// helpers after its rule is already running.
private final class MutableTree: ProcessTreeReading, @unchecked Sendable {
    var map: [pid_t: Set<pid_t>]

    init(_ map: [pid_t: Set<pid_t>]) { self.map = map }

    func descendants(of root: pid_t) -> Set<pid_t> { map[root] ?? [root] }
}

private final class MutableClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
    func date() -> Date { now }
}

private struct FakeSampleProvider: SampleProviding {
    let snapshot: SampleSnapshot

    func snapshot() async -> SampleSnapshot { snapshot }
}

private final class MutableThermal: ThermalStateProviding, @unchecked Sendable {
    var level: ThermalLevel
    init(_ level: ThermalLevel) { self.level = level }
    func current() -> ThermalLevel { level }
}

private actor RecordingNotifier: SessionNotifying {
    private(set) var notes: [String] = []

    func notify(title: String, body: String) async {
        notes.append("\(title) — \(body)")
    }
}

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("MCACoreTask3-\(UUID().uuidString)", isDirectory: true)
}

/// Write a frozen.json before the sampler exists. `saveFrozen` creates its
/// directory on the first write; a fixture has to do that itself.
private func writeFrozen(_ record: [String: [String: Any]], to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try JSONSerialization.data(withJSONObject: record).write(to: url)
}

private func sampleApp(
    _ name: String,
    bundleId: String? = nil,
    cpu: Double,
    pids: [pid_t],
    frozen: Bool = false,
    kind: String = "app"
) -> SampledApp {
    SampledApp(
        name: name,
        bundleId: bundleId ?? name,
        kind: kind,
        memMB: 10,
        memPercent: 0.1,
        cpu: cpu,
        processCount: pids.count,
        pids: pids,
        frozen: frozen,
        partial: false,
        core: "full"
    )
}

// MARK: - Rules policy

@Suite("Rules policy")
@MainActor
struct RulesPolicyTests {
    @Test("Auto follows focus; Eco and Full are fixed")
    func desiredModes() {
        #expect(RulesStore.desiredMode(ruleMode: .eco, isFront: true) == .eco)
        #expect(RulesStore.desiredMode(ruleMode: .full, isFront: false) == .full)
        #expect(RulesStore.desiredMode(ruleMode: .auto, isFront: true) == .full)
        #expect(RulesStore.desiredMode(ruleMode: .auto, isFront: false) == .eco)
    }

    @Test("Free limit rejects a sixth active rule but not a change to an existing one")
    func freeLimit() {
        #expect(RulesStore.validateChange(isPro: false, mode: .eco, existingMode: nil, activeCount: 5) == .limit(5))
        #expect(RulesStore.validateChange(isPro: false, mode: .eco, existingMode: .eco, activeCount: 5) == .ok(.eco))
        #expect(RulesStore.validateChange(isPro: false, mode: .full, existingMode: nil, activeCount: 5) == .ok(.full))
        #expect(RulesStore.validateChange(isPro: false, mode: .auto, existingMode: nil, activeCount: 0) == .pro)
        #expect(RulesStore.validateChange(isPro: true, mode: .auto, existingMode: nil, activeCount: 99) == .ok(.auto))
    }

    @Test("Over-limit rules are the newest; the five oldest survive")
    func allowedOrdering() {
        var rules: [String: AppRule] = [:]
        for index in 0 ..< 7 {
            rules["b\(index)"] = AppRule(mode: .eco, name: "B\(index)", addedAt: Int64(index * 10))
        }
        rules["full"] = AppRule(mode: .full, name: "Full", addedAt: 0)
        let allowed = RulesStore.allowedRuleIds(rules, isPro: false)
        #expect(allowed == Set(["b0", "b1", "b2", "b3", "b4"]))
        #expect(RulesStore.allowedRuleIds(rules, isPro: true).count == 8)
    }

    @Test("Writing a rule preserves an existing rule's name and addedAt")
    func setPreservesIdentity() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let runner = RecordingRunner()
        let store = RulesStore(
            rulesURL: dir.appendingPathComponent("core-rules.json"),
            appliedURL: dir.appendingPathComponent("core-applied.json"),
            runner: runner,
            tree: FakeTree(map: [:]),
            apps: FakeApps(apps: [])
        )
        let first = await store.set(bundleId: "com.foo", name: "Foo", mode: .eco, isPro: false, pids: [100])
        #expect(first == .ok(.eco))
        let original = store.rule(for: "com.foo")
        let second = await store.set(bundleId: "com.foo", mode: .full, isPro: false, pids: [100])
        #expect(second == .ok(.full))
        #expect(store.rule(for: "com.foo")?.addedAt == original?.addedAt)
        #expect(store.rule(for: "com.foo")?.name == "Foo")
    }

    @Test("The sixth new active rule is rejected and the file is untouched")
    func limitDoesNotMutate() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let rulesURL = dir.appendingPathComponent("core-rules.json")
        var rules: [String: AppRule] = [:]
        for index in 0 ..< 5 {
            rules["bundle\(index)"] = AppRule(mode: .eco, name: "B\(index)", addedAt: Int64(index))
        }
        try RulesDocument(rules: rules).save(to: rulesURL)
        let before = try Data(contentsOf: rulesURL)
        let store = RulesStore(
            rulesURL: rulesURL,
            appliedURL: dir.appendingPathComponent("core-applied.json"),
            runner: RecordingRunner(),
            tree: FakeTree(map: [:]),
            apps: FakeApps(apps: [])
        )
        let result = await store.set(bundleId: "com.sixth", mode: .eco, isPro: false, pids: [100])
        #expect(result == .limit(5))
        #expect(try Data(contentsOf: rulesURL) == before)
        #expect(store.rule(for: "com.sixth") == nil)
    }
}

// MARK: - Rules runtime

@Suite("Rules runtime")
@MainActor
struct RulesRuntimeTests {
    @Test("Auto is Full in front and Eco behind; descendants are covered")
    func autoAndDescendants() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let runner = RecordingRunner()
        let app = RunningApp(bundleId: "com.foo", name: "Foo", pid: 100, bundlePath: "/Applications/Foo.app")
        let store = RulesStore(
            rulesURL: dir.appendingPathComponent("core-rules.json"),
            appliedURL: dir.appendingPathComponent("core-applied.json"),
            runner: runner,
            tree: FakeTree(map: [100: [100, 101]]),
            apps: FakeApps(apps: [app])
        )
        _ = await store.set(bundleId: "com.foo", name: "Foo", mode: .auto, isPro: true, pids: [])

        await store.tick(frontBundleId: "com.foo", isPro: true)
        #expect(store.lastApplied[100] == .full)
        #expect(store.lastApplied[101] == .full)

        await store.tick(frontBundleId: "com.other", isPro: true)
        #expect(store.lastApplied[100] == .eco)
        #expect(store.lastApplied[101] == .eco)
        #expect(store.controlled["com.foo"]?.pids == Set([100, 101]))
    }

    @Test("A helper spawned after the rule is running still gets the mode")
    func newDescendantsAreCovered() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let runner = RecordingRunner()
        let app = RunningApp(bundleId: "com.foo", name: "Foo", pid: 100, bundlePath: "/Applications/Foo.app")
        let tree = MutableTree([100: [100, 101]])
        let store = RulesStore(
            rulesURL: dir.appendingPathComponent("core-rules.json"),
            appliedURL: dir.appendingPathComponent("core-applied.json"),
            runner: runner,
            tree: tree,
            apps: FakeApps(apps: [app])
        )
        _ = await store.set(bundleId: "com.foo", mode: .eco, isPro: false, pids: [])
        await store.tick(frontBundleId: nil, isPro: false)
        #expect(store.lastApplied[101] == .eco)

        tree.map[100] = [100, 101, 102]
        await store.tick(frontBundleId: nil, isPro: false)
        #expect(store.lastApplied[102] == .eco)
        #expect(runner.modes(for: 102) == [.eco])
        #expect(store.controlled["com.foo"]?.pids == Set([100, 101, 102]))
    }

    @Test("Removing a rule promotes its pids on the next tick")
    func removalPromotes() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let runner = RecordingRunner()
        let app = RunningApp(bundleId: "com.foo", name: "Foo", pid: 100, bundlePath: "/Applications/Foo.app")
        let store = RulesStore(
            rulesURL: dir.appendingPathComponent("core-rules.json"),
            appliedURL: dir.appendingPathComponent("core-applied.json"),
            runner: runner,
            tree: FakeTree(map: [100: [100]]),
            apps: FakeApps(apps: [app])
        )
        _ = await store.set(bundleId: "com.foo", mode: .eco, isPro: false, pids: [100])
        await store.tick(frontBundleId: nil, isPro: false)
        #expect(store.lastApplied[100] == .eco)

        _ = await store.remove(bundleId: "com.foo")
        await store.tick(frontBundleId: nil, isPro: false)
        #expect(runner.modes(for: 100).last == .full)
        #expect(store.lastApplied[100] == nil)
        #expect(store.controlled.isEmpty)
    }

    @Test("A stale applied file is promoted before enforcement and deleted")
    func crashRestore() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let applied = dir.appendingPathComponent("core-applied.json")
        try JSONSerialization.data(withJSONObject: ["999": "eco"]).write(to: applied)

        let runner = RecordingRunner()
        let store = RulesStore(
            rulesURL: dir.appendingPathComponent("core-rules.json"),
            appliedURL: applied,
            runner: runner,
            tree: FakeTree(map: [:]),
            apps: FakeApps(apps: [])
        )
        store.restoreStaleInBackground()
        await store.awaitStaleRestore()
        #expect(runner.calls == [RecordingRunner.Call(mode: .full, pid: 999)])
        #expect(!FileManager.default.fileExists(atPath: applied.path))
    }

    @Test("Quit waits for the startup restore before promoting")
    func quitWaitsForRestore() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let applied = dir.appendingPathComponent("core-applied.json")

        let runner = SlowStaleRunner()
        let app = RunningApp(bundleId: "com.foo", name: "Foo", pid: 100, bundlePath: "/Applications/Foo.app")
        let store = RulesStore(
            rulesURL: dir.appendingPathComponent("core-rules.json"),
            appliedURL: applied,
            runner: runner,
            tree: FakeTree(map: [100: [100]]),
            apps: FakeApps(apps: [app])
        )
        // A live rule gives the quit path its own pid to promote, then a
        // crash record is laid over the applied file for the next launch.
        _ = await store.set(bundleId: "com.foo", mode: .eco, isPro: false, pids: [100])
        await store.tick(frontBundleId: nil, isPro: false)
        try JSONSerialization.data(withJSONObject: ["999": "eco"]).write(to: applied)

        store.restoreStaleInBackground()
        // Wait until the stale promotion is inside its slow apply, so a quit
        // that skips the await would overtake it.
        var starts = runner.staleStart.makeAsyncIterator()
        _ = await starts.next()
        await store.restoreAll()

        let fulls = runner.calls.filter { $0.mode == .full }
        #expect(fulls == [
            SlowStaleRunner.Call(mode: .full, pid: 999),
            SlowStaleRunner.Call(mode: .full, pid: 100),
        ])
        let leftover = (try? String(contentsOf: applied, encoding: .utf8)) ?? ""
        #expect(!leftover.contains("999"))
    }

    @Test("Enforcement waits for the startup restore")
    func restoreOrdersBeforeEnforcement() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let applied = dir.appendingPathComponent("core-applied.json")
        try JSONSerialization.data(withJSONObject: ["999": "eco"]).write(to: applied)

        // A rule on disk, as after a restart; tick is the first enforcement
        // and must not run before the startup restore finishes.
        var document = RulesDocument()
        document.rules["com.foo"] = AppRule(mode: .eco, name: "Foo", addedAt: 1)
        try document.save(to: dir.appendingPathComponent("core-rules.json"))

        let runner = RecordingRunner()
        let app = RunningApp(bundleId: "com.foo", name: "Foo", pid: 100, bundlePath: "/Applications/Foo.app")
        let store = RulesStore(
            rulesURL: dir.appendingPathComponent("core-rules.json"),
            appliedURL: applied,
            runner: runner,
            tree: FakeTree(map: [100: [100]]),
            apps: FakeApps(apps: [app])
        )
        store.restoreStaleInBackground()
        await store.tick(frontBundleId: nil, isPro: false)

        // The stale promotion must land first; otherwise it would undo the
        // rule tick's fresh Eco application while lastApplied still says Eco.
        #expect(runner.calls.first == RecordingRunner.Call(mode: .full, pid: 999))
        #expect(store.lastApplied[100] == .eco)
        #expect(runner.modes(for: 100).last == .eco)
    }

    @Test("Pinned thermal pids survive tick cleanup and are restored on quit")
    func pinnedSurvives() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let runner = RecordingRunner()
        let app = RunningApp(bundleId: "com.foo", name: "Foo", pid: 100, bundlePath: "/Applications/Foo.app")
        let store = RulesStore(
            rulesURL: dir.appendingPathComponent("core-rules.json"),
            appliedURL: dir.appendingPathComponent("core-applied.json"),
            runner: runner,
            tree: FakeTree(map: [100: [100]]),
            apps: FakeApps(apps: [app])
        )
        await store.applyPids([777], mode: .eco, keep: true)
        _ = await store.set(bundleId: "com.foo", mode: .eco, isPro: false, pids: [100])
        await store.tick(frontBundleId: nil, isPro: false)
        #expect(store.pinned.contains(777))
        #expect(store.lastApplied[777] == .eco)

        await store.restoreAll()
        #expect(store.pinned.isEmpty)
        #expect(runner.modes(for: 777).last == .full)
    }
}

// MARK: - Focus

@Suite("Focus tracking")
struct FocusTests {
    @Test("First reading seeds the baseline; only a real change reports")
    func tracker() {
        var tracker = FocusTracker()
        #expect(tracker.update("com.a") == false)
        #expect(tracker.update("com.a") == false)
        #expect(tracker.update("com.b") == true)
        #expect(tracker.update(nil) == true)
        #expect(tracker.update(nil) == false)
    }
}

// MARK: - Process filtering and assertions

@Suite("Process filtering")
struct ProcessFilterTests {
    @Test("Outermost app wins, system paths and Apple bundles are hidden")
    func labels() {
        let nested = ProcessFilter.label(
            forPath: "/Applications/Notion.app/Contents/Frameworks/Notion Helper.app/Contents/MacOS/Notion Helper"
        )
        #expect(nested == ProcessLabel(name: "Notion", kind: .app))

        #expect(ProcessFilter.label(forPath: "/usr/bin/sleep") == nil)
        #expect(ProcessFilter.label(forPath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder") == nil)
        #expect(ProcessFilter.label(forPath: "/Applications/Foo.app/Contents/Frameworks/com.apple.xpc/Agent") == nil)
        #expect(ProcessFilter.label(forPath: "/Applications/MacClosedAwake.app/Contents/MacOS/MacClosedAwake") == nil)
        #expect(ProcessFilter.label(forPath: "/opt/homebrew/bin/rg") == ProcessLabel(name: "rg", kind: .binary))
        #expect(ProcessFilter.label(forPath: "sleep") == nil)
    }
}

@Suite("Sleep assertions")
struct SleepAssertionTests {
    @Test("pmset rows parse, deduplicate pid+kind, and accept the legacy kind")
    func pmsetParsing() {
        let output = """
        Assertion status system-wide:
           BackgroundTask                 0
           PreventUserIdleSystemSleep     1
           PreventUserIdleDisplaySleep    0
           PreventSystemSleep             0
        Listed by owning process:
           pid 123(caffeinate): [0x0000000100001234] 00:04:12 PreventUserIdleSystemSleep named: "caffeinate command-line tool"
           pid 456(Microsoft Edge): [0x0000000100005678] 1:02:03 NoIdleSleepAssertion named: "Playing audio"
           pid 456(Microsoft Edge): [0x0000000100005678] 1:02:03 NoIdleSleepAssertion named: "Playing audio"
           pid 789(powerd): [0x0000000100009999] 2:00:00 PreventSystemSleep named: "com.apple.preventSleep"
        """
        let rows = SleepAssertionParser.parse(pmset: output)
        #expect(rows.count == 3)
        #expect(rows.first { $0.pid == 123 }?.held == "00:04:12")
        #expect(rows.first { $0.pid == 456 }?.kind == "NoIdleSleepAssertion")
        #expect(rows.filter { $0.pid == 456 }.count == 1)
        #expect(rows.first { $0.pid == 789 }?.reason == "com.apple.preventSleep")
    }

    @Test("Held duration is formatted from the IOKit start date")
    func iokitParsing() {
        let started = Date(timeIntervalSince1970: 1_000_000)
        let now = started.addingTimeInterval(3_723)
        let dictionary: [String: Any] = [
            "123": [[
                "AssertType": "PreventUserIdleSystemSleep",
                "AssertPID": NSNumber(value: 123),
                "Process Name": "caffeinate",
                "AssertName": "caffeinate command-line tool",
                "AssertStartWhen": started,
            ]],
        ]
        let rows = SleepAssertionParser.parse(iokit: dictionary, now: now)
        #expect(rows.count == 1)
        #expect(rows[0].name == "caffeinate")
        #expect(rows[0].held == "1:02:03")
        #expect(rows[0].kind == "PreventUserIdleSystemSleep")
    }

    @Test("Duration formatting crosses minutes and hours")
    func duration() {
        let start = Date(timeIntervalSince1970: 0)
        #expect(SleepAssertionParser.heldDescription(since: start, now: start.addingTimeInterval(59)) == "0:00:59")
        #expect(SleepAssertionParser.heldDescription(since: start, now: start.addingTimeInterval(3_661)) == "1:01:01")
        #expect(SleepAssertionParser.heldDescription(since: start, now: start.addingTimeInterval(90_000)) == "25:00:00")
    }
}

// MARK: - Sampler

private func record(
    pid: pid_t,
    path: String,
    footprintMB: UInt64,
    cpuSeconds: Double,
    status: Int32,
    priority: Int32,
    started: Date?
) -> ProcessRecord {
    ProcessRecord(
        pid: pid,
        path: path,
        footprintBytes: footprintMB * 1_048_576,
        residentBytes: 0,
        cpuTimeNanos: UInt64(cpuSeconds * 1_000_000_000),
        status: status,
        priority: priority,
        startedAt: started
    )
}

@Suite("Sampler")
struct SamplerTests {
    @Test("First sample is flagged inexact and second uses the delta")
    func cpuDelta() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let clock = MutableClock(start)
        let listing = MutableProcessListing(
            records: [
                100: record(
                    pid: 100,
                    path: "/Applications/Foo.app/Contents/MacOS/Foo",
                    footprintMB: 100,
                    cpuSeconds: 5,
                    status: 2,
                    priority: 31,
                    started: start.addingTimeInterval(-10)
                ),
            ],
            parents: [100: 1]
        )
        let sampler = Sampler(
            listing: listing,
            metrics: FakeMetrics(),
            frozenURL: temporaryDirectory().appendingPathComponent("frozen.json"),
            clock: { clock.date() },
            signaler: { _, _ in 0 },
            thawOnInit: false
        )

        let first = await sampler.snapshot()
        #expect(first.cpuExact == false)
        #expect(first.apps.count == 1)
        #expect(abs(first.apps[0].cpu - 50) < 0.5)

        clock.now = start.addingTimeInterval(2)
        listing.records[100] = record(
            pid: 100,
            path: "/Applications/Foo.app/Contents/MacOS/Foo",
            footprintMB: 100,
            cpuSeconds: 7,
            status: 2,
            priority: 31,
            started: start.addingTimeInterval(-10)
        )
        let second = await sampler.snapshot()
        #expect(second.cpuExact)
        #expect(abs(second.apps[0].cpu - 100) < 0.5)
    }

    @Test("Helpers merge into the outermost app; the badge follows the main process")
    func groupingAndState() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let listing = FakeProcessListing(
            records: [
                100: record(
                    pid: 100,
                    path: "/Applications/Foo.app/Contents/MacOS/Foo",
                    footprintMB: 100,
                    cpuSeconds: 0,
                    status: 2,
                    priority: 31,
                    started: start
                ),
                101: record(
                    pid: 101,
                    path: "/Applications/Foo.app/Contents/Frameworks/Foo Helper.app/Contents/MacOS/Foo Helper",
                    footprintMB: 50,
                    cpuSeconds: 0,
                    status: 4,
                    priority: 4,
                    started: start
                ),
                200: record(
                    pid: 200,
                    path: "/usr/bin/thing",
                    footprintMB: 999,
                    cpuSeconds: 0,
                    status: 2,
                    priority: 31,
                    started: start
                ),
            ],
            parents: [100: 1, 101: 100]
        )
        let sampler = Sampler(
            listing: listing,
            metrics: FakeMetrics(),
            frozenURL: temporaryDirectory().appendingPathComponent("frozen.json"),
            clock: { start },
            signaler: { _, _ in 0 },
            bundleMetadata: { _ in BundleMetadata(identifier: "com.foo", executable: "Foo") },
            thawOnInit: false
        )
        let snapshot = await sampler.snapshot()
        #expect(snapshot.apps.count == 1)
        let foo = snapshot.apps[0]
        #expect(foo.name == "Foo")
        #expect(foo.bundleId == "com.foo")
        #expect(foo.memMB == 150)
        #expect(foo.processCount == 2)
        #expect(foo.partial)
        #expect(!foo.frozen)
        // The helper is frozen in background QoS by the app itself; the app's
        // own process is at the OS default, so the rule is full.
        #expect(foo.core == "full")
        #expect(snapshot.system.totalRAMMB == 16_384)
    }

    @Test("An eco main process reads eco even when a helper stayed full")
    func ecoMainProcess() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let listing = FakeProcessListing(
            records: [
                100: record(
                    pid: 100,
                    path: "/Applications/Foo.app/Contents/MacOS/Foo",
                    footprintMB: 100,
                    cpuSeconds: 0,
                    status: 2,
                    priority: 4,
                    started: start
                ),
                101: record(
                    pid: 101,
                    path: "/Applications/Foo.app/Contents/MacOS/Foo Helper",
                    footprintMB: 10,
                    cpuSeconds: 0,
                    status: 2,
                    priority: 31,
                    started: start
                ),
            ],
            parents: [100: 1, 101: 100]
        )
        let sampler = Sampler(
            listing: listing,
            metrics: FakeMetrics(),
            frozenURL: temporaryDirectory().appendingPathComponent("frozen.json"),
            clock: { start },
            signaler: { _, _ in 0 },
            bundleMetadata: { _ in BundleMetadata(identifier: "com.foo", executable: "Foo") },
            thawOnInit: false
        )
        let snapshot = await sampler.snapshot()
        #expect(snapshot.apps.first?.core == "eco")
    }

    @Test("Binary rows keep the aggregate eco/partial rule")
    func binaryRowsAggregate() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let listing = FakeProcessListing(
            records: [
                300: record(
                    pid: 300,
                    path: "/opt/homebrew/bin/node",
                    footprintMB: 10,
                    cpuSeconds: 0,
                    status: 2,
                    priority: 4,
                    started: start
                ),
                301: record(
                    pid: 301,
                    path: "/opt/homebrew/Cellar/node/1/bin/node",
                    footprintMB: 10,
                    cpuSeconds: 0,
                    status: 2,
                    priority: 31,
                    started: start
                ),
            ],
            parents: [300: 1, 301: 1]
        )
        let sampler = Sampler(
            listing: listing,
            metrics: FakeMetrics(),
            frozenURL: temporaryDirectory().appendingPathComponent("frozen.json"),
            clock: { start },
            signaler: { _, _ in 0 },
            thawOnInit: false
        )
        let snapshot = await sampler.snapshot()
        #expect(snapshot.apps.first?.name == "node")
        #expect(snapshot.apps.first?.core == "partial")
    }

    @Test("A binary row names the app behind its parent shell")
    func binaryOriginAppBehindShell() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let listing = FakeProcessListing(
            records: [
                100: record(
                    pid: 100,
                    path: "/Users/someone/.local/bin/claude",
                    footprintMB: 10, cpuSeconds: 0, status: 2, priority: 31, started: start
                ),
                200: record(
                    pid: 200,
                    path: "/bin/zsh",
                    footprintMB: 1, cpuSeconds: 0, status: 2, priority: 31, started: start
                ),
                201: record(
                    pid: 201,
                    path: "/usr/bin/login",
                    footprintMB: 1, cpuSeconds: 0, status: 2, priority: 31, started: start
                ),
                300: record(
                    pid: 300,
                    path: "/Applications/Orca Agents.app/Contents/MacOS/Orca Agents",
                    footprintMB: 100, cpuSeconds: 0, status: 2, priority: 31, started: start
                ),
            ],
            parents: [100: 200, 200: 201, 201: 300, 300: 1]
        )
        let sampler = Sampler(
            listing: listing,
            metrics: FakeMetrics(),
            frozenURL: temporaryDirectory().appendingPathComponent("frozen.json"),
            clock: { start },
            signaler: { _, _ in 0 },
            thawOnInit: false
        )

        let snapshot = await sampler.snapshot()
        let claude = snapshot.apps.first { $0.name == "claude" }

        #expect(claude?.origins.first?.name == "Orca Agents")
        #expect(claude?.origins.first?.kind == "app")
        #expect(claude?.origins.first?.chain == ["zsh", "login", "Orca Agents"])
        #expect(claude?.origins.first?.count == 1)
        #expect(claude?.origins.first?.pids == [300])
        // App rows are their own origin; they do not pay for a walk.
        #expect(snapshot.apps.first { $0.name == "Orca Agents" }?.origins.isEmpty == true)
    }

    @Test("A launcher binary is a better origin than launchd")
    func binaryOriginLauncher() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let listing = FakeProcessListing(
            records: [
                100: record(
                    pid: 100,
                    path: "/Users/someone/.local/bin/claude",
                    footprintMB: 10, cpuSeconds: 0, status: 2, priority: 31, started: start
                ),
                200: record(
                    pid: 200,
                    path: "/opt/homebrew/bin/cc-connect",
                    footprintMB: 1, cpuSeconds: 0, status: 2, priority: 31, started: start
                ),
            ],
            parents: [100: 200, 200: 1]
        )
        let sampler = Sampler(
            listing: listing,
            metrics: FakeMetrics(),
            frozenURL: temporaryDirectory().appendingPathComponent("frozen.json"),
            clock: { start },
            signaler: { _, _ in 0 },
            thawOnInit: false
        )

        let snapshot = await sampler.snapshot()
        let claude = snapshot.apps.first { $0.name == "claude" }

        #expect(claude?.origins.first?.name == "cc-connect")
        #expect(claude?.origins.first?.kind == "bin")
        #expect(claude?.origins.first?.chain == ["cc-connect", "launchd"])
        #expect(claude?.origins.first?.pids == [200])
    }

    @Test("A daemon binary names launchd")
    func binaryOriginDaemon() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let listing = FakeProcessListing(
            records: [
                100: record(
                    pid: 100,
                    path: "/opt/homebrew/bin/node",
                    footprintMB: 10, cpuSeconds: 0, status: 2, priority: 31, started: start
                ),
            ],
            parents: [100: 1]
        )
        let sampler = Sampler(
            listing: listing,
            metrics: FakeMetrics(),
            frozenURL: temporaryDirectory().appendingPathComponent("frozen.json"),
            clock: { start },
            signaler: { _, _ in 0 },
            thawOnInit: false
        )

        let snapshot = await sampler.snapshot()
        let node = snapshot.apps.first { $0.name == "node" }

        #expect(node?.origins.first?.name == "launchd")
        #expect(node?.origins.first?.kind == "system")
        #expect(node?.origins.first?.chain == ["launchd"])
        #expect(node?.origins.first?.pids.isEmpty == true)
    }

    @Test("A binary row groups its processes by starter")
    func binaryOriginsGrouped() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let listing = FakeProcessListing(
            records: [
                100: record(
                    pid: 100,
                    path: "/Users/someone/.local/bin/claude",
                    footprintMB: 10, cpuSeconds: 0, status: 2, priority: 31, started: start
                ),
                101: record(
                    pid: 101,
                    path: "/Users/someone/.local/bin/claude",
                    footprintMB: 10, cpuSeconds: 0, status: 2, priority: 31, started: start
                ),
                200: record(
                    pid: 200,
                    path: "/bin/zsh",
                    footprintMB: 1, cpuSeconds: 0, status: 2, priority: 31, started: start
                ),
                201: record(
                    pid: 201,
                    path: "/bin/zsh",
                    footprintMB: 1, cpuSeconds: 0, status: 2, priority: 31, started: start
                ),
                300: record(
                    pid: 300,
                    path: "/Applications/Ghostty.app/Contents/MacOS/ghostty",
                    footprintMB: 100, cpuSeconds: 0, status: 2, priority: 31, started: start
                ),
                400: record(
                    pid: 400,
                    path: "/Applications/Orca Agents.app/Contents/MacOS/Orca Agents",
                    footprintMB: 100, cpuSeconds: 0, status: 2, priority: 31, started: start
                ),
            ],
            parents: [100: 200, 101: 201, 200: 300, 201: 400, 300: 1, 400: 1]
        )
        let sampler = Sampler(
            listing: listing,
            metrics: FakeMetrics(),
            frozenURL: temporaryDirectory().appendingPathComponent("frozen.json"),
            clock: { start },
            signaler: { _, _ in 0 },
            thawOnInit: false
        )

        let snapshot = await sampler.snapshot()
        let claude = snapshot.apps.first { $0.name == "claude" }

        #expect(claude?.processCount == 2)
        #expect(claude?.origins.count == 2)
        #expect(Set(claude?.origins.map(\.name) ?? []) == ["Ghostty", "Orca Agents"])
        #expect(claude?.origins.allSatisfy { $0.count == 1 } == true)
        #expect(Set(claude?.origins.flatMap(\.pids) ?? []) == [300, 400])
    }

    @Test("Freezing our own process tree is refused")
    func selfProtection() async {
        let sampler = Sampler(
            listing: FakeProcessListing(),
            metrics: FakeMetrics(),
            frozenURL: temporaryDirectory().appendingPathComponent("frozen.json"),
            clock: { Date() },
            signaler: { _, _ in 0 },
            thawOnInit: false
        )
        let outcome = await sampler.freeze(sampleApp("Intruder", cpu: 1, pids: [getpid()]))
        #expect(!outcome.ok)
        #expect(outcome.error == "Intruder is protected")
    }

    @Test("Freeze acts on the live group, not the panel's stale pid list")
    func freezeUsesLiveGroup() async {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let kernel = FakeKernel([
            100: kernelProc("/Applications/Foo.app/Contents/MacOS/Foo", parent: 1),
            101: kernelProc(
                "/Applications/Foo.app/Contents/Frameworks/Foo Helper.app/Contents/MacOS/Foo Helper",
                parent: 100
            ),
        ])
        let sampler = Sampler(
            listing: kernel,
            metrics: FakeMetrics(),
            frozenURL: dir.appendingPathComponent("frozen.json"),
            clock: { Date() },
            signaler: { kernel.apply($0, $1) },
            thawOnInit: false
        )

        // The row was rendered before pid 101 existed.
        let outcome = await sampler.freeze(sampleApp("Foo", cpu: 1, pids: [100]))

        #expect(outcome.ok)
        #expect(outcome.procs == 2)
        #expect(kernel.status(of: 100) == 4)
        #expect(kernel.status(of: 101) == 4)
        #expect(await sampler.frozenNames() == ["Foo"])
    }

    @Test("Freeze stops the app's whole child tree, not just its own path")
    func freezeIncludesDescendants() async {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let kernel = FakeKernel([
            100: kernelProc("/Applications/Foo.app/Contents/MacOS/Foo", parent: 1),
            101: kernelProc("/Users/someone/.local/bin/uv", parent: 100),
            102: kernelProc("/bin/zsh", parent: 101),
        ])
        let sampler = Sampler(
            listing: kernel,
            metrics: FakeMetrics(),
            frozenURL: dir.appendingPathComponent("frozen.json"),
            clock: { Date() },
            signaler: { kernel.apply($0, $1) },
            thawOnInit: false
        )

        let outcome = await sampler.freeze(sampleApp("Foo", cpu: 1, pids: [100]))

        #expect(outcome.ok)
        #expect(outcome.procs == 3)
        #expect(kernel.status(of: 101) == 4)
        #expect(kernel.status(of: 102) == 4)
        let record = await sampler.frozenNames()
        #expect(record == ["Foo"])
    }

    @Test("Freeze catches a helper spawned while the signal batch is in flight")
    func freezeConvergesOnSpawn() async {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let kernel = FakeKernel([
            100: kernelProc("/Applications/Foo.app/Contents/MacOS/Foo", parent: 1),
            101: kernelProc("/Applications/Foo.app/Contents/Frameworks/Foo Helper.app/Contents/MacOS/Foo Helper", parent: 100),
        ])
        let once = Flag()
        let sampler = Sampler(
            listing: kernel,
            metrics: FakeMetrics(),
            frozenURL: dir.appendingPathComponent("frozen.json"),
            clock: { Date() },
            signaler: { pids, signal in
                if signal == SIGSTOP, once.take() {
                    kernel.spawn(
                        103,
                        kernelProc("/Applications/Foo.app/Contents/Frameworks/Foo Helper 2.app/Contents/MacOS/Foo Helper 2", parent: 100)
                    )
                }
                return kernel.apply(pids, signal)
            },
            thawOnInit: false
        )

        let outcome = await sampler.freeze(sampleApp("Foo", cpu: 1, pids: [100, 101]))

        #expect(outcome.ok)
        #expect(outcome.procs == 3)
        #expect(kernel.status(of: 103) == 4)
    }

    @Test("A group that cannot be frozen whole is left untouched")
    func partialFreezeRefused() async {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let kernel = FakeKernel([
            100: kernelProc("/Applications/Foo.app/Contents/MacOS/Foo", parent: 1),
            101: kernelProc(
                "/Applications/Foo.app/Contents/Frameworks/Foo Helper.app/Contents/MacOS/Foo Helper",
                parent: 100,
                refusesStop: true
            ),
        ])
        let sampler = Sampler(
            listing: kernel,
            metrics: FakeMetrics(),
            frozenURL: dir.appendingPathComponent("frozen.json"),
            clock: { Date() },
            signaler: { kernel.apply($0, $1) },
            thawOnInit: false
        )

        let outcome = await sampler.freeze(sampleApp("Foo", cpu: 12, pids: [100, 101]))

        #expect(!outcome.ok)
        #expect(outcome.procs == 0)
        #expect(await sampler.frozenNames().isEmpty)
        // The pid that did stop was rolled back; the refusing one never moved.
        #expect(kernel.status(of: 100) == 2)
        #expect(kernel.status(of: 101) == 2)
    }

    @Test("Thaw resumes the union of the record, the live group, and the tree")
    func thawUsesUnionAndTree() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let frozenURL = dir.appendingPathComponent("frozen.json")
        let kernel = FakeKernel([
            100: kernelProc("/Applications/Foo.app/Contents/MacOS/Foo", parent: 1, status: 4),
            101: kernelProc("/Users/someone/.local/bin/uv", parent: 100, status: 4),
            102: kernelProc("/bin/zsh", parent: 101, status: 4),
            103: kernelProc("/Applications/Foo.app/Contents/Frameworks/Foo Helper.app/Contents/MacOS/Foo Helper", parent: 100, status: 4),
        ])
        // The record is older than the helper and says nothing about the tree.
        try writeFrozen(["Foo": ["pids": [100, 101], "at": 1, "memMB": 10]], to: frozenURL)
        let sampler = Sampler(
            listing: kernel,
            metrics: FakeMetrics(),
            frozenURL: frozenURL,
            clock: { Date() },
            signaler: { kernel.apply($0, $1) },
            thawOnInit: false
        )

        // The panel's snapshot is stale and omits 103 as well.
        let outcome = await sampler.thaw(name: "Foo", liveApps: [sampleApp("Foo", cpu: 1, pids: [100])])

        #expect(outcome.ok)
        #expect(kernel.status(of: 100) == 2)
        #expect(kernel.status(of: 101) == 2)
        #expect(kernel.status(of: 102) == 2)
        #expect(kernel.status(of: 103) == 2)
        #expect(await sampler.frozenNames().isEmpty)
    }

    @Test("Thaw keeps the record when a process is still stopped")
    func thawKeepsRecordWhenStillStopped() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let frozenURL = dir.appendingPathComponent("frozen.json")
        let kernel = FakeKernel([
            100: kernelProc("/Applications/Foo.app/Contents/MacOS/Foo", parent: 1, status: 4, refusesContinue: true),
        ])
        try writeFrozen(["Foo": ["pids": [100], "at": 1, "memMB": 10]], to: frozenURL)
        let sampler = Sampler(
            listing: kernel,
            metrics: FakeMetrics(),
            frozenURL: frozenURL,
            clock: { Date() },
            signaler: { kernel.apply($0, $1) },
            thawOnInit: false
        )

        let outcome = await sampler.thaw(name: "Foo")

        #expect(!outcome.ok)
        #expect(await sampler.frozenNames() == ["Foo"])
    }

    @Test("Thaw resumes a partial group that has no record")
    func thawPartialWithoutRecord() async {
        let kernel = FakeKernel([
            100: kernelProc("/Applications/Foo.app/Contents/MacOS/Foo", parent: 1, status: 4),
            101: kernelProc("/Applications/Foo.app/Contents/Frameworks/Foo Helper.app/Contents/MacOS/Foo Helper", parent: 100),
        ])
        let sampler = Sampler(
            listing: kernel,
            metrics: FakeMetrics(),
            frozenURL: temporaryDirectory().appendingPathComponent("frozen.json"),
            clock: { Date() },
            signaler: { kernel.apply($0, $1) },
            thawOnInit: false
        )
        let partial = SampledApp(
            name: "Foo", kind: "app", memMB: 10, memPercent: 0.1, cpu: 0,
            processCount: 2, pids: [100, 101], frozen: false, partial: true, core: "full"
        )

        let outcome = await sampler.thaw(name: "Foo", liveApps: [partial])

        #expect(outcome.ok)
        #expect(kernel.status(of: 100) == 2)
        #expect(kernel.status(of: 101) == 2)
    }

    @Test("Kill sends SIGTERM first and only force-kills what survives")
    func killTerminatesGracefully() async {
        let kernel = FakeKernel([
            100: kernelProc("/Applications/Foo.app/Contents/MacOS/Foo", parent: 1),
            101: kernelProc(
                "/Applications/Foo.app/Contents/Frameworks/Foo Helper.app/Contents/MacOS/Foo Helper",
                parent: 100,
                ignoresTerm: true
            ),
        ])
        let sampler = Sampler(
            listing: kernel,
            metrics: FakeMetrics(),
            frozenURL: temporaryDirectory().appendingPathComponent("frozen.json"),
            clock: { Date() },
            signaler: { kernel.apply($0, $1) },
            thawOnInit: false
        )

        let outcome = await sampler.kill(sampleApp("Foo", cpu: 1, pids: [100, 101]), grace: 0)

        #expect(outcome.ok)
        // 100 obeyed SIGTERM; 101 ignored it and needed SIGKILL.
        #expect(outcome.terminated == 1)
        #expect(outcome.forced == 1)
        #expect(!kernel.isAlive(100))
        #expect(!kernel.isAlive(101))
        let nonContinue = kernel.signals.filter { $0.signal != SIGCONT }
        #expect(nonContinue.first?.signal == SIGTERM)
        #expect(nonContinue.first?.pids == [100, 101])
        #expect(nonContinue.last?.signal == SIGKILL)
        #expect(nonContinue.last?.pids == [101])
    }

    @Test("Kill force-kills an app that ignores SIGTERM")
    func killForcesStubbornProcess() async {
        let kernel = FakeKernel([
            100: kernelProc("/Applications/Foo.app/Contents/MacOS/Foo", parent: 1, ignoresTerm: true),
        ])
        let sampler = Sampler(
            listing: kernel,
            metrics: FakeMetrics(),
            frozenURL: temporaryDirectory().appendingPathComponent("frozen.json"),
            clock: { Date() },
            signaler: { kernel.apply($0, $1) },
            thawOnInit: false
        )

        let outcome = await sampler.kill(sampleApp("Foo", cpu: 1, pids: [100]), grace: 0)

        #expect(outcome.ok)
        #expect(outcome.forced == 1)
        #expect(!kernel.isAlive(100))
        #expect(kernel.signals.contains { $0.signal == SIGKILL && $0.pids == [100] })
    }

    @Test("Kill continues a frozen app before sending SIGTERM")
    func killContinuesFrozenFirst() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let frozenURL = dir.appendingPathComponent("frozen.json")
        let kernel = FakeKernel([
            100: kernelProc("/Applications/Foo.app/Contents/MacOS/Foo", parent: 1, status: 4),
        ])
        try writeFrozen(["Foo": ["pids": [100], "at": 1, "memMB": 10]], to: frozenURL)
        let sampler = Sampler(
            listing: kernel,
            metrics: FakeMetrics(),
            frozenURL: frozenURL,
            clock: { Date() },
            signaler: { kernel.apply($0, $1) },
            thawOnInit: false
        )

        let outcome = await sampler.kill(sampleApp("Foo", cpu: 1, pids: [100]), grace: 0)

        #expect(outcome.ok)
        #expect(!kernel.isAlive(100))
        #expect(await sampler.frozenNames().isEmpty)
        let signals = kernel.signals.map(\.signal)
        let continueIndex = signals.firstIndex(of: SIGCONT)
        let termIndex = signals.firstIndex(of: SIGTERM)
        #expect(continueIndex != nil && termIndex != nil && continueIndex! < termIndex!)
    }

    @Test("Kill refuses to touch this app or its ancestors")
    func killRefusesSelf() async {
        let sampler = Sampler(
            listing: FakeKernel([:]),
            metrics: FakeMetrics(),
            frozenURL: temporaryDirectory().appendingPathComponent("frozen.json"),
            clock: { Date() },
            signaler: { _, _ in 0 },
            thawOnInit: false
        )
        let outcome = await sampler.kill(sampleApp("Intruder", cpu: 1, pids: [getpid()]), grace: 0)
        #expect(!outcome.ok)
        #expect(outcome.error == "Intruder is protected")
    }

    @Test("Freeze records the group, thaw signals it, init thaws leftovers")
    func freezeAndThaw() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let frozenURL = dir.appendingPathComponent("frozen.json")
        let signals = SignalRecorder()
        let sampler = Sampler(
            listing: FakeProcessListing(),
            metrics: FakeMetrics(),
            frozenURL: frozenURL,
            clock: { Date(timeIntervalSince1970: 500) },
            signaler: { pids, signal in
                signals.record(pids: pids, signal: signal)
                return pids.count
            },
            thawOnInit: false
        )
        let app = sampleApp("Foo", cpu: 12, pids: [100, 101])
        let frozenResult = await sampler.freeze(app)
        #expect(frozenResult.ok)
        #expect(frozenResult.procs == 2)
        #expect(await sampler.frozenNames() == ["Foo"])
        #expect(signals.calls.contains(SignalRecorder.Call(pids: [100, 101], signal: SIGSTOP)))

        let thawed = await sampler.thaw(name: "Foo")
        #expect(thawed.ok)
        #expect(await sampler.frozenNames().isEmpty)
        #expect(signals.calls.last == SignalRecorder.Call(pids: [100, 101], signal: SIGCONT))

        let leftover = ["Foo": ["pids": [202], "at": 1, "memMB": 1]]
        try JSONSerialization.data(withJSONObject: leftover).write(to: frozenURL)
        let restarted = Sampler(
            listing: FakeProcessListing(),
            metrics: FakeMetrics(),
            frozenURL: frozenURL,
            clock: { Date() },
            signaler: { pids, signal in
                signals.record(pids: pids, signal: signal)
                return pids.count
            },
            thawOnInit: true
        )
        #expect(await restarted.frozenNames().isEmpty)
        #expect(signals.calls.last == SignalRecorder.Call(pids: [202], signal: SIGCONT))
    }
}

private final class SignalRecorder: @unchecked Sendable {
    struct Call: Equatable {
        let pids: [pid_t]
        let signal: Int32
    }

    private let lock = NSLock()
    private var recorded: [Call] = []

    func record(pids: [pid_t], signal: Int32) {
        lock.lock()
        recorded.append(Call(pids: pids.sorted(), signal: signal))
        lock.unlock()
    }

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}

// MARK: - Thermal

@Suite("Thermal guard")
@MainActor
struct ThermalGuardTests {
    @Test("Candidates exclude the front app, ruled apps, frozen apps, and cap at three")
    func candidateSelection() {
        let apps = [
            sampleApp("Hot", cpu: 90, pids: [1]),
            sampleApp("Front", cpu: 80, pids: [2]),
            sampleApp("Ruled", cpu: 70, pids: [3]),
            sampleApp("Frozen", cpu: 60, pids: [4], frozen: true),
            sampleApp("Warm", cpu: 20, pids: [5]),
            sampleApp("Cool", cpu: 3, pids: [6]),
            sampleApp("Hot2", cpu: 40, pids: [7]),
            sampleApp("Hot3", cpu: 30, pids: [8]),
        ]
        let picked = ThermalGuard.candidates(
            from: apps,
            frontBundleId: "Front",
            hasRule: { $0 == "Ruled" }
        )
        #expect(picked.map(\.name) == ["Hot", "Hot2", "Hot3"])
    }

    @Test("Identity is the bundle id, never the display name")
    func candidateIdentityIsBundleId() {
        let apps = [
            sampleApp(
                "Docker Desktop",
                bundleId: "com.docker.docker",
                cpu: 90,
                pids: [1]
            ),
            sampleApp(
                "Ruled",
                bundleId: "com.example.ruled",
                cpu: 80,
                pids: [2]
            ),
            sampleApp(
                "Hot",
                bundleId: "com.example.hot",
                cpu: 70,
                pids: [3]
            ),
        ]

        let picked = ThermalGuard.candidates(
            from: apps,
            frontBundleId: "com.docker.docker",
            hasRule: { $0 == "com.example.ruled" }
        )

        #expect(picked.map(\.name) == ["Hot"])
    }

    @Test("Hot step demotes and pins; a cool step promotes")
    func stepDemotesAndPromotes() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let runner = RecordingRunner()
        let rules = RulesStore(
            rulesURL: dir.appendingPathComponent("core-rules.json"),
            appliedURL: dir.appendingPathComponent("core-applied.json"),
            runner: runner,
            tree: FakeTree(map: [:]),
            apps: FakeApps(apps: [])
        )
        let apps = [sampleApp("Hot", cpu: 90, pids: [100, 101])]
        let snapshot = SampleSnapshot(
            apps: apps,
            cpuExact: true,
            system: FakeMetrics().metrics(),
            timestamp: Date()
        )
        let thermal = MutableThermal(.serious)
        let notifier = RecordingNotifier()
        let guardrail = ThermalGuard(
            rules: rules,
            sampler: FakeSampleProvider(snapshot: snapshot),
            thermal: thermal,
            notifier: notifier,
            enabled: { true },
            frontBundleId: { "Front" },
            hasRule: { _ in false }
        )

        await guardrail.step()
        #expect(rules.pinned == Set([100, 101]))
        #expect(runner.modes(for: 100) == [.eco])
        #expect(await notifier.notes.count == 1)

        thermal.level = .nominal
        await guardrail.step()
        #expect(rules.pinned.isEmpty)
        #expect(runner.modes(for: 100).last == .full)
        #expect(await notifier.notes.count == 1)
    }

    @Test("Disabling the guard promotes immediately")
    func disabledPromotes() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let runner = RecordingRunner()
        let rules = RulesStore(
            rulesURL: dir.appendingPathComponent("core-rules.json"),
            appliedURL: dir.appendingPathComponent("core-applied.json"),
            runner: runner,
            tree: FakeTree(map: [:]),
            apps: FakeApps(apps: [])
        )
        await rules.applyPids([100], mode: .eco, keep: true)
        let guardrail = ThermalGuard(
            rules: rules,
            sampler: FakeSampleProvider(
                snapshot: SampleSnapshot(
                    apps: [],
                    cpuExact: true,
                    system: FakeMetrics().metrics(),
                    timestamp: Date()
                )
            ),
            thermal: MutableThermal(.serious),
            notifier: RecordingNotifier(),
            enabled: { false },
            frontBundleId: { nil },
            hasRule: { _ in false }
        )
        await guardrail.step()
        #expect(rules.pinned.isEmpty)
        #expect(runner.modes(for: 100).last == .full)
    }
}
