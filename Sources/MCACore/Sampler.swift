import Foundation

/// Who started a binary row's processes. `name` is the nearest `.app` ancestor
/// when there is one (e.g. Orca Agents), otherwise the nearest non-system
/// ancestor (e.g. cc-connect), otherwise launchd. `chain` is nearest-first and
/// includes the shell between the binary and its app, which is the part a user
/// recognises: `claude.exe → zsh → login → Orca Agents`.
public struct ProcessOrigin: Equatable, Sendable {
    public let name: String
    /// "app", "bin" or "system".
    public let kind: String
    public let chain: [String]
    /// How many of the row's processes have this origin.
    public let count: Int
    /// Pids of the app ancestor that owns the visible surface. A terminal
    /// binary has no windows of its own; the terminal app's window is what the
    /// frost overlay must cover.
    public let pids: [pid_t]

    public init(name: String, kind: String, chain: [String], count: Int, pids: [pid_t] = []) {
        self.name = name
        self.kind = kind
        self.chain = chain
        self.count = count
        self.pids = pids
    }
}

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
    /// Empty for app rows; binary rows list the ancestors that started them,
    /// most common first.
    public let origins: [ProcessOrigin]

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
        core: String,
        origins: [ProcessOrigin] = []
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
        self.origins = origins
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

public struct KillOutcome: Equatable, Sendable {
    public let ok: Bool
    /// Processes that were gone by the time the grace period ended.
    public let terminated: Int
    /// Processes that ignored SIGTERM and needed SIGKILL.
    public let forced: Int
    public let error: String?

    public init(ok: Bool, terminated: Int, forced: Int, error: String? = nil) {
        self.ok = ok
        self.terminated = terminated
        self.forced = forced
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
        var origins: [ProcessOrigin] = []
    }

