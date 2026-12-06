import AppKit
import Foundation

public enum RuleMode: String, Codable, CaseIterable, Sendable {
    case full
    case eco
    case auto
    /// Full scheduling plus the highest latency/throughput QoS tiers. This is
    /// the closest macOS offers to a positive performance bias; it is still a
    /// hint to the scheduler, not a P-core pin.
    case boost

    /// Boost behaves like Full for limits and locking: it never consumes a
    /// free rule slot and is never locked by the free tier.
    public var isFullLike: Bool { self == .full || self == .boost }
}

public struct AppRule: Equatable, Sendable {
    public var mode: RuleMode
    public var name: String
    public var addedAt: Int64

    public init(mode: RuleMode, name: String, addedAt: Int64) {
        self.mode = mode
        self.name = name
        self.addedAt = addedAt
    }
}

/// On-disk shape of `core-rules.json`. Unknown modes are dropped exactly as
/// 1.12 did, so a hand-edited or downgraded file cannot poison the store.
public struct RulesDocument: Equatable, Sendable {
    public var version: Int = 1
    public var rules: [String: AppRule] = [:]

    public init(version: Int = 1, rules: [String: AppRule] = [:]) {
        self.version = version
        self.rules = rules
    }

    public static func load(from url: URL) -> RulesDocument {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawRules = raw["rules"] as? [String: Any]
        else { return RulesDocument() }
        var rules: [String: AppRule] = [:]
        for (bundleId, value) in rawRules {
            guard let object = value as? [String: Any],
                  let modeText = object["mode"] as? String,
                  let mode = RuleMode(rawValue: modeText)
            else { continue }
            let name = object["name"] as? String ?? bundleId
            let addedAt = (object["addedAt"] as? NSNumber)?.int64Value ?? 0
            rules[bundleId] = AppRule(mode: mode, name: name, addedAt: addedAt)
        }
        return RulesDocument(version: 1, rules: rules)
    }

    public func save(to url: URL) throws {
        var encodedRules: [String: [String: Any]] = [:]
        for (bundleId, rule) in rules {
            encodedRules[bundleId] = [
                "mode": rule.mode.rawValue,
                "name": rule.name,
                "addedAt": rule.addedAt,
            ]
        }
        let object: [String: Any] = ["version": 1, "rules": encodedRules]
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }
}

public struct RunningApp: Equatable, Sendable {
    public let bundleId: String
    public let name: String
    public let pid: pid_t
    public let bundlePath: String

    public init(bundleId: String, name: String, pid: pid_t, bundlePath: String) {
        self.bundleId = bundleId
        self.name = name
        self.pid = pid
        self.bundlePath = bundlePath
    }
}

public protocol RunningAppListing: Sendable {
    @MainActor func runningApps() -> [RunningApp]
}

public struct WorkspaceAppListing: RunningAppListing {
    public init() {}

    @MainActor
    public func runningApps() -> [RunningApp] {
        var byBundle: [String: RunningApp] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let bundleId = app.bundleIdentifier, app.processIdentifier > 1 else { continue }
            guard app.activationPolicy != .prohibited else { continue }
            guard let path = app.bundleURL?.path, !path.isEmpty else { continue }
            // Apple's own agents (Dock, ControlCenter, loginwindow,
            // WindowManager, WebKit helpers) are not apps the user assigns a
            // core policy to. Apple apps with a real window keep their place.
            if bundleId.hasPrefix("com.apple."), app.activationPolicy != .regular {
                continue
            }
            // One row per bundle id, and the outermost `.app` wins — the same
            // rule the engine uses. Several processes can report the same id
            // (Chrome's app and its helpers), and duplicate identities in a
            // SwiftUI ForEach are undefined behaviour.
            if let existing = byBundle[bundleId], existing.bundlePath.count <= path.count {
                continue
            }
            byBundle[bundleId] = RunningApp(
                bundleId: bundleId,
                name: app.localizedName ?? bundleId,
                pid: app.processIdentifier,
                bundlePath: path
            )
        }
        return byBundle.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

public protocol TaskpolicyRunning: Sendable {
    func apply(_ mode: RuleMode, to pid: pid_t) async -> Bool
    func applySync(_ mode: RuleMode, to pid: pid_t) -> Bool
}

public struct TaskpolicyRunner: TaskpolicyRunning {
    public static let executable = "/usr/sbin/taskpolicy"

