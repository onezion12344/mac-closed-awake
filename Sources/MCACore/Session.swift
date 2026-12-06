import Foundation

public enum SessionKind: String, Equatable, Sendable {
    case idle
    case timed
    case forever
}

public struct SessionSnapshot: Equatable, Sendable {
    public let kind: SessionKind
    public let remaining: Int
    public let totalDuration: Int

    public var isActive: Bool { kind != .idle }
    public var forever: Bool { kind == .forever }

    public init(kind: SessionKind, remaining: Int, totalDuration: Int) {
        self.kind = kind
        self.remaining = remaining
        self.totalDuration = totalDuration
    }
}

/// Pure countdown state. Time is injected so a crash-resume or a missed wake
/// can be replayed in a unit test without sleeping.
public struct SessionEngine: Equatable {
    public private(set) var kind: SessionKind = .idle
    public private(set) var remaining: Int = 0
    public private(set) var totalDuration: Int = 0
    private var lastTick: Date?

    public init() {}

    public var snapshot: SessionSnapshot {
        SessionSnapshot(kind: kind, remaining: remaining, totalDuration: totalDuration)
    }

    public mutating func startForever(now: Date) {
        kind = .forever
        remaining = -1
        totalDuration = 0
        lastTick = now
    }

    public mutating func startTimed(seconds: Int, now: Date) {
        guard seconds > 0 else {
            startForever(now: now)
            return
        }
        kind = .timed
        remaining = seconds
        totalDuration = seconds
        lastTick = now
    }

    public mutating func stop() {
        kind = .idle
        remaining = 0
        totalDuration = 0
        lastTick = nil
    }

    public mutating func restore(isAwake: Bool, remaining: Int, totalDuration: Int, now: Date) {
        guard isAwake else {
            stop()
            return
        }
        if remaining < 0 {
            self.kind = .forever
            self.remaining = -1
            self.totalDuration = 0
        } else if remaining > 0 {
            self.kind = .timed
            self.remaining = remaining
            self.totalDuration = max(totalDuration, remaining)
        } else {
            stop()
            return
        }
        lastTick = now
    }

    /// Advances to `now`. Returns true only on the transition that expires a
    /// timed session, so the caller re-enables sleep exactly once.
    @discardableResult
    public mutating func advance(to now: Date) -> Bool {
        guard kind != .idle else { return false }
        guard let previous = lastTick else {
            lastTick = now
            return false
        }
        let elapsed = Int(now.timeIntervalSince(previous))
        guard elapsed > 0 else { return false }
        lastTick = previous.addingTimeInterval(TimeInterval(elapsed))
        guard kind == .timed else { return false }
        remaining -= elapsed
        if remaining <= 0 {
            stop()
            return true
        }
        return false
    }
}

public enum SessionError: LocalizedError {
    case invalidDuration
    case helperUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidDuration: return "Duration must be a positive number of seconds."
        case .helperUnavailable(let detail): return detail
        }
    }
}

/// Owns the session state machine, persistence and its 1 s/5 s loops.
///
/// The loop only exists while a session is active. `automaticallyTicks=false`
/// is for tests: they drive `tickForTesting()` directly and never wait on wall
/// clock time.
@MainActor
public final class SessionStore {
    public let configURL: URL
    public private(set) var engine: SessionEngine
    public private(set) var lastError: String?
    public var onChange: ((SessionSnapshot) -> Void)?

    private let helper: HelperSending
    private let power: PowerReading
    private let display: DisplayAsserting
    private let notifier: SessionNotifying
    private let clock: () -> Date
    private let graceDuration: TimeInterval
    private let automaticallyTicks: Bool
    private var config: AppConfig
    private var timerTask: Task<Void, Never>?
    private var graceTask: Task<Void, Never>?
    private var tickCount = 0
    private var isStarting = false
    /// Percent thresholds already announced this discharge. In-memory only:
    /// a relaunch at 2% may warn again, which is safer than staying silent.
    private var notifiedBatteryPercents: Set<Int> = []
    /// Bumped by every stop. An in-flight start compares it after each await;
    /// a stop that lands mid-DISABLE must not be undone by the start resuming.
    private var generation = 0