    private let listing: ProcessListing
    private let metrics: SystemMetricsReading
    private let clock: @Sendable () -> Date
    private let frozenURL: URL
    private let signaler: @Sendable ([pid_t], Int32) -> Int
    private let sleeper: @Sendable (UInt64) async -> Void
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
        sleeper: @escaping @Sendable (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0) },
        bundleMetadata: @escaping @Sendable (String) -> BundleMetadata = { BundleIdentity.metadata(bundlePath: $0) },
        thawOnInit: Bool = true
    ) {
        self.listing = listing
        self.metrics = metrics
        self.frozenURL = frozenURL
        self.clock = clock
        self.signaler = signaler
        self.sleeper = sleeper
        self.bundleMetadata = bundleMetadata
        let loaded = Self.loadFrozen(from: frozenURL)
        self.frozen = loaded
        if thawOnInit, !loaded.isEmpty {
            // A record written by an older build may hold only the app's own
            // processes; resume the whole tree so a frozen terminal session
            // cannot survive a crash of this app.
            let roots = loaded.values.flatMap(\.pids)
            _ = signaler(Self.treePids(roots: roots, listing: listing), SIGCONT)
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

        // Keep every record, including hidden system paths: a binary's parent
        // chain runs through /bin/zsh, /usr/bin/login and friends, and those
        // ancestors are exactly what the origin line needs to name.
        var records: [pid_t: ProcessRecord] = [:]
        for pid in listing.allPids() where pid > 1 && !selfPids.contains(pid) {
            if let record = listing.record(for: pid) { records[pid] = record }
        }

        for (pid, record) in records {
            guard !record.path.isEmpty,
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

        // Binary rows: who started them. Only bin rows pay for the walk, and
        // parent lookups are cached across every pid in this snapshot.
        var parentCache: [pid_t: pid_t?] = [:]
        func parentPid(of pid: pid_t) -> pid_t? {
            if let cached = parentCache[pid] { return cached }
            let value = listing.parent(of: pid)
            parentCache[pid] = value
            return value
        }
        func originName(for path: String) -> (String, String) {
            if let label = ProcessFilter.label(forPath: path) {
                return (label.name, label.kind.rawValue)
            }
            let base = (path as NSString).lastPathComponent
            return (base.isEmpty ? "unknown" : base, "system")
        }
        func originChain(for pid: pid_t) -> (origin: String, kind: String, chain: [String], appPids: [pid_t]) {
            var chain: [String] = []
            var origin: (name: String, kind: String)?
            var fallback: (name: String, kind: String)?
            var originPids: [pid_t] = []
            var fallbackPids: [pid_t] = []
            var current = parentPid(of: pid)
            var seen: Set<pid_t> = [pid]
            for _ in 0 ..< 12 {
                guard let parent = current else { break }
                if parent <= 1 {
                    chain.append("launchd")
                    // A launcher binary such as cc-connect is a better answer
                    // than "launchd"; only a direct launchd child says launchd.
                    if fallback == nil { origin = ("launchd", "system") }
                    break
                }
                guard !seen.contains(parent) else { break }
                seen.insert(parent)
                guard let record = records[parent] else { break }
                let (name, kind) = originName(for: record.path)
                chain.append(name)
                if kind == "app" {
                    origin = (name, kind)
                    originPids.append(parent)
                    break
                }
                if fallback == nil, name != "launchd" {
                    fallback = (name, kind)
                    fallbackPids.append(parent)
                }
                current = parentPid(of: parent)
            }
            if let origin { return (origin.name, origin.kind, chain, originPids) }
            if let fallback { return (fallback.name, fallback.kind, chain, fallbackPids) }
            return (chain.last ?? "unknown", "system", chain, [])
        }
        for name in groups.keys {
            guard var group = groups[name], group.kind == "bin" else { continue }
            var byOrigin: [String: (kind: String, chain: [String], count: Int, pids: Set<pid_t>)] = [:]
            for pid in group.pids {
                let result = originChain(for: pid)
                var entry = byOrigin[result.origin] ?? (result.kind, result.chain, 0, [])
                entry.count += 1
                entry.pids.formUnion(result.appPids)
                byOrigin[result.origin] = entry
            }
            group.origins = byOrigin.map { key, value in
                ProcessOrigin(
                    name: key,
                    kind: value.kind,
                    chain: value.chain,
                    count: value.count,
                    pids: value.pids.sorted()
                )
            }
            .sorted {
                $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name
            }
            groups[name] = group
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
                core: core,
                origins: group.origins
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

    /// Live pids whose executable maps to this row. The panel's snapshot can be
    /// ten seconds old, and Chromium/Electron apps spawn helpers inside that
    /// window; freeze must act on what exists now, not on what was on screen.
    private func liveGroupPids(for name: String) -> [pid_t] {
        let protected = SelfProtection.pids(listing: listing)
        var pids: [pid_t] = []
        for pid in listing.allPids() where pid > 1 && !protected.contains(pid) {
            guard let record = listing.record(for: pid), !record.path.isEmpty,
                  let label = ProcessFilter.label(forPath: record.path),
                  label.name == name
            else { continue }
            pids.append(pid)
        }
        return pids.sorted()
    }

    /// The row's processes plus every descendant. A terminal session is
    /// `claude → uv → python → shells`; stopping only the processes whose path
    /// says `claude` leaves the session half-frozen, and resuming only those
    /// leaves its children behind. The tree is what makes the operation whole.
    private static func treePids(roots: [pid_t], listing: ProcessListing) -> [pid_t] {
        let protected = SelfProtection.pids(listing: listing)
        var children: [pid_t: [pid_t]] = [:]
        for pid in listing.allPids() where pid > 1 && !protected.contains(pid) {
            guard let parent = listing.parent(of: pid), parent > 1 else { continue }
            children[parent, default: []].append(pid)
        }
        var seen = Set<pid_t>()
        var queue: [pid_t] = []
        for root in roots where root > 1 && !protected.contains(root) && !seen.contains(root) {
            seen.insert(root)
            queue.append(root)
        }
        while let pid = queue.popLast() {
            for child in children[pid] ?? [] where !seen.contains(child) {
                seen.insert(child)
                queue.append(child)
            }
        }
        return seen.sorted()
    }

    private func status(of pid: pid_t) -> Int32? {
        listing.record(for: pid)?.status
    }

    public func freeze(_ app: SampledApp) -> FreezeOutcome {
        guard Self.isPauseable(app.name) else {
            return FreezeOutcome(ok: false, procs: 0, error: "\(app.name) is protected")
        }
        let protected = SelfProtection.pids(listing: listing)
        var roots = liveGroupPids(for: app.name)
        if roots.isEmpty {
            // libproc could not read the group (or a caller supplied pids with
            // no listing); fall back to the snapshot. The protection check
            // below still refuses the whole call if any of them is our own
            // process or an ancestor.
            roots = app.pids.filter { $0 > 1 }
        }
        guard !roots.isEmpty else {
            return FreezeOutcome(ok: false, procs: 0, error: "\(app.name) is not running")
        }
        guard roots.allSatisfy({ !protected.contains($0) }) else {
            return FreezeOutcome(ok: false, procs: 0, error: "\(app.name) is protected")
        }

        var target = Set<pid_t>()
        var stoppedByUs = Set<pid_t>()
        var alreadyStopped = Set<pid_t>()
        var converged = false
        // Four passes: the first stops the live group, the next catches
        // helpers spawned while the previous signal batch was in flight.
        for round in 0 ..< 4 {
            let live = liveGroupPids(for: app.name)
            if !live.isEmpty { roots = live }
            target = Set(Self.treePids(roots: roots, listing: listing))
            // First pass signals every member, including pids libproc can no
            // longer read (they are dead; kill is harmless). Later passes only
            // chase members the kernel still reports as running. A pid with no
            // record is treated as gone, not as a failure.
            let pending: [pid_t]
            if round == 0 {
                alreadyStopped = Set(target.filter { status(of: $0) == 4 })
                pending = Array(target)
            } else {
                pending = target.filter { (status(of: $0) ?? 4) != 4 }
            }
            if pending.isEmpty { converged = true; break }
            _ = signaler(pending, SIGSTOP)
            stoppedByUs.formUnion(pending)
        }
        if !converged {
            let live = liveGroupPids(for: app.name)
            if !live.isEmpty { roots = live }
            target = Set(Self.treePids(roots: roots, listing: listing))
            converged = target.allSatisfy { (status(of: $0) ?? 4) == 4 }
        }
        guard converged else {
            // Never half-freeze: an app with one running helper next to a
            // stopped UI is the wedged state this feature exists to avoid.
            // Roll back only what this call stopped; a member that was already
            // stopped before we began was not ours to resume.
            _ = signaler(Array(stoppedByUs.subtracting(alreadyStopped)), SIGCONT)
            return FreezeOutcome(
                ok: false,
                procs: 0,
                error: "could not freeze every part of \(app.name); nothing was frozen"
            )
        }
        // Record every pid we aimed at. A pid that exited mid-freeze is
        // harmless to SIGCONT later, and keeping it means a caller that
        // supplied pids without a readable listing still gets a full record.
        let recorded = target.sorted()
        frozen[app.name] = FrozenEntry(
            pids: recorded,
            at: Int64(clock().timeIntervalSince1970 * 1000),
            memMB: app.memMB
        )
        saveFrozen()
        return FreezeOutcome(ok: true, procs: recorded.count)
    }

    public func thaw(name: String, liveApps: [SampledApp]? = nil) -> FreezeOutcome {
        let recorded = frozen[name]?.pids ?? []
        var known = Set(recorded)
        known.formUnion(liveGroupPids(for: name))
        if let live = liveApps?.first(where: { $0.name == name }) {
            known.formUnion(live.pids)
        }
        guard !known.isEmpty else {
            frozen.removeValue(forKey: name)
            saveFrozen()
            return FreezeOutcome(ok: true, procs: 0)
        }
        // SIGCONT on a running process is harmless, so resume the whole tree
        // rather than guessing which member was stopped. This is what un-wedges
        // a terminal whose shell children were never in our record.
        let all = Self.treePids(roots: Array(known), listing: listing)
        let signalled = signaler(all, SIGCONT)

        // A terminal session's shell, login and pty host are *ancestors* of
        // the frozen binary, not descendants. Resuming only the recorded pids
        // can leave the terminal wedged even though the app itself resumed.
        // Continue the process groups of the pids and their nearest ancestors
        // as well; that is what lets the terminal accept input again.
        var groups = Set<pid_t>()
        for pid in all {
            var cursor: pid_t? = pid
            for _ in 0 ..< 4 {
                guard let current = cursor, current > 1 else { break }
                let group = getpgid(current)
                if group > 1, group != getpgrp() {
                    groups.insert(-group)
                }
                cursor = listing.parent(of: current)
            }
        }
        if !groups.isEmpty {
            _ = signaler(Array(groups), SIGCONT)
        }

        var stillStopped = all.filter { status(of: $0) == 4 }
        if !stillStopped.isEmpty {
            _ = signaler(stillStopped, SIGCONT)
            stillStopped = stillStopped.filter { status(of: $0) == 4 }
        }
        guard stillStopped.isEmpty else {
            // Keep the record: deleting it here is how a half-thawed app
            // becomes unrecoverable, with no row left that can resume it.
            return FreezeOutcome(
                ok: false,
                procs: signalled,
                error: "\(stillStopped.count) process(es) in \(name) are still stopped"
            )
        }
        frozen.removeValue(forKey: name)
        saveFrozen()
        return FreezeOutcome(ok: signalled > 0 || all.isEmpty, procs: signalled)
    }

    /// Quit path and pre-Nuclear. A frozen app left behind has no UI to thaw it.
    /// The panel also passes its snapshot, so a group stopped without a record
    /// (a crash, another tool, a job-control stop) is resumed too.
    public func thawAll(liveApps: [SampledApp]? = nil) -> Int {
        var names = Set(frozen.keys)
        if let liveApps {
            for app in liveApps where app.frozen || app.partial {
                names.insert(app.name)
            }
        }
        var thawed = 0
        for name in names {
            if thaw(name: name, liveApps: liveApps).ok { thawed += 1 }
        }
        return thawed
    }

    /// A lighter Activity Monitor force quit: SIGTERM first so the app can
    /// flush and quit on its own, then SIGKILL only what is still alive after
    /// the grace period. A frozen process is continued first — a stopped
    /// process cannot act on SIGTERM.
    public func kill(_ app: SampledApp, grace: TimeInterval = 2.0) async -> KillOutcome {
        guard Self.isPauseable(app.name) else {
            return KillOutcome(ok: false, terminated: 0, forced: 0, error: "\(app.name) is protected")
        }
        let protected = SelfProtection.pids(listing: listing)
        var roots = liveGroupPids(for: app.name)
        if roots.isEmpty {
            roots = app.pids.filter { $0 > 1 }
        }
        guard !roots.isEmpty else {
            frozen.removeValue(forKey: app.name)
            saveFrozen()
            return KillOutcome(ok: false, terminated: 0, forced: 0, error: "\(app.name) is not running")
        }
        guard roots.allSatisfy({ !protected.contains($0) }) else {
            return KillOutcome(ok: false, terminated: 0, forced: 0, error: "\(app.name) is protected")
        }
        let initial = Set(Self.treePids(roots: roots, listing: listing))
        let initialAlive = initial.filter { status(of: $0) != nil }

        // A frozen app must be continued before SIGTERM can be delivered.
        let stopped = initial.filter { status(of: $0) == 4 }
        if !stopped.isEmpty { _ = signaler(Array(stopped), SIGCONT) }
        if frozen.removeValue(forKey: app.name) != nil { saveFrozen() }

        _ = signaler(roots, SIGTERM)

        let deadline = clock().addingTimeInterval(max(0, grace))
        while clock() < deadline {
            if roots.allSatisfy({ status(of: $0) == nil }) { break }
            await sleeper(100_000_000)
        }

        // Count what SIGTERM actually achieved before the force pass, so a
        // process that needed SIGKILL is not reported as a clean exit.
        let terminated = initialAlive.filter { status(of: $0) == nil }.count

        // Force whatever is left: the current group (it may have respawned
        // helpers), and anything that was part of the tree when we began.
        var survivors = Set<pid_t>()
        for pid in Self.treePids(roots: liveGroupPids(for: app.name), listing: listing)
        where status(of: pid) != nil {
            survivors.insert(pid)
        }
        for pid in initial where status(of: pid) != nil {
            survivors.insert(pid)
        }
        let forced = survivors.isEmpty ? 0 : signaler(Array(survivors), SIGKILL)
        return KillOutcome(ok: true, terminated: terminated, forced: forced)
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
        // Positive pids are processes; pids below -1 are process groups.
        // -1 (every process we may signal) and 0/1 are never sent.
        for pid in Set(pids) where pid < -1 || pid > 1 {
            // `Darwin.` because this actor now has a kill(_:) method, which
            // would otherwise shadow the C function inside the type.
            if Darwin.kill(pid, signal) == 0 { count += 1 }
        }
        return count
    }
}

extension Sampler: SampleProviding {}
