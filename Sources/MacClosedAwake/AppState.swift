import AppKit
import Combine
import MCACore
import SwiftUI

struct Banner: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let tone: BannerView.Tone
}

enum NuclearMode: String {
    case shutdown
    case restart
}

@MainActor
final class AppState: ObservableObject {
    // Core engines
    let session: SessionStore
    let rules: RulesStore
    let sampler: Sampler
    let helper: HelperClient
    let power: PowerReading
    let assertionReader: SleepAssertionReading
    private(set) var thermal: ThermalGuard!

    // Published snapshots — views never read mutable core state directly.
    @Published private(set) var sessionSnapshot: SessionSnapshot
    @Published private(set) var config: AppConfig
    @Published private(set) var memory: SampleSnapshot?
    @Published private(set) var rulesState: RulesState
    @Published private(set) var runningApps: [RunningApp] = []
    @Published private(set) var assertions: [SleepAssertion] = []
    @Published private(set) var assertionsUpdated: Date?
    @Published private(set) var helperSleepDisabled: Bool?
    @Published private(set) var lowPowerMode: Bool?
    @Published private(set) var helperError: String?
    @Published private(set) var thermalLevel: ThermalLevel
    @Published private(set) var powerSnapshot: PowerSnapshot?
    @Published private(set) var diskItems: [CleanupItem] = []
    @Published private(set) var scanningDisk = false
    @Published private(set) var frozenNames: [String] = []
    @Published private(set) var nuclearReady = false
    @Published private(set) var dashboardVisible = false
    @Published var busy: Set<String> = []
    @Published var banner: Banner?

    /// Wired by AppDelegate; the popover is not the dashboard window's owner.
    var openDashboardAction: (() -> Void)?
    var openSettingsAction: (() -> Void)?

    private let notifier: SystemNotifier
    private let workspaceListing = WorkspaceAppListing()
    private var focusWatcher: FocusWatcher?
    private var uiTimer: Timer?
    private var rulesTimer: Timer?
    private var healthTimer: Timer?
    private var memoryTimer: Timer?

    init() {
        let notifier = SystemNotifier()
        self.notifier = notifier
        let session = SessionStore(notifier: notifier)
        self.session = session
        self.rules = RulesStore()
        self.sampler = Sampler()
        self.helper = HelperClient()
        self.power = PMSetPowerReader()
        self.assertionReader = IOKitSleepAssertionReader()
        self.sessionSnapshot = session.snapshot
        self.config = session.currentConfig
        self.rulesState = rules.state(isPro: session.currentConfig.isPro)
        self.thermalLevel = ThermalLevel(ProcessInfo.processInfo.thermalState)
        self.thermal = ThermalGuard(
            rules: rules,
            sampler: sampler,
            notifier: notifier,
            enabled: { [weak self] in self?.config.thermalGuard ?? false },
            frontName: { [weak self] in self?.frontAppName },
            hasRule: { [weak self] name in self?.hasRule(named: name) ?? false }
        )
        session.onChange = { [weak self] snapshot in
            guard let self else { return }
            if snapshot != self.sessionSnapshot { self.sessionSnapshot = snapshot }
            let latest = self.session.currentConfig
            if latest != self.config { self.config = latest }
        }
    }

    deinit {
        uiTimer?.invalidate()
        rulesTimer?.invalidate()
        healthTimer?.invalidate()
        memoryTimer?.invalidate()
    }

    // MARK: - Lifecycle

    func start() {
        notifier.requestAuthorization()
        thermal.start()
        startTimers()
        Task {
            await session.resumeIfNeeded()
            refreshConfig()
            await refreshHelper()
            await refreshPower()
            await refreshMemory()
            refreshRunningApps()
            await rulesTick()
            await refreshAssertions()
        }
    }

