import Foundation

public struct SampledApp: Identifiable, Equatable, Sendable {
    public let name: String
    /// Bundle id of the outermost `.app`, when the group belongs to one.
    /// Identity for rules and the front app; `name` is display only.
    public let bundleId: String?
    /// "app" or "bin", matching the 1.12 memory panel.
    public let kind: String
    public let memMB: Int
    public let memPercent: Double
    public let cpu: Double
    public let processCount: Int
    public let pids: [pid_t]
    public let frozen: Bool
    public let partial: Bool
    /// Kernel truth for the app's own executable: "eco", "partial", "full" or
    /// "unknown". Apps follow their main process; binary rows (no bundle) keep
    /// the aggregate eco/partial/full rule.
    public let core: String

    public var id: String { name }

    public init(
        name: String,
        bundleId: String? = nil,
        kind: String,
        memMB: Int,
        memPercent: Double,
        cpu: Double,
        processCount: Int,
        pids: [pid_t],
        frozen: Bool,
        partial: Bool,
        core: String
    ) {
        self.name = name
        self.bundleId = bundleId
        self.kind = kind
        self.memMB = memMB
        self.memPercent = memPercent
        self.cpu = cpu
        self.processCount = processCount
        self.pids = pids
        self.frozen = frozen
        self.partial = partial
        self.core = core
    }
}

public struct SampleSnapshot: Equatable, Sendable {
    public let apps: [SampledApp]
    /// False on the first sample; the UI labels those CPU figures "avg so far".
    public let cpuExact: Bool
    public let system: SystemMetrics
    public let timestamp: Date

    public init(apps: [SampledApp], cpuExact: Bool, system: SystemMetrics, timestamp: Date) {
        self.apps = apps
        self.cpuExact = cpuExact
        self.system = system
        self.timestamp = timestamp
    }
}

public protocol SampleProviding: Sendable {
    func snapshot() async -> SampleSnapshot
}

public struct FreezeOutcome: Equatable, Sendable {
    public let ok: Bool
    public let procs: Int
    public let error: String?

    public init(ok: Bool, procs: Int, error: String? = nil) {
        self.ok = ok
        self.procs = procs
        self.error = error
    }
}

