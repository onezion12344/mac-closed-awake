import Foundation

// MARK: - Readings

/// A numeric temperature source. The SMC reader may not exist on every Mac
/// (or may be blocked by a future macOS), so every consumer must handle nil
/// and fall back to `ProcessInfo.thermalState`.
public protocol TemperatureReading: Sendable {
    func celsius() -> Double?
}

/// Used when no sensor can be read. The UI says "thermal pressure" instead of
/// inventing a number.
public struct NoTemperatureSensor: TemperatureReading {
    public init() {}
    public func celsius() -> Double? { nil }
}

/// System-wide CPU busy fraction (0…1), not just the apps Workload lists.
/// Backpack Mode must see the whole machine, including hidden system work.
public protocol SystemLoadReading: Sendable {
    func busyFraction() -> Double?
}

public final class MachSystemLoad: SystemLoadReading, @unchecked Sendable {
    private var previous: (total: UInt64, busy: UInt64)?
    private let lock = NSLock()

    public init() {}

    public func busyFraction() -> Double? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)
        let total = user + system + idle + nice
        let busy = total - idle

        lock.lock()
        defer { lock.unlock() }
        guard let previous, total > previous.total, busy >= previous.busy else {
            self.previous = (total, busy)
            return nil
        }
        let totalDelta = total - previous.total
        let busyDelta = busy - previous.busy
        self.previous = (total, busy)
        guard totalDelta > 0 else { return nil }
        return min(1, max(0, Double(busyDelta) / Double(totalDelta)))
    }
}

// MARK: - Pure policy

extension ThermalLevel {
    /// Ordered severity for threshold comparisons.
    public var severity: Int {
        switch self {
        case .nominal: return 0
        case .fair: return 1
        case .serious: return 2
        case .critical: return 3
        }
    }
}

public enum BackpackCommand: Equatable, Sendable {
    /// Bundle ids (or binary names) whose scheduler priority should drop.
    case lowerPriority([String])
    /// App identifiers to SIGSTOP.
    case freeze([String])
    /// The Mac is too hot to stay awake safely. End the session.
    case restoreSleep
}

public struct BackpackPlan: Equatable, Sendable {
    public let commands: [BackpackCommand]
    /// True when the threshold is met this tick.
    public let triggered: Bool
    /// True when the guard was previously active and the Mac has now cooled
    /// past the hysteresis band.
    public let cooling: Bool
    public let reason: String

    public init(
        commands: [BackpackCommand],
        triggered: Bool,
        cooling: Bool,
        reason: String
    ) {
        self.commands = commands
        self.triggered = triggered
        self.cooling = cooling
        self.reason = reason
    }
}

/// A render-ready view of the guard, published by AppState. Views never read
/// the mutable guard directly.
public struct BackpackStatus: Equatable, Sendable {
    public var enabled: Bool
    public var active: Bool
    public var reason: String
    public var thermal: ThermalLevel
    public var temperatureC: Double?
    public var workloadPercent: Double
    public var frozenNames: [String]
    public var lastAction: Date?
    /// Nil when the Hall sensor is unavailable.
    public var lidClosed: Bool?
    /// False until the first guard tick has read the sensors. A nil
    /// temperature before that means "not sampled", not "no sensor".
    public var hasSample: Bool

    public init(
        enabled: Bool = false,
        active: Bool = false,
        reason: String = "",
        thermal: ThermalLevel = .nominal,
        temperatureC: Double? = nil,
        workloadPercent: Double = 0,
        frozenNames: [String] = [],
        lastAction: Date? = nil,
        lidClosed: Bool? = nil,
        hasSample: Bool = false
    ) {
        self.enabled = enabled
        self.active = active
        self.reason = reason
        self.thermal = thermal
        self.temperatureC = temperatureC
        self.workloadPercent = workloadPercent
        self.frozenNames = frozenNames
        self.lastAction = lastAction
        self.lidClosed = lidClosed
        self.hasSample = hasSample
    }
}

public enum BackpackPolicy {
    /// Five degrees below the trigger, so a fan spinning up does not flap
    /// between freeze and thaw every tick.
    public static let temperatureHysteresis = 5.0
    public static let workloadHysteresis = 10.0
    /// Freeze a couple of apps per evaluation, not the whole machine at once.
    public static let maxFreezePerStep = 2
    /// Apps above this footprint are biased but not auto-paused unless the
    /// owner explicitly allows large-app freezing. The reported hangs were
    /// exactly the 2–3 GB GUI apps.
    public static let largeAppThresholdMB = 1024

