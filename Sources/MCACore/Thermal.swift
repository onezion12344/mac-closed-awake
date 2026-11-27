import Foundation

public enum ThermalLevel: String, Equatable, Sendable {
    case nominal
    case fair
    case serious
    case critical

    public init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }

    public var isHot: Bool { self == .serious || self == .critical }
}

public protocol ThermalStateProviding: Sendable {
    func current() -> ThermalLevel
}

public struct ProcessInfoThermalState: ThermalStateProviding {
    public init() {}
    public func current() -> ThermalLevel {
        ThermalLevel(ProcessInfo.processInfo.thermalState)
    }
}

/// Demotes up to three background CPU burners while the machine is thermally
/// constrained, and promotes them again when it cools. Apps with a rule are
/// skipped: the rule engine owns those, and two owners would fight.
@MainActor
public final class ThermalGuard {
    nonisolated public static let cpuThreshold = 8.0
    nonisolated public static let maxDemotions = 3
    nonisolated public static let notifyInterval: TimeInterval = 5 * 60

    public private(set) var level: ThermalLevel
    public private(set) var lastError: String?

    private let rules: RulesStore
    private let sampler: any SampleProviding
    private let notifier: SessionNotifying
    private let thermal: ThermalStateProviding
    private let enabled: () -> Bool
    private let frontBundleId: () -> String?
    private let hasRule: (String) -> Bool
    private let now: () -> Date
    private var lastNotify: Date?
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private var stepping = false

    public init(
        rules: RulesStore,
        sampler: any SampleProviding,
        thermal: ThermalStateProviding = ProcessInfoThermalState(),
        notifier: SessionNotifying = NoopNotifier(),
        enabled: @escaping () -> Bool,
        frontBundleId: @escaping () -> String?,
        hasRule: @escaping (String) -> Bool,
        now: @escaping () -> Date = Date.init
    ) {
        self.rules = rules
        self.sampler = sampler
        self.thermal = thermal
        self.notifier = notifier
        self.enabled = enabled
        self.frontBundleId = frontBundleId
        self.hasRule = hasRule
        self.now = now
        self.level = thermal.current()
    }

    public func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.step()
            }
        }
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.step()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stop() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        timer?.invalidate()
        timer = nil
    }

    public func step() async {
        guard !stepping else { return }
        stepping = true
        defer { stepping = false }

        level = thermal.current()
        guard enabled() else {
            await rules.promotePinned()
            return
        }
        guard level.isHot else {
            await rules.promotePinned()
            return
        }

        let snapshot = await sampler.snapshot()
        let candidates = Self.candidates(
            from: snapshot.apps,
            frontBundleId: frontBundleId(),
            hasRule: hasRule
        )
        guard !candidates.isEmpty else { return }

        await rules.applyPids(candidates.flatMap(\.pids), mode: .eco, keep: true)
        let timestamp = now()
        if lastNotify == nil || timestamp.timeIntervalSince(lastNotify!) >= Self.notifyInterval {
            lastNotify = timestamp
            let names = candidates.map(\.name).joined(separator: ", ")
            await notifier.notify(
                title: "🌡️ Thermal guard active",
                body: "Slowed \(names) to keep the Mac cool. They return to normal when it cools."
            )
        }
    }

    /// Identity is the bundle id, never the display name. A front app whose
    /// name differs from its bundle label (Docker Desktop ships as `Docker`)
    /// must not be demoted, and a ruled app must not be demoted against its
    /// rule. Apps without a bundle id cannot own a rule, so only the front
    /// comparison needs the nil guard — a nil front excludes nothing.
    public static func candidates(
        from apps: [SampledApp],
        frontBundleId: String?,
        hasRule: (String) -> Bool,
        limit: Int = maxDemotions
    ) -> [SampledApp] {
        apps
            .filter {
                $0.cpu >= cpuThreshold
                    && !$0.frozen
                    && !(frontBundleId != nil && $0.bundleId == frontBundleId)
                    && !ProcessFilter.neverNames.contains($0.name)
                    && !($0.bundleId.map(hasRule) ?? false)
            }
            .sorted { $0.cpu > $1.cpu }
            .prefix(limit)
            .map { $0 }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        timer?.invalidate()
    }
}