    private func startTimers() {
        let ui = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickUI() }
        }
        RunLoop.main.add(ui, forMode: .common)
        uiTimer = ui

        let rules = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.rulesTickIfNeeded() }
        }
        RunLoop.main.add(rules, forMode: .common)
        rulesTimer = rules

        let health = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshHelper()
                await self?.refreshPower()
            }
        }
        RunLoop.main.add(health, forMode: .common)
        healthTimer = health
    }

    private func tickUI() {
        let snapshot = session.snapshot
        if snapshot != sessionSnapshot { sessionSnapshot = snapshot }
    }

    func setDashboardVisible(_ visible: Bool) {
        guard dashboardVisible != visible else { return }
        dashboardVisible = visible
        if visible {
            startMemoryTimer()
            Task {
                await refreshMemory()
                refreshRunningApps()
                await rulesTick()
                await refreshAssertions()
                await refreshHelper()
                await refreshPower()
                await refreshDiskIfNeeded()
            }
        } else {
            memoryTimer?.invalidate()
            memoryTimer = nil
        }
    }

    private func startMemoryTimer() {
        memoryTimer?.invalidate()
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refreshMemory() }
        }
        RunLoop.main.add(timer, forMode: .common)
        memoryTimer = timer
    }

    // MARK: - Config

    func refreshConfig() {
        config = session.currentConfig
        rulesState = rules.state(isPro: config.isPro)
        syncFocusWatcher()
    }

    private func setConfig(_ mutate: (SessionStore) -> Void) {
        mutate(session)
        refreshConfig()
    }

    // MARK: - Session actions

    func startTimed(_ seconds: Int) async {
        guard !busy.contains("session") else { return }
        busy.insert("session")
        defer { busy.remove("session") }
        do {
            try await session.start(seconds)
            banner = nil
        } catch {
            banner = Banner(text: error.localizedDescription, tone: .error)
        }
        refreshConfig()
    }

    func startForever() async {
        guard !busy.contains("session") else { return }
        busy.insert("session")
        defer { busy.remove("session") }
        do {
            try await session.startForever()
            banner = nil
        } catch {
            banner = Banner(text: error.localizedDescription, tone: .error)
        }
        refreshConfig()
    }

    func stopSession() async {
        guard !busy.contains("session") else { return }
        busy.insert("session")
        defer { busy.remove("session") }
        await session.stop()
        refreshConfig()
    }

    func setKeepDisplayAwake(_ enabled: Bool) {
        setConfig { $0.setKeepDisplayAwake(enabled) }
    }

    func setBatteryProtect(_ enabled: Bool) {
        setConfig { $0.setBatteryProtect(enabled) }
    }

    func setSleepGrace(_ enabled: Bool) {
        setConfig { $0.setSleepGrace(enabled) }
    }

    func setForceSleep(_ enabled: Bool) {
        setConfig { $0.setForceSleep(enabled) }
    }

    func setThermalGuard(_ enabled: Bool) {
        setConfig { $0.setThermalGuard(enabled) }
        Task { await thermal.step() }
    }

    func setRestoreWindow(_ enabled: Bool) {
        setConfig { $0.setRestoreWindow(enabled) }
    }

    func saveWindowBounds(_ bounds: WindowBounds?) {
        session.setWindowBounds(bounds)
        config = session.currentConfig
    }

    // MARK: - Memory / heat

    func refreshMemory() async {
        guard dashboardVisible else { return }
        memory = await sampler.snapshot()
        frozenNames = await sampler.frozenNames()
        thermalLevel = thermal.level
    }

    func freeze(_ app: SampledApp) async {
        guard !busy.contains("memory") else { return }
        busy.insert("memory")
        defer { busy.remove("memory") }
        let outcome = await sampler.freeze(app)
        if !outcome.ok {
            banner = Banner(text: outcome.error ?? "Could not freeze \(app.name).", tone: .error)
        } else {
            banner = nil
        }
        await refreshMemory()
    }

    func thaw(name: String) async {
        guard !busy.contains("memory") else { return }
        busy.insert("memory")
        defer { busy.remove("memory") }
        _ = await sampler.thaw(name: name, liveApps: memory?.apps)
        await refreshMemory()
    }

    func thawAll() async {
        guard !busy.contains("memory") else { return }
        busy.insert("memory")
        defer { busy.remove("memory") }
        _ = await sampler.thawAll()
        await refreshMemory()
    }

    // MARK: - Rules

    private var frontAppName: String? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        return front.localizedName
    }

    private func hasRule(named name: String) -> Bool {
        runningApps.first { $0.name == name }.map { rules.hasRule(bundleId: $0.bundleId) } ?? false
    }

    private func syncFocusWatcher() {
        let needsFocus = rulesState.activeCount > 0 || !rules.controlled.isEmpty
        guard needsFocus else {
            focusWatcher?.stop()
            return
        }
        if focusWatcher == nil {
            let watcher = FocusWatcher()
            watcher.onChange = { [weak self] _ in
                Task { @MainActor in await self?.rulesTick() }
            }
            focusWatcher = watcher
        }
        focusWatcher?.start()
    }

    func refreshRunningApps() {
        runningApps = workspaceListing.runningApps()
    }

    func rulesTickIfNeeded() async {
        if rulesState.activeCount == 0 && rules.controlled.isEmpty { return }
        await rulesTick()
    }

    func rulesTick() async {
        let front = focusWatcher?.currentBundleId
            ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        await rules.tick(frontBundleId: front, isPro: config.isPro)
        let next = rules.state(isPro: config.isPro)
        if next != rulesState { rulesState = next }
        syncFocusWatcher()
    }

    func setRule(bundleId: String, name: String, mode: RuleMode, pids: [pid_t]? = nil) async {
        guard !busy.contains("rules") else { return }
        busy.insert("rules")
        defer { busy.remove("rules") }
        let result = await rules.set(
            bundleId: bundleId,
            name: name,
            mode: mode,
            isPro: config.isPro,
            pids: pids
        )
        switch result {
        case .ok:
            banner = nil
        case .pro:
            banner = Banner(
                text: "Auto is a Pro feature. Free includes manual Eco and Full for up to five apps.",
                tone: .warning
            )
        case .limit(let limit):
            banner = Banner(
                text: "Free is limited to \(limit) active apps. Set another app to Full or unlock Pro.",
                tone: .warning
            )
        case .invalid:
            banner = Banner(text: "Could not save that rule.", tone: .error)
        }
        refreshConfig()
        await rulesTick()
    }

    func removeRule(bundleId: String, pids: [pid_t]? = nil) async {
        guard !busy.contains("rules") else { return }
        busy.insert("rules")
        defer { busy.remove("rules") }
        if !(await rules.remove(bundleId: bundleId, pids: pids)) {
            banner = Banner(text: "Could not remove that rule.", tone: .error)
        }
        refreshConfig()
        await rulesTick()
    }

    // MARK: - Sleep blockers

    func refreshAssertions() async {
        let reader = assertionReader
        let rows = await Task.detached(priority: .utility) { reader.assertions() }.value
        assertions = rows
        assertionsUpdated = Date()
    }

    enum BlockerAction: Equatable {
        case stop
        case quit
        case system
    }

    private static let systemBlockerNames: Set<String> = [
        "powerd", "coreaudiod", "WindowServer", "launchd", "loginwindow",
        "Dock", "Finder", "SystemUIServer", "ControlCenter", "Spotlight",
        "sharingd", "bluetoothd", "configd",
    ]

    func action(for assertion: SleepAssertion) -> BlockerAction {
        if assertion.name == "caffeinate" { return .stop }
        if Self.systemBlockerNames.contains(assertion.name) { return .system }
        if NSRunningApplication(processIdentifier: assertion.pid) != nil { return .quit }
        return .system
    }

    func stopBlocker(_ assertion: SleepAssertion) async {
        switch action(for: assertion) {
        case .stop:
            _ = kill(assertion.pid, SIGTERM)
        case .quit:
            NSRunningApplication(processIdentifier: assertion.pid)?.terminate()
        case .system:
            return
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        await refreshAssertions()
    }

    // MARK: - Disk

    func refreshDiskIfNeeded() async {
        guard diskItems.isEmpty, !scanningDisk else { return }
        await refreshDisk()
    }

    func refreshDisk() async {
        guard !scanningDisk else { return }
        scanningDisk = true
        diskItems = await DiskCleanup.scan()
        scanningDisk = false
    }

    func deleteCache(id: String) async {
        guard !scanningDisk else { return }
        scanningDisk = true
        do {
            let freed = try await Task.detached(priority: .utility) {
                try DiskCleanup.delete(id: id)
            }.value
            banner = Banner(
                text: "Freed \(DiskCleanup.format(kb: freed)).",
                tone: .info
            )
        } catch {
            banner = Banner(text: error.localizedDescription, tone: .error)
        }
        diskItems = await DiskCleanup.scan()
        scanningDisk = false
    }

    func purgeCaches() async {
        switch await DiskCleanup.purgeCaches() {
        case .success:
            banner = Banner(
                text: "Purge finished. It drops the disk buffer cache only — app memory is untouched.",
                tone: .info
            )
        case .failure(let error):
            banner = Banner(text: error.localizedDescription, tone: .error)
        }
    }

    func openInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: - Helper health

    func refreshHelper() async {
        do {
            let disabled = try await helper.sleepDisabled()
            let lowPower = try await helper.lowPowerMode()
            helperSleepDisabled = disabled
            lowPowerMode = lowPower
            if helperError != nil { helperError = nil }
        } catch {
            helperSleepDisabled = nil
            lowPowerMode = nil
            helperError = error.localizedDescription
        }
    }

    // MARK: - Power

    func refreshPower() async {
        powerSnapshot = await power.snapshot()
    }

    // MARK: - Licence and settings

    func activateLicence(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = Licence.verify(trimmed)
        guard result.valid else {
            banner = Banner(text: result.reason ?? "Invalid activation code.", tone: .error)
            return
        }
        session.applyLicence(code: trimmed, verification: result)
        refreshConfig()
        banner = Banner(text: "Pro activated for \(result.email ?? "this Mac").", tone: .info)
    }

    func deactivateLicence() {
        session.clearLicence()
        refreshConfig()
    }

    func openUpgrade() {
        let url = URL(
            string: "https://buy.stripe.com/test_eVqaER2GQdWaars23a4ko0s"
        )!
        NSWorkspace.shared.open(url)
    }

    func openREADME() {
        NSWorkspace.shared.open(URL(string: "https://github.com/onezion12344/mac-closed-awake")!)
    }

    var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "2.0.0"
    }

    // MARK: - Nuclear

    func refreshNuclearReady() async {
        nuclearReady = config.nuclearSudoInstalled
    }

    func runNuclear(_ mode: NuclearMode) async {
        guard !busy.contains("nuclear") else { return }
        busy.insert("nuclear")
        defer { busy.remove("nuclear") }
        // Filled by the Task 5 installer; until then it refuses cleanly rather
        // than pretending to shut the machine down.
        banner = Banner(
            text: "Nuclear needs the helper/installer task before it can run safely.",
            tone: .error
        )
    }

    func installHelper() async {
        guard !busy.contains("helper") else { return }
        busy.insert("helper")
        defer { busy.remove("helper") }
        banner = Banner(
            text: "The installer is not wired yet — this build cannot change the privileged helper.",
            tone: .error
        )
    }

    // MARK: - Return value helpers

    var isPro: Bool { config.isPro }
    var sessionActive: Bool { sessionSnapshot.isActive }
    var helperHealthy: Bool { helperError == nil && helperSleepDisabled != nil }

    var statusTitle: String {
        switch sessionSnapshot.kind {
        case .idle: return "Sleep normal"
        case .forever: return "Awake forever"
        case .timed: return "Awake \(Format.clock(sessionSnapshot.remaining))"
        }
    }

    var statusSubtitle: String {
        switch sessionSnapshot.kind {
        case .idle: return "Lid close sleeps normally"
        case .forever: return "Sleep is disabled until you restore it"
        case .timed: return "Sleep returns when the timer ends"
        }
    }

    var batteryWarning: String? {
        guard sessionActive, let power = powerSnapshot, !power.onAC else { return nil }
        let percent = power.percent
        if let percent, percent <= 2 {
            return "Critical battery (\(percent)%) — sleep will auto-restore to protect your data."
        }
        if let percent, percent <= 20 {
            return "On battery (\(percent)%) — plug in the charger. Lid-closed runs drain fast and may sleep anyway."
        }
        if let percent {
            return "On battery (\(percent)%) — plug in for reliable lid-closed operation."
        }
        return "On battery — plug in for reliable lid-closed operation."
    }
}