    /// Processes Backpack Mode must never auto-pause even when they are the
    /// biggest CPU user. Agents, terminals, IDEs and menu-bar proxies are the
    /// control plane for the owner's work; pausing one freezes the human's
    /// tools, not just the app. `bias` remains available for all of them.
    public static let protectedNames: Set<String> = [
        "claude", "claude.exe", "codex", "opencode",
        "orca", "orca agents", "terminal", "iterm", "iterm2", "warp",
        "visual studio code", "code", "cursor",
        "magpie", "ego lite", "macclosedawake", "mca-helper",
    ]

    public struct Input: Sendable {
        public let settings: BackpackSettings
        public let thermal: ThermalLevel
        public let temperatureC: Double?
        public let workloadPercent: Double
        public let apps: [SampledApp]
        public let alreadyFrozen: Set<String>
        public let appNamesWithRules: Set<String>
        public let wasActive: Bool
        /// Nil when the Hall sensor cannot be read; the guard then runs on the
        /// thermal signal alone rather than pretending the lid is open.
        public let lidClosed: Bool?
        /// Names the owner just unfroze by hand. They are left alone for the
        /// cooldown period so the next tick cannot immediately re-freeze them.
        public let cooldownNames: Set<String>
        /// Bundle ids that must never be auto-paused (non-regular apps,
        /// input methods, menu-bar utilities).
        public let protectedBundleIds: Set<String>

        public init(
            settings: BackpackSettings,
            thermal: ThermalLevel,
            temperatureC: Double?,
            workloadPercent: Double,
            apps: [SampledApp],
            alreadyFrozen: Set<String> = [],
            appNamesWithRules: Set<String> = [],
            wasActive: Bool = false,
            lidClosed: Bool? = nil,
            cooldownNames: Set<String> = [],
            protectedBundleIds: Set<String> = []
        ) {
            self.settings = settings
            self.thermal = thermal
            self.temperatureC = temperatureC
            self.workloadPercent = workloadPercent
            self.apps = apps
            self.alreadyFrozen = alreadyFrozen
            self.appNamesWithRules = appNamesWithRules
            self.wasActive = wasActive
            self.lidClosed = lidClosed
            self.cooldownNames = cooldownNames
            self.protectedBundleIds = protectedBundleIds
        }
    }

    public static func triggered(_ input: Input) -> Bool {
        switch input.settings.basis {
        case .temperature:
            if let value = input.temperatureC {
                return value >= input.settings.effectiveTemperature
            }
            return input.thermal.severity >= input.settings.intensity.thermalTrigger.severity
        case .workload:
            return input.workloadPercent >= input.settings.effectiveWorkload
        }
    }

    public static func cooled(_ input: Input) -> Bool {
        switch input.settings.basis {
        case .temperature:
            if let value = input.temperatureC {
                return value <= input.settings.effectiveTemperature - temperatureHysteresis
            }
            return input.thermal.severity < input.settings.intensity.thermalTrigger.severity
        case .workload:
            return input.workloadPercent <= max(0, input.settings.effectiveWorkload - workloadHysteresis)
        }
    }

    public static func plan(_ input: Input) -> BackpackPlan {
        guard input.settings.enabled else {
            return BackpackPlan(commands: [], triggered: false, cooling: false, reason: "Off")
        }

        // A Mac on a desk is not "in a bag". When the lid is open, stop
        // acting and release whatever this guard paused.
        if input.settings.onlyWhenLidClosed, input.lidClosed == false {
            let critical = input.settings.restoreSleep && input.thermal == .critical
            return BackpackPlan(
                commands: critical ? [.restoreSleep] : [],
                triggered: critical,
                cooling: input.wasActive,
                reason: "Lid open"
            )
        }

        let hot = triggered(input)
        let criticalHeat = input.thermal == .critical
            || (input.temperatureC.map {
                $0 >= input.settings.effectiveTemperature + 8
            } ?? false)
        let mustSleep = input.settings.restoreSleep && criticalHeat

        guard hot else {
            let cooling = input.wasActive && cooled(input)
            return BackpackPlan(
                commands: mustSleep ? [.restoreSleep] : [],
                triggered: mustSleep,
                cooling: cooling,
                reason: reason(input)
            )
        }

        var commands: [BackpackCommand] = []
        let candidates = orderedCandidates(input)

        // A rule the owner set in Workload is a deliberate bias; do not
        // overwrite it. Freezing is still allowed because it is reversible
        // and does not rewrite the rule.
        let biasCandidates = candidates.filter {
            !input.appNamesWithRules.contains($0.name)
        }
        if input.settings.lowerPriority, !biasCandidates.isEmpty {
            commands.append(.lowerPriority(biasCandidates.map(\.id)))
        }

        if input.settings.freezeApps {
            let freezable = candidates
                .filter { !input.alreadyFrozen.contains($0.name) }
                .filter { !input.cooldownNames.contains($0.name) }
                .filter { !protectedNames.contains($0.name.lowercased()) }
                .filter { app in
                    if !input.settings.allowLargeAppFreeze,
                       app.memMB >= largeAppThresholdMB {
                        return false
                    }
                    // A bare binary launched by a protected host (Orca,
                    // Terminal, Claude Code) is part of that session even if
                    // its own name is generic, such as node or python.
                    if app.kind == "bin",
                       app.origins.contains(where: {
                           protectedNames.contains($0.name.lowercased())
                       }) {
                        return false
                    }
                    guard let bundleId = app.bundleId else { return true }
                    return !input.protectedBundleIds.contains(bundleId)
                }
                .prefix(maxFreezePerStep)
            if !freezable.isEmpty {
                commands.append(.freeze(freezable.map(\.name)))
            }
        }

        if mustSleep {
            commands.append(.restoreSleep)
        }

        return BackpackPlan(
            commands: commands,
            triggered: true,
            cooling: false,
            reason: reason(input)
        )
    }