    /// The UI and tests read this instead of the task handle.
    public var graceActive: Bool { graceTask != nil }

    public init(
        helper: HelperSending = HelperClient(),
        configURL: URL = AppConfig.defaultStoreURL(),
        power: PowerReading = PMSetPowerReader(),
        display: DisplayAsserting = DisplayAssertion(),
        notifier: SessionNotifying = NoopNotifier(),
        clock: @escaping () -> Date = Date.init,
        graceDuration: TimeInterval = 60,
        automaticallyTicks: Bool = true
    ) {
        self.helper = helper
        self.configURL = configURL
        self.power = power
        self.display = display
        self.notifier = notifier
        self.clock = clock
        self.graceDuration = graceDuration
        self.automaticallyTicks = automaticallyTicks
        self.config = (try? AppConfig.load(from: configURL)) ?? AppConfig()
        // Grace only exists as a child of Force sleep. Normalize an older
        // config instead of showing a disabled-but-on toggle.
        if !self.config.forceSleep, self.config.sleepGrace {
            self.config.sleepGrace = false
        }
        var engine = SessionEngine()
        engine.restore(
            isAwake: config.isAwake,
            remaining: config.remaining,
            totalDuration: config.totalDuration,
            now: clock()
        )
        self.engine = engine
    }

    public var snapshot: SessionSnapshot { engine.snapshot }
    public var remaining: Int { engine.remaining }
    public var forever: Bool { engine.kind == .forever }
    public var currentConfig: AppConfig { config }