    public init() {}

    public func apply(_ mode: RuleMode, to pid: pid_t) async -> Bool {
        guard Self.isEligible(pid) else { return false }
        return await Task.detached(priority: .utility) {
            Self.run(mode: mode, pid: pid)
        }.value
    }

    public func applySync(_ mode: RuleMode, to pid: pid_t) -> Bool {
        guard Self.isEligible(pid) else { return false }
        return Self.run(mode: mode, pid: pid)
    }

    private static func isEligible(_ pid: pid_t) -> Bool {
        pid > 1 && pid != getpid() && pid != getppid()
    }

    /// `-t 0 -l 0` are the highest throughput and latency QoS tiers (0 is
    /// highest, 5 lowest). `-B` first clears a prior background priority so a
    /// Boost rule also lifts an app that was previously on Eco.
    static func arguments(for mode: RuleMode, pid: pid_t) -> [String] {
        switch mode {
        case .eco:
            return ["-b", "-p", String(pid)]
        case .boost:
            return ["-B", "-t", "0", "-l", "0", "-p", String(pid)]
        case .full, .auto:
            return ["-B", "-p", String(pid)]
        }
    }

    private static func run(mode: RuleMode, pid: pid_t) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments(for: mode, pid: pid)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // `waitUntilExit()` services the calling thread's run loop and has a
        // ~60 ms floor per spawn; a termination handler observes the same exit
        // in about a millisecond. Startup promotes every pid in
        // core-applied.json, so that floor used to add seconds to launch.
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return false
        }
        finished.wait()
        return process.terminationStatus == 0
    }
}

public protocol ProcessTreeReading: Sendable {
    func descendants(of root: pid_t) -> Set<pid_t>
}

public struct LibprocProcessTree: ProcessTreeReading {
    public init() {}

    public func descendants(of root: pid_t) -> Set<pid_t> {
        // `proc_listchildpids` is not usable here. On current macOS it returns
        // the number of pids written, not a byte count, so the old
        // `bytes / MemoryLayout<pid_t>.size` arithmetic silently dropped three
        // of every four children — and a process with one to three children
        // looked childless. Build the parent links from the full process table
        // instead; one pass costs well under a millisecond.
        var childrenByParent: [pid_t: [pid_t]] = [:]
        for (pid, parent) in Self.parentMap() {
            childrenByParent[parent, default: []].append(pid)
        }
        var result: Set<pid_t> = [root]
        var stack: [pid_t] = [root]
        while let pid = stack.popLast() {
            for child in childrenByParent[pid] ?? [] where !result.contains(child) {
                result.insert(child)
                stack.append(child)
            }
        }
        return result
    }

    static func parentMap() -> [pid_t: pid_t] {
        var buffer = [pid_t](repeating: 0, count: 8192)
        let bytes = proc_listpids(
            UInt32(PROC_ALL_PIDS),
            0,
            &buffer,
            Int32(buffer.count * MemoryLayout<pid_t>.size)
        )
        guard bytes > 0 else { return [:] }
        let count = Int(bytes) / MemoryLayout<pid_t>.size
        var map: [pid_t: pid_t] = [:]
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        for pid in buffer.prefix(count) where pid > 1 {
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { continue }
            map[pid] = pid_t(info.pbi_ppid)
        }
        return map
    }
}

public struct RulesState: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public let bundleId: String
        public let name: String
        public let mode: RuleMode
        public let addedAt: Int64
        public let locked: Bool
    }

    public let rules: [Row]
    public let limit: Int
    public let activeCount: Int
    public let isPro: Bool
}

public enum RuleChangeResult: Equatable, Sendable {
    case ok(RuleMode)
    case invalid
    case pro
    case limit(Int)
}

public enum RulesError: LocalizedError {
    case saveFailed(String)

    public var errorDescription: String? {
        switch self {
        case .saveFailed(let detail): return "Could not save core rules: \(detail)"
        }
    }
}