    /// Safety filter and ordering. The order is the whole point of the
    /// feature: an emergency freeze should not take the owner's editor first.
    public static func orderedCandidates(_ input: Input) -> [SampledApp] {
        let settings = input.settings
        let whitelist = Set(settings.whitelist)
        let blacklist = Set(settings.blacklist)
        let customRank: [String: Int] = Dictionary(
            uniqueKeysWithValues: settings.customOrder.enumerated().map { ($1, $0) }
        )

        let eligible = input.apps.filter { app in
            guard !app.frozen, !app.partial else { return false }
            guard !input.alreadyFrozen.contains(app.name) else { return false }
            guard !ProcessFilter.neverNames.contains(app.name) else { return false }
            guard app.name != "mca-helper" else { return false }
            if let bundleId = app.bundleId {
                guard !bundleId.hasPrefix("com.apple.") else { return false }
                guard !whitelist.contains(bundleId) else { return false }
            } else {
                guard !whitelist.contains(app.name) else { return false }
            }
            return true
        }

        func customOrder(_ app: SampledApp) -> Int {
            customRank[app.bundleId ?? app.name] ?? customRank[app.name] ?? Int.max
        }
        func blacklistRank(_ app: SampledApp) -> Int {
            blacklist.contains(app.bundleId ?? "") || blacklist.contains(app.name) ? 0 : 1
        }

        return eligible.sorted { lhs, rhs in
            let leftBlack = blacklistRank(lhs)
            let rightBlack = blacklistRank(rhs)
            if leftBlack != rightBlack { return leftBlack < rightBlack }

            switch settings.freezeOrder {
            case .usage:
                if lhs.cpu != rhs.cpu { return lhs.cpu > rhs.cpu }
                if lhs.memMB != rhs.memMB { return lhs.memMB > rhs.memMB }
            case .importance:
                // Bare binaries and small background bundles are the least
                // likely to hold the document the owner is coming back to.
                let leftBin = lhs.kind == "bin" ? 0 : 1
                let rightBin = rhs.kind == "bin" ? 0 : 1
                if leftBin != rightBin { return leftBin < rightBin }
                if lhs.memMB != rhs.memMB { return lhs.memMB < rhs.memMB }
                if lhs.cpu != rhs.cpu { return lhs.cpu < rhs.cpu }
            case .myList:
                let left = customOrder(lhs)
                let right = customOrder(rhs)
                if left != right { return left < right }
                if lhs.cpu != rhs.cpu { return lhs.cpu > rhs.cpu }
                if lhs.memMB != rhs.memMB { return lhs.memMB > rhs.memMB }
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    public static func reason(_ input: Input) -> String {
        switch input.settings.basis {
        case .temperature:
            if let value = input.temperatureC {
                return String(
                    format: "%.0f°C / %.0f°C",
                    value,
                    input.settings.effectiveTemperature
                )
            }
            return "Thermal pressure \(input.thermal.rawValue)"
        case .workload:
            return String(
                format: "%.0f%% / %.0f%% CPU",
                input.workloadPercent,
                input.settings.effectiveWorkload
            )
        }
    }
}