    /// Picks up a session that was running when the previous process died.
    public func resumeIfNeeded() async {
        engine.restore(
            isAwake: config.isAwake,
            remaining: config.remaining,
            totalDuration: config.totalDuration,
            now: clock()
        )
        // A timed session whose remaining time hit zero while the previous
        // process was dead has already expired; make sure sleep is restored.
        if config.isAwake && engine.kind == .idle {
            do {
                _ = try await helper.send("ENABLE")
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
            // A start that landed while ENABLE was in flight now owns the
            // engine and has persisted its own state. Restore its DISABLE
            // instead of overwriting the session with idle.
            guard engine.kind == .idle else {
                _ = try? await helper.send("DISABLE")
                applyDisplay()
                emit()
                startLoopIfNeeded()
                return
            }
            config.isAwake = false
            config.remaining = 0
            config.totalDuration = 0
            saveConfig()
        }
        guard engine.kind != .idle else {
            // 1.12's crash cleanup: a flag can outlive the session that set it
            // (a crash between DISABLE and persistence, or an unclean stop).
            // With nothing on disk owning it, the Mac would never sleep again.
            //
            // Only the copy using the real config directory may do this. A
            // smoke/dev copy pointed at MCA_CONFIG_DIR must not clear the
            // installed app's live Forever session over the shared socket.
            if ProcessInfo.processInfo.environment["MCA_CONFIG_DIR"] == nil,
               (try? HelperClient.parseFlag(await helper.send("STATUS"))) == true,
               engine.kind == .idle {
                _ = try? await helper.send("ENABLE")
                debugLog("cleared a stale sleep-disabled flag with no session")
            }
            applyDisplay()
            emit()
            return
        }
        let token = generation
        do {
            _ = try await helper.send("DISABLE")
            guard token == generation, engine.kind != .idle else {
                // stop() ran while DISABLE was in flight, and its ENABLE came
                // first. Put sleep back rather than leave it disabled with no
                // session owning it.
                _ = try? await helper.send("ENABLE")
                return
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        applyDisplay()
        emit()
        startLoopIfNeeded()
    }

    public func start(_ seconds: Int) async throws {
        guard seconds > 0 else { throw SessionError.invalidDuration }
        try await begin { $0.startTimed(seconds: seconds, now: $1) }
    }

    public func startForever() async throws {
        try await begin { $0.startForever(now: $1) }
    }

    public func stop(reason: String = "") async {
        generation &+= 1
        timerTask?.cancel()
        timerTask = nil
        cancelGrace()
        do {
            _ = try await helper.send("ENABLE")
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        engine.stop()
        config.isAwake = false
        config.remaining = 0
        config.totalDuration = 0
        applyDisplay()
        saveConfig()
        emit()
        if !reason.isEmpty { debugLog("session stopped: \(reason)") }
    }

    /// Best-effort invariant enforcement. macOS can clear `disablesleep` after
    /// maintenance wake, clamshell changes or thermal sleep.
    public func reconcile() async {
        guard engine.kind != .idle else { return }
        let token = generation
        do {
            _ = try await helper.send("DISABLE")
            // A stop (or an expiry) that landed during the call may have
            // already sent ENABLE. Ours arrived later, so undo it.
            guard token == generation, engine.kind != .idle else {
                _ = try? await helper.send("ENABLE")
                return
            }
            if lastError != nil { lastError = nil; emit() }
        } catch {
            if lastError != error.localizedDescription {
                lastError = error.localizedDescription
                emit()
            }
        }
        await checkBattery()
    }

    public func tickForTesting() async {
        await tick()
    }

    public func setKeepDisplayAwake(_ enabled: Bool) {
        config.keepDisplayAwake = enabled
        saveConfig()
        applyDisplay()
        emit()
    }

    public func setBatteryProtect(_ enabled: Bool) {
        config.batteryProtect = enabled
        if !enabled { cancelGrace() }
        saveConfig()
        emit()
    }

    public func setSleepGrace(_ enabled: Bool) {
        // Grace is a child of Force sleep; without it there is nothing to
        // delay. The UI disables the control, this is the defensive guard.
        guard config.forceSleep || !enabled else { return }
        config.sleepGrace = enabled
        if !enabled { cancelGrace() }
        saveConfig()
        emit()
    }

    public func setForceSleep(_ enabled: Bool) {
        config.forceSleep = enabled
        if !enabled {
            // One-minute grace only exists to delay a forced sleep.
            config.sleepGrace = false
            cancelGrace()
        }
        saveConfig()
        emit()
    }

    public func setBatteryNotify(_ enabled: Bool) {
        config.batteryNotify = enabled
        saveConfig()
        emit()
    }

    public func setLowMotionInLowPower(_ enabled: Bool) {
        config.lowMotionInLowPower = enabled
        saveConfig()
        emit()
    }

    public func setBatteryWarnPercents(_ percents: [Int]) {
        let clean = Array(Set(percents.filter { $0 > 2 && $0 <= 99 })).sorted(by: >)
        config.batteryWarnPercents = clean
        saveConfig()
        emit()
    }

    /// Starts the 3-month Pro trial on the first launch of this build. A
    /// licensed user also gets a start timestamp, but the licence branch wins.
    public func startTrialIfNeeded(now: Date = Date()) {
        guard config.trialStartedAt == nil else { return }
        config.trialStartedAt = Trial.startMillis(now: now)
        saveConfig()
        emit()
    }

    public func setThermalGuard(_ enabled: Bool) {
        config.thermalGuard = enabled
        saveConfig()
        emit()
    }

    public func setAgentNativeRules(_ enabled: Bool) {
        config.agentNativeRules = enabled
        saveConfig()
        emit()
    }

    public func setRestoreWindow(_ enabled: Bool) {
        config.restoreWindow = enabled
        saveConfig()
    }

    public func setPinWindow(_ enabled: Bool) {
        config.pinWindow = enabled
        saveConfig()
    }

    public func setFrostOverlay(_ enabled: Bool) {
        // Preserve the chosen style when the overlay is re-enabled.
        if enabled, config.frostEffect == .off { config.frostEffect = .frost }
        if !enabled { config.frostEffect = .off }
        saveConfig()
    }

    public func setFrostEffect(_ effect: FrostEffect) {
        config.frostEffect = effect
        saveConfig()
    }

    public func setFrostVisibility(_ value: FrostVisibility) {
        config.frostVisibility = value
        saveConfig()
    }

    public func setFrostAnimation(_ value: FrostAnimation) {
        config.frostAnimation = value
        saveConfig()
    }

    public func setSetupCompleted(_ completed: Bool) {
        config.setupCompleted = completed
        saveConfig()
        emit()
    }

    public func setLanguage(_ language: AppLanguage) {
        config.language = language
        saveConfig()
        emit()
    }

    public func setUIWritingStyle(_ style: UIWritingStyle) {
        config.uiStyle = style
        saveConfig()
        emit()
    }

    /// One atomic write for the whole Backpack block. The guard re-reads it on
    /// its next tick; toggling it never needs a relaunch.
    public func setBackpack(_ settings: BackpackSettings) {
        config.backpack = settings
        saveConfig()
        emit()
    }

    public func setWindowBounds(_ bounds: WindowBounds?) {
        config.windowBounds = bounds
        saveConfig()
    }

    public func applyLicence(code: String, verification: LicenceVerification) {
        config.licenseKey = code
        config.isPro = verification.valid
        config.proEmail = verification.email ?? ""
        saveConfig()
        emit()
    }

    public func clearLicence() {
        config.licenseKey = ""
        config.isPro = false
        config.proEmail = ""
        saveConfig()
        emit()
    }

    public func setHelperInstalled(_ installed: Bool) {
        config.helperInstalled = installed
        saveConfig()
    }

    public func setNuclearSudoInstalled(_ installed: Bool) {
        config.nuclearSudoInstalled = installed
        saveConfig()
    }

    /// Called from application termination. It must not throw: nothing can be
    /// reported after the process exits.
    ///
    /// Quitting an idle copy must not send ENABLE. Two builds can share the
    /// same helper socket (a dev copy beside the installed app), and the one
    /// that did not own the session would otherwise silently restore sleep
    /// under the one that did.
    public func shutdown() async {
        guard snapshot.kind != .idle || currentConfig.isAwake else { return }
        await stop(reason: "quit")
    }

    // MARK: - Internals

    private func begin(_ mutate: (inout SessionEngine, Date) -> Void) async throws {
        guard !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        // A new session starts a new discharge story; warnings may fire again.
        notifiedBatteryPercents.removeAll()

        let previousEngine = engine
        let previousConfig = config
        let token = generation
        var next = engine
        mutate(&next, clock())
        engine = next
        config.isAwake = true
        config.remaining = next.remaining
        config.totalDuration = next.totalDuration
        saveConfig()

        do {
            _ = try await helper.send("DISABLE")
            guard token == generation else {
                // stop() ran while DISABLE was in flight. Its ENABLE came
                // first, so ours would otherwise leave sleep disabled with no
                // session owning it.
                _ = try? await helper.send("ENABLE")
                throw SessionError.helperUnavailable("Start cancelled.")
            }
            lastError = nil
        } catch {
            guard token == generation else {
                throw SessionError.helperUnavailable("Start cancelled.")
            }
            engine = previousEngine
            config = previousConfig
            saveConfig()
            lastError = error.localizedDescription
            emit()
            throw SessionError.helperUnavailable(error.localizedDescription)
        }
        applyDisplay()
        emit()
        startLoopIfNeeded()
    }

    private func startLoopIfNeeded() {
        guard automaticallyTicks, timerTask == nil else { return }
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
                await self?.tick()
            }
        }
    }

    private func tick() async {
        guard engine.kind != .idle else { return }
        let before = engine.snapshot
        let expired = engine.advance(to: clock())
        let after = engine.snapshot
        if after != before || expired {
            config.remaining = after.remaining
            config.totalDuration = after.totalDuration
            saveConfig()
            emit()
        }
        if expired {
            await expire()
            return
        }
        tickCount += 1
        if tickCount % 5 == 0 { await reconcile() }
    }

    private func expire() async {
        let token = generation
        timerTask?.cancel()
        timerTask = nil
        do {
            _ = try await helper.send("ENABLE")
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        // A stop already persisted the idle state and sent its own ENABLE; a
        // start owns a live session, which this expiry must neither wipe nor
        // leave with sleep enabled.
        guard token == generation else { return }
        guard engine.kind == .idle else {
            _ = try? await helper.send("DISABLE")
            return
        }
        engine.stop()
        config.isAwake = false
        config.remaining = 0
        config.totalDuration = 0
        applyDisplay()
        saveConfig()
        emit()
    }

    private func checkBattery() async {
        guard engine.kind != .idle else { return }
        let reading = await power.snapshot()
        // stop() may have landed while the power read was in flight. Starting
        // a grace here would leave a timer nothing owns, and its finish would
        // force-sleep a Mac with no session — or a session started later.
        guard engine.kind != .idle else { return }
        // Grace is a child of Force sleep: without force sleep, critical
        // battery restores sleep immediately instead of waiting 60 seconds.
        let graceEnabled = config.sleepGrace && config.forceSleep
        let action = BatteryGuard.evaluate(
            reading,
            protect: config.batteryProtect,
            graceEnabled: graceEnabled,
            graceActive: graceTask != nil
        )
        await sendBatteryNotices(reading: reading, action: action)
        switch action {
        case .none:
            break
        case .cancelGrace:
            cancelGrace()
            if reading.onAC || (reading.percent ?? 0) > 2, config.batteryNotify {
                let notice = BatteryNoticeBuilder.powerRestored(inTime: reading.onAC)
                await notifier.notify(title: notice.title, body: notice.body)
            }
        case .beginGrace:
            // The critical notice (with the 60-second body) was already sent
            // by sendBatteryNotices. Only create the task here.
            guard engine.kind != .idle, graceTask == nil else { return }
            graceTask = Task { [weak self] in
                guard let self else { return }
                do {
                    try await Task.sleep(nanoseconds: UInt64(max(0, self.graceDuration) * 1_000_000_000))
                } catch {
                    return
                }
                await self.finishGrace()
            }
        case .restoreNow:
            await restoreForCriticalBattery()
        }
    }

    /// Warning and critical notices. The body is built from the protections,
    /// not just the percentage: 3% without battery protection is a different
    /// message from 3% with force sleep armed.
    private func sendBatteryNotices(reading: PowerSnapshot, action: BatteryAction) async {
        let highestWarn = config.batteryWarnPercents.max() ?? 2
        if reading.onAC || (reading.percent ?? 100) > max(2, highestWarn) {
            notifiedBatteryPercents.removeAll()
        }
        guard config.batteryNotify, engine.kind != .idle, !reading.onAC, let percent = reading.percent else {
            return
        }
        for threshold in Set(config.batteryWarnPercents).sorted(by: >)
        where percent > 2
            && threshold > 2
            && percent <= threshold
            && !notifiedBatteryPercents.contains(threshold) {
            let notice = BatteryNoticeBuilder.warning(percent: percent, protect: config.batteryProtect)
            await notifier.notify(title: notice.title, body: notice.body)
            notifiedBatteryPercents.insert(threshold)
        }
        if percent <= 2 && !notifiedBatteryPercents.contains(2) {
            let notice = BatteryNoticeBuilder.critical(
                percent: percent,
                protect: config.batteryProtect,
                forceSleep: config.forceSleep,
                grace: action == .beginGrace
            )
            await notifier.notify(title: notice.title, body: notice.body)
            notifiedBatteryPercents.insert(2)
        }
    }

    private func finishGrace() async {
        graceTask = nil
        guard engine.kind != .idle else { return }
        let reading = await power.snapshot()
        guard engine.kind != .idle else { return }
        if reading.onAC || (reading.percent ?? 0) > 2 {
            if config.batteryNotify {
                let notice = BatteryNoticeBuilder.powerRestored(inTime: true)
                await notifier.notify(title: notice.title, body: notice.body)
            }
            return
        }
        if config.batteryNotify {
            let notice = BatteryNoticeBuilder.graceEnded(forceSleep: config.forceSleep)
            await notifier.notify(title: notice.title, body: notice.body)
        }
        await restoreForCriticalBattery()
    }

    private func restoreForCriticalBattery() async {
        let forceSleep = config.forceSleep
        await stop(reason: "critical battery")
        if forceSleep { _ = try? await helper.send("SLEEPNOW") }
    }

    private func cancelGrace() {
        graceTask?.cancel()
        graceTask = nil
    }

    private func applyDisplay() {
        let wanted = engine.kind != .idle && config.keepDisplayAwake
        display.setDisplayAwake(wanted, reason: "MacClosedAwake keeps the display awake")
    }

    private func saveConfig() {
        do {
            try config.save(to: configURL)
        } catch {
            debugLog("config save failed: \(error.localizedDescription)")
        }
    }

    private func emit() {
        onChange?(engine.snapshot)
    }

    private func debugLog(_ message: String) {
        FileHandle.standardError.write(Data("[MCA] \(message)\n".utf8))
    }
}