/// The 1.12 rule engine, with the same limits and the same crash safety.
///
/// Startup promotes pids demoted by a run that died before any new rule is
/// applied, so they are never stranded in background QoS. The promotion runs
/// in the background; enforcement paths wait for it.
@MainActor
public final class RulesStore {
    public static let freeLimit = 5
    nonisolated public static let defaultRulesURL = AppConfig.defaultStoreURL()
        .deletingLastPathComponent()
        .appendingPathComponent("core-rules.json")
    nonisolated public static let defaultAppliedURL = AppConfig.defaultStoreURL()
        .deletingLastPathComponent()
        .appendingPathComponent("core-applied.json")

    public let rulesURL: URL
    public let appliedURL: URL

    public private(set) var document: RulesDocument
    public private(set) var controlled: [String: Controlled] = [:]
    public private(set) var lastApplied: [pid_t: RuleMode] = [:]
    public private(set) var pinned: Set<pid_t> = []
    public private(set) var lastError: String?

    private let runner: TaskpolicyRunning
    private let tree: ProcessTreeReading
    private let apps: RunningAppListing
    private var ticking = false
    private var lastSavedApplied: Data?
    private var restoreTask: Task<Void, Never>?

    public struct Controlled: Equatable, Sendable {
        public var pids: Set<pid_t>
        public var root: pid_t
        public var mode: RuleMode
    }

    public init(
        rulesURL: URL = RulesStore.defaultRulesURL,
        appliedURL: URL = RulesStore.defaultAppliedURL,
        runner: TaskpolicyRunning = TaskpolicyRunner(),
        tree: ProcessTreeReading = LibprocProcessTree(),
        apps: RunningAppListing = WorkspaceAppListing()
    ) {
        self.rulesURL = rulesURL
        self.appliedURL = appliedURL
        self.runner = runner
        self.tree = tree
        self.apps = apps
        self.document = RulesDocument.load(from: rulesURL)
    }

    // MARK: - Pure policy

    public static func activeRules(_ rules: [String: AppRule]) -> [(bundleId: String, rule: AppRule)] {
        rules.compactMap { bundleId, rule in
            rule.mode.isFullLike ? nil : (bundleId: bundleId, rule: rule)
        }
    }

    public static func validateChange(
        isPro: Bool,
        mode: RuleMode,
        existingMode: RuleMode?,
        activeCount: Int
    ) -> RuleChangeResult {
        if mode == .auto && !isPro { return .pro }
        let wasActive = existingMode != nil && existingMode?.isFullLike == false
        if !isPro && !mode.isFullLike && !wasActive && activeCount >= freeLimit {
            return .limit(freeLimit)
        }
        return .ok(mode)
    }

    public static func desiredMode(ruleMode: RuleMode, isFront: Bool) -> RuleMode? {
        switch ruleMode {
        case .eco: return .eco
        case .full: return .full
        case .boost: return .boost
        case .auto: return isFront ? .full : .eco
        }
    }

    public static func allowedRuleIds(_ rules: [String: AppRule], isPro: Bool) -> Set<String> {
        if isPro { return Set(rules.keys) }
        let active = activeRules(rules)
            .sorted { $0.rule.addedAt < $1.rule.addedAt }
            .prefix(freeLimit)
            .map(\.bundleId)
        return Set(active)
    }

    // MARK: - Queries

    public func state(isPro: Bool) -> RulesState {
        let allowed = Self.allowedRuleIds(document.rules, isPro: isPro)
        let rules = document.rules.map { bundleId, rule in
            RulesState.Row(
                bundleId: bundleId,
                name: rule.name,
                mode: rule.mode,
                addedAt: rule.addedAt,
                locked: !rule.mode.isFullLike && !allowed.contains(bundleId)
            )
        }
        .sorted { $0.addedAt < $1.addedAt }
        return RulesState(
            rules: rules,
            limit: Self.freeLimit,
            activeCount: Self.activeRules(document.rules).count,
            isPro: isPro
        )
    }

    public func rule(for bundleId: String) -> AppRule? { document.rules[bundleId] }
    public func hasRule(bundleId: String) -> Bool { document.rules[bundleId] != nil }

    // MARK: - Mutations