/// Samples memory and CPU directly through libproc. CPU is a delta between two
/// cumulative readings (never `ps -o pcpu`, which is a lifetime average), and
/// the first sample is flagged so the UI cannot present it as instantaneous.
public actor Sampler {
    nonisolated public static let defaultFrozenURL = AppConfig.defaultStoreURL()
        .deletingLastPathComponent()
        .appendingPathComponent("frozen.json")

    private struct FrozenEntry: Codable, Equatable, Sendable {
        var pids: [pid_t]
        var at: Int64
        var memMB: Int
    }

    private struct Accumulator {
        var name: String
        var bundleId: String?
        var kind: String
        var pids: [pid_t] = []
        var memBytes: UInt64 = 0
        var cpu: Double = 0
        var total: Int = 0
        var stopped: Int = 0
        var knownPriority: Int = 0
        var eco: Int = 0
        /// Kernel priority of the bundle's own executable, when seen. This is
        /// the process a rule is really about; helper processes can put
        /// themselves into background QoS and no taskpolicy call lifts them.
        var mainPriority: Int32?
    }

    private let listing: ProcessListing
    private let metrics: SystemMetricsReading
    private let clock: @Sendable () -> Date
    private let frozenURL: URL
    private let signaler: @Sendable ([pid_t], Int32) -> Int
    private let bundleMetadata: @Sendable (String) -> BundleMetadata
    private var previous: (date: Date, cpuByPid: [pid_t: UInt64])?
    private var frozen: [String: FrozenEntry]
    private var lastError: String?
    /// Bundle path -> metadata. Process paths are stable for the life of a
    /// launch, so one plist read per app is enough.
    private var bundleMetadataCache: [String: BundleMetadata] = [:]

    public init(
        listing: ProcessListing = LibprocProcessListing(),
        metrics: SystemMetricsReading = NativeSystemMetrics(),
        frozenURL: URL = Sampler.defaultFrozenURL,
        clock: @escaping @Sendable () -> Date = { Date() },
        signaler: @escaping @Sendable ([pid_t], Int32) -> Int = { Sampler.signal($0, $1) },
        bundleMetadata: @escaping @Sendable (String) -> BundleMetadata = { BundleIdentity.metadata(bundlePath: $0) },
        thawOnInit: Bool = true
    ) {
        self.listing = listing
        self.metrics = metrics
        self.frozenURL = frozenURL
        self.clock = clock
        self.signaler = signaler
        self.bundleMetadata = bundleMetadata
        let loaded = Self.loadFrozen(from: frozenURL)
        self.frozen = loaded
        if thawOnInit, !loaded.isEmpty {
            _ = signaler(loaded.values.flatMap(\.pids), SIGCONT)
            self.frozen = [:]
            Self.saveFrozen([:], to: frozenURL)
        }
    }

    public func snapshot() -> SampleSnapshot {
        let now = clock()
        let selfPids = SelfProtection.pids(listing: listing)
        var groups: [String: Accumulator] = [:]
        var cpuByPid: [pid_t: UInt64] = [:]
        let previous = self.previous
        let dt = previous.map { now.timeIntervalSince($0.date) } ?? 0

        for pid in listing.allPids() where pid > 1 && !selfPids.contains(pid) {
            guard let record = listing.record(for: pid), !record.path.isEmpty,
                  let label = ProcessFilter.label(forPath: record.path)
            else { continue }

            cpuByPid[pid] = record.cpuTimeNanos
            let cpu = Self.instantaneousCPU(
                record: record,
                previous: previous?.cpuByPid[pid],
                elapsed: dt,
                now: now
            )

            var group = groups[label.name]
                ?? Accumulator(name: label.name, bundleId: nil, kind: label.kind.rawValue)
            if label.kind == .app,
               let bundlePath = BundleIdentity.bundlePath(forProcessPath: record.path) {
                let metadata = resolvedMetadata(bundlePath: bundlePath)
                if group.bundleId == nil { group.bundleId = metadata.identifier }
                if let executable = metadata.executable,
                   record.path == bundlePath + "/Contents/MacOS/" + executable {
                    group.mainPriority = record.priority
                }
            }
            group.pids.append(pid)
            group.memBytes += record.footprintBytes
            group.cpu += cpu
            group.total += 1
            if record.status == 4 { group.stopped += 1 }
            if record.priority >= 0 {
                group.knownPriority += 1
                if record.priority <= 5 { group.eco += 1 }
            }
            groups[label.name] = group
        }

        self.previous = (now, cpuByPid)
        let system = metrics.metrics()
        let totalRAMMB = max(1, system.totalRAMMB)

        let apps = groups.values.map { group -> SampledApp in
            let memMB = Int((Double(group.memBytes) / 1_048_576).rounded())
            let core = Self.coreBadge(for: group)
            return SampledApp(
                name: group.name,
                bundleId: group.bundleId,
                kind: group.kind,
                memMB: memMB,
                memPercent: (Double(memMB) / Double(totalRAMMB) * 1000).rounded() / 10,
                cpu: (max(0, group.cpu) * 10).rounded() / 10,
                processCount: group.total,
                pids: group.pids.sorted(),
                frozen: group.stopped > 0 && group.stopped == group.total,
                partial: group.stopped > 0 && group.stopped < group.total,
                core: core
            )
        }
        .sorted { $0.memMB > $1.memMB }

        return SampleSnapshot(
            apps: apps,
            cpuExact: previous != nil,
            system: system,
            timestamp: now
        )
    }

    /// The badge answers "is this app demoted?", so it follows the bundle's
    /// own executable. Helper processes are not a verdict on the rule: hidden
    /// Chromium/CEF renderers put themselves into background QoS and no
    /// taskpolicy call lifts them, which used to pin whole apps at "partial"
    /// no matter what mode the user chose. Binary rows have no owner process,
    /// so they keep the aggregate rule.
    private static func coreBadge(for group: Accumulator) -> String {
        if let main = group.mainPriority, main >= 0 {
            return main <= 5 ? "eco" : "full"
        }
        if group.eco > 0 {
            return group.eco == group.total ? "eco" : "partial"
        }
        return group.knownPriority > 0 ? "full" : "unknown"
    }

    private func resolvedMetadata(bundlePath: String) -> BundleMetadata {
        if let cached = bundleMetadataCache[bundlePath] { return cached }
        let metadata = bundleMetadata(bundlePath)
        bundleMetadataCache[bundlePath] = metadata
        return metadata
    }

    // MARK: - Freeze / thaw

    public static func isPauseable(_ name: String) -> Bool {
        !name.isEmpty && !ProcessFilter.neverNames.contains(name)
    }

    public func frozenNames() -> [String] {
        frozen.keys.sorted()
    }

    public func freeze(_ app: SampledApp) -> FreezeOutcome {
        guard Self.isPauseable(app.name) else {
            return FreezeOutcome(ok: false, procs: 0, error: "\(app.name) is protected")
        }
        let pids = app.pids.filter { $0 > 1 }
        guard !pids.isEmpty else {
            return FreezeOutcome(ok: false, procs: 0, error: "\(app.name) is not running")
        }
        let protected = SelfProtection.pids(listing: listing)
        guard pids.allSatisfy({ !protected.contains($0) }) else {
            return FreezeOutcome(ok: false, procs: 0, error: "\(app.name) is protected")
        }
        let signalled = signaler(pids, SIGSTOP)
        // Never half-freeze: a group with one unsignalled member leaves a
        // wedged UI next to a still-running helper. Undo what we stopped and
        // report the app as untouched.
        guard signalled == pids.count else {
            if signalled > 0 { _ = signaler(pids, SIGCONT) }
            return FreezeOutcome(
                ok: false,
                procs: 0,
                error: "could not freeze every part of \(app.name); nothing was frozen"
            )
        }
        frozen[app.name] = FrozenEntry(
            pids: pids,
            at: Int64(clock().timeIntervalSince1970 * 1000),
            memMB: app.memMB
        )
        saveFrozen()
        return FreezeOutcome(ok: true, procs: signalled)
    }

    public func thaw(name: String, liveApps: [SampledApp]? = nil) -> FreezeOutcome {
        let recorded = frozen[name]?.pids ?? []
        var pids = recorded
        if let live = liveApps?.first(where: { $0.name == name }), !live.pids.isEmpty {
            pids = live.pids
        }
        let signalled = signaler(pids, SIGCONT)
        frozen.removeValue(forKey: name)
        saveFrozen()
        return FreezeOutcome(ok: signalled > 0 || pids.isEmpty, procs: signalled)
    }

    /// Quit path and pre-Nuclear. A frozen app left behind has no UI to thaw it.
    public func thawAll() -> Int {
        let pids = frozen.values.flatMap(\.pids)
        let thawed = frozen.count
        _ = signaler(pids, SIGCONT)
        frozen.removeAll()
        saveFrozen()
        return thawed
    }

    // MARK: - Persistence

    private func saveFrozen() {
        Self.saveFrozen(frozen, to: frozenURL)
    }

    private static func loadFrozen(from url: URL) -> [String: FrozenEntry] {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        var result: [String: FrozenEntry] = [:]
        for (name, value) in raw {
            guard let object = value as? [String: Any],
                  let pids = object["pids"] as? [NSNumber]
            else { continue }
            result[name] = FrozenEntry(
                pids: pids.map(\.int32Value),
                at: (object["at"] as? NSNumber)?.int64Value ?? 0,
                memMB: (object["memMB"] as? NSNumber)?.intValue ?? 0
            )
        }
        return result
    }

    private static func saveFrozen(_ map: [String: FrozenEntry], to url: URL) {
        var raw: [String: Any] = [:]
        for (name, entry) in map {
            raw[name] = ["pids": entry.pids, "at": entry.at, "memMB": entry.memMB]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - Math

    static func instantaneousCPU(
        record: ProcessRecord,
        previous: UInt64?,
        elapsed: TimeInterval,
        now: Date
    ) -> Double {
        if let previous, elapsed > 0.2, record.cpuTimeNanos >= previous {
            let deltaSeconds = Double(record.cpuTimeNanos - previous) / 1_000_000_000
            return deltaSeconds / elapsed * 100
        }
        // First sample, a new pid, or a counter reset: report the lifetime
        // average, which is honest as an average but not as "now".
        guard let started = record.startedAt else { return 0 }
        let age = now.timeIntervalSince(started)
        guard age > 1 else { return 0 }
        return Double(record.cpuTimeNanos) / 1_000_000_000 / age * 100
    }

    public static func signal(_ pids: [pid_t], _ signal: Int32) -> Int {
        var count = 0
        for pid in Set(pids) where pid > 1 {
            if kill(pid, signal) == 0 { count += 1 }
        }
        return count
    }
}

extension Sampler: SampleProviding {}