    @discardableResult
    public func set(
        bundleId: String,
        name: String? = nil,
        mode: RuleMode,
        isPro: Bool,
        pids: [pid_t]? = nil
    ) async -> RuleChangeResult {
        guard !bundleId.isEmpty else { return .invalid }
        let existing = document.rules[bundleId]
        let result = Self.validateChange(
            isPro: isPro,
            mode: mode,
            existingMode: existing?.mode,
            activeCount: Self.activeRules(document.rules).count
        )
        guard case .ok = result else { return result }

        document.rules[bundleId] = AppRule(
            mode: mode,
            name: name ?? existing?.name ?? bundleId,
            addedAt: existing?.addedAt ?? Int64(Date().timeIntervalSince1970 * 1000)
        )
        do {
            try document.save(to: rulesURL)
        } catch {
            lastError = error.localizedDescription
            return .invalid
        }
        let targets = pids ?? resolvePids(for: [bundleId])
        await applyPids(targets, mode: mode.isFullLike ? mode : .eco)
        return .ok(mode)
    }

    @discardableResult
    public func remove(bundleId: String, pids: [pid_t]? = nil) async -> Bool {
        guard document.rules[bundleId] != nil else { return true }
        document.rules.removeValue(forKey: bundleId)
        do {
            try document.save(to: rulesURL)
        } catch {
            lastError = error.localizedDescription
            return false
        }
        if let pids, !pids.isEmpty { await applyPids(pids, mode: .full) }
        return true
    }

    // MARK: - Enforcement

    /// One pass of the 2 s rule watcher. Mirrors 1.12: a locked over-limit rule
    /// is promoted rather than silently enforced; Auto follows the front app.
    public func tick(frontBundleId: String?, isPro: Bool) async {
        guard !ticking else { return }
        if Self.activeRules(document.rules).isEmpty && controlled.isEmpty { return }
        ticking = true
        defer { ticking = false }
        await awaitStaleRestore()

        let byBundle = Self.outermostApps(apps.runningApps())
        let allowed = Self.allowedRuleIds(document.rules, isPro: isPro)
        var targets: [String: (mode: RuleMode, app: RunningApp)] = [:]
        for app in byBundle.values {
            guard let rule = document.rules[app.bundleId] else { continue }
            let mode: RuleMode
            if !rule.mode.isFullLike && !allowed.contains(app.bundleId) {
                mode = .full
            } else {
                mode = Self.desiredMode(ruleMode: rule.mode, isFront: app.bundleId == frontBundleId) ?? .full
            }
            targets[app.bundleId] = (mode, app)
        }

        var promote: [pid_t] = []
        for (bundleId, record) in controlled where targets[bundleId] == nil {
            promote.append(contentsOf: record.pids)
        }

        var nextControlled: [String: Controlled] = [:]
        for (bundleId, target) in targets {
            // Re-walk every tick. Apps spawn helpers (renderers, mini-program
            // hosts, language servers) long after the rule was set, and a
            // cached pid set left those processes on the default QoS forever.
            // A full parent map of ~750 processes costs under a millisecond.
            let pids = tree.descendants(of: target.app.pid)
            nextControlled[bundleId] = Controlled(pids: pids, root: target.app.pid, mode: target.mode)
            for pid in pids where lastApplied[pid] != target.mode {
                if await runner.apply(target.mode, to: pid) {
                    lastApplied[pid] = target.mode
                }
            }
        }

        for pid in promote where lastApplied[pid] != .full {
            if await runner.apply(.full, to: pid) {
                lastApplied[pid] = .full
            }
        }

        var live: Set<pid_t> = []
        for record in nextControlled.values { live.formUnion(record.pids) }
        for pid in Array(lastApplied.keys) where !live.contains(pid) && !pinned.contains(pid) {
            lastApplied.removeValue(forKey: pid)
        }
        saveApplied()
        controlled = nextControlled
    }

    /// Applies a mode to an explicit pid list. `keep` pins the pids so a tick's
    /// bookkeeping cannot forget a thermal demotion that holds no rule.
    @discardableResult
    public func applyPids(_ pids: [pid_t], mode: RuleMode, keep: Bool = false) async -> Int {
        await awaitStaleRestore()
        var count = 0
        for pid in Set(pids) where Self.isEligible(pid) {
            if await runner.apply(mode, to: pid) {
                lastApplied[pid] = mode
                if keep { pinned.insert(pid) } else { pinned.remove(pid) }
                count += 1
            }
        }
        saveApplied()
        return count
    }

    /// Disabling the thermal guard, or a cool machine, promotes every pid the
    /// guard demoted. Rule pids are untouched: their rule still owns them.
    public func promotePinned() async {
        guard !pinned.isEmpty else { return }
        for pid in pinned {
            if await runner.apply(.full, to: pid) {
                lastApplied[pid] = .full
            }
        }
        pinned.removeAll()
        saveApplied()
    }

    /// Quit path. Promote everything this process ever demoted, including
    /// thermal pins, then clear the crash-safety file.
    public func restoreAll() async {
        // The startup promotion may still be running. Let it finish first:
        // otherwise this clears the applied file while stale pids are only
        // half promoted, and the unpromoted ones are stranded in background
        // QoS with no record left for the next launch.
        await awaitStaleRestore()
        var pids: Set<pid_t> = []
        for record in controlled.values { pids.formUnion(record.pids) }
        pids.formUnion(lastApplied.keys)
        pids.formUnion(pinned)
        for pid in pids {
            _ = await runner.apply(.full, to: pid)
        }
        controlled.removeAll()
        lastApplied.removeAll()
        pinned.removeAll()
        saveApplied()
    }

    // MARK: - Crash safety

    /// Starts promoting every pid a previous run left demoted.
    ///
    /// This runs off the launch path: the applied file can hold a hundred or
    /// more pids after a crash, and promoting them synchronously in `init`
    /// blocked the window for seconds. Enforcement paths call
    /// `awaitStaleRestore()` first, so a late promotion can never land after a
    /// new rule was applied.
    public func restoreStaleInBackground() {
        guard restoreTask == nil else { return }
        restoreTask = Task { [weak self] in
            guard let self else { return }
            await self.restoreStale()
            self.restoreTask = nil
        }
    }

    /// Waits for the startup restore, when one was started. Safe to call
    /// repeatedly and from every enforcement path.
    public func awaitStaleRestore() async {
        if let task = restoreTask {
            await task.value
        }
    }

    private func restoreStale() async {
        guard let data = try? Data(contentsOf: appliedURL),
              let map = try? JSONSerialization.jsonObject(with: data) as? [String: String]
        else { return }
        for (key, mode) in map where mode == "eco" {
            guard let value = Int32(key), Self.isEligible(value) else { continue }
            _ = await runner.apply(.full, to: value)
        }
        try? FileManager.default.removeItem(at: appliedURL)
    }

    private func saveApplied() {
        var map: [String: String] = [:]
        for (pid, mode) in lastApplied where mode == .eco { map[String(pid)] = "eco" }
        // Sorted keys make the bytes deterministic, so an unchanged map is a
        // byte-identical file and can be skipped. The 2 s tick would otherwise
        // rewrite this file forever for no reason.
        guard let data = try? JSONSerialization.data(withJSONObject: map, options: [.sortedKeys]),
              data != lastSavedApplied
        else { return }
        do {
            try FileManager.default.createDirectory(
                at: appliedURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: appliedURL, options: .atomic)
            lastSavedApplied = data
        } catch {
            lastError = "core-applied write failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    private func resolvePids(for bundleIds: Set<String>) -> [pid_t] {
        let apps = Self.outermostApps(self.apps.runningApps())
        return apps.values
            .filter { bundleIds.contains($0.bundleId) }
            .flatMap { tree.descendants(of: $0.pid) }
    }

    static func outermostApps(_ apps: [RunningApp]) -> [String: RunningApp] {
        var result: [String: RunningApp] = [:]
        for app in apps {
            if let previous = result[app.bundleId],
               previous.bundlePath.count <= app.bundlePath.count {
                continue
            }
            result[app.bundleId] = app
        }
        return result
    }

    private static func isEligible(_ pid: pid_t) -> Bool {
        pid > 1 && pid != getpid() && pid != getppid()
    }
}
