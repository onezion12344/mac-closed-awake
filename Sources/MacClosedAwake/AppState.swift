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
    let agentRules: AgentRulesStore
    let sampler: Sampler
    let helper: HelperClient
    let installer: HelperInstaller
    let power: PowerReading
    let assertionReader: SleepAssertionReading
    let focus: FocusController
    private(set) var thermal: ThermalGuard!

    // Published snapshots — views never read mutable core state directly.
    @Published private(set) var sessionSnapshot: SessionSnapshot
    @Published private(set) var config: AppConfig
    @Published private(set) var memory: SampleSnapshot?
    @Published private(set) var rulesState: RulesState
    @Published private(set) var agentRulesState: AgentRulesState
    @Published private(set) var runningApps: [RunningApp] = []
    @Published private(set) var assertions: [SleepAssertion] = []
    @Published private(set) var assertionsUpdated: Date?
    @Published private(set) var helperSleepDisabled: Bool?
    @Published private(set) var lowPowerMode: Bool?
    /// True when macOS Low Power Mode is on and the app's low-motion
    /// preference is enabled. The helper is authoritative; if it cannot
    /// answer, ProcessInfo still reports the system state.
    var lowMotionActive: Bool {
        // QA hook, matching MCA_SMOKE_TAB: lets a screenshot run exercise the
        // low-motion surface without changing the Mac's power settings.
        if ProcessInfo.processInfo.environment["MCA_LOW_MOTION"] == "1" { return true }
        guard config.lowMotionInLowPower else { return false }
        return lowPowerMode ?? ProcessInfo.processInfo.isLowPowerModeEnabled
    }
    @Published private(set) var helperError: String?
    @Published private(set) var thermalLevel: ThermalLevel
    /// Backpack Mode is a closed-lid thermal guard. Its status is published so
    /// the Timer card can show the live trigger and what it paused.
    @Published private(set) var backpackStatus = BackpackStatus()
    @Published var setupVisible = false
    @Published private(set) var powerSnapshot: PowerSnapshot?
    @Published private(set) var diskItems: [CleanupItem] = []
    @Published private(set) var scanningDisk = false
    @Published private(set) var frozenNames: [String] = []
    @Published private(set) var nuclearReady = false
    @Published private(set) var focusState: FocusSnapshot
    @Published private(set) var installedFocusApps: [InstalledApp] = []
    @Published private(set) var focusVaultEligibility: [String: VaultEligibility] = [:]
    @Published private(set) var dashboardVisible = false
    /// Set by MCP `ui.open`; DashboardView consumes it and clears it. The
    /// nonce makes a repeated request for the same tab fire even when the
    /// window is already open on another tab.
    @Published private(set) var requestedTab: DashboardTab?
    @Published private(set) var tabRequestNonce = 0
    /// The tab currently on screen; heavy panel data is loaded only for it.
    private(set) var visibleTab: DashboardTab?
    private var dashboardOccluded = false
    @Published var busy: Set<String> = []
    @Published var banner: Banner?

    /// Wired by AppDelegate; the popover is not the dashboard window's owner.
    var openDashboardAction: (() -> Void)?
    var openSettingsAction: (() -> Void)?

    private let notifier: SystemNotifier
    private let workspaceListing = WorkspaceAppListing()
    private let installedApps = InstalledAppsStore()
    private var focusCancellables: Set<AnyCancellable> = []
    private var focusWatcher: FocusWatcher?
    private var uiTimer: Timer?
    private var rulesTimer: Timer?
    private var healthTimer: Timer?
    private var memoryTimer: Timer?
    private var backpackTimer: Timer?
    private var refreshingHelper = false
    private var tabActivityGeneration = 0
    /// Backpack Mode keeps its own bookkeeping so it only thaws what it froze
    /// and only promotes what it demoted. A human freeze is never touched.
    private let temperatureSensor: TemperatureReading = {
        if let smc = SMCTemperature() { return smc }
        return NoTemperatureSensor()
    }()
    private let systemLoad = MachSystemLoad()
    private let lidState: LidStateReading = IOPMLidState()
    private var backpackWasActive = false
    private var backpackFrozen: Set<String> = []
    private var backpackBiasedPids: Set<pid_t> = []
    private var backpackCooldowns: [String: Date] = [:]
    private var lastBackpackNotify: Date?

    /// The ice overlay is created on first use; it adds no observers or windows
    /// until an app is actually frozen.
    lazy var frost: FrostOverlayController = FrostOverlayController(
        effect: { [weak self] in self?.config.frostEffect ?? .frost },
        visibility: { [weak self] in self?.config.frostVisibility ?? .always },
        animation: { [weak self] in self?.config.frostAnimation ?? .melt },
        unfreeze: { [weak self] name in
            guard let self else { return }
            Task { await self.thaw(name: name) }
        }
    )

    init() {
        let notifier = SystemNotifier()
        self.notifier = notifier
        let focus = FocusController()
        self.focus = focus
        self.focusState = focus.snapshot
        let session = SessionStore(notifier: notifier)
        self.session = session
        self.rules = RulesStore()
        self.agentRules = AgentRulesStore()
        self.sampler = Sampler()
        self.helper = HelperClient()
        self.installer = HelperInstaller()
        self.power = PMSetPowerReader()
        self.assertionReader = IOKitSleepAssertionReader()
        self.sessionSnapshot = session.snapshot
        session.startTrialIfNeeded()
        let initialConfig = session.currentConfig
        self.config = initialConfig
        self.rulesState = rules.state(
            isPro: initialConfig.isPro || Trial.isActive(millis: initialConfig.trialStartedAt)
        )
        self.agentRulesState = AgentRulesState(sessions: [], rules: [], isPro: false)
        self.thermalLevel = ThermalLevel(ProcessInfo.processInfo.thermalState)
        self.thermal = ThermalGuard(
            rules: rules,
            sampler: sampler,
            notifier: notifier,
            enabled: { [weak self] in self?.config.thermalGuard ?? false },
            frontBundleId: { [weak self] in self?.frontBundleId },
            hasRule: { [weak self] bundleId in
                self?.rules.hasRule(bundleId: bundleId) ?? false
            }
        )
        session.onChange = { [weak self] snapshot in
            guard let self else { return }
            let wasActive = self.sessionSnapshot.isActive
            if snapshot != self.sessionSnapshot { self.sessionSnapshot = snapshot }
            // An expiry ends the session inside SessionStore, not through
            // stopSession(). If its final ENABLE failed, the Mac is still
            // awake and nothing else would say so.
            if wasActive, !snapshot.isActive, let error = self.session.lastError {
                self.banner = Banner(
                    text: "Sleep was not restored: \(error). Retry, or use Install / Repair.",
                    tone: .error
                )
            }
            let latest = self.session.currentConfig
            if latest != self.config { self.config = latest }
        }

        // The focus snapshot is a render-ready mirror; views never read the
        // controller's mutable state directly.
        focus.$snapshot
            .receive(on: RunLoop.main)
            .sink { [weak self] snapshot in self?.focusState = snapshot }
            .store(in: &focusCancellables)

        // A vault move or restore changes which bundles exist and which are
        // running; rescan so the rows and their markers are current.
        focus.onVaultChanged = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.refreshRunningApps()
                await self.refreshFocusApps(force: true)
            }
        }

        // Auto for an agent session follows the app that launched it. Orca
        // being frontmost means the session is on screen; Terminal likewise.
        agentRules.frontmostBundle = { [weak self] in self?.frontBundleId }
    }

    deinit {
        uiTimer?.invalidate()
        rulesTimer?.invalidate()
        healthTimer?.invalidate()
        memoryTimer?.invalidate()
        backpackTimer?.invalidate()
    }

    // MARK: - Lifecycle

    func start() {
        notifier.requestAuthorization()
        thermal.start()
        // Loads the shield and starts observing app activation. The shield
        // runs whenever a session is active, regardless of the visible tab.
        focus.start()
        // Promoting pids a crash left demoted used to run synchronously in
        // RulesStore.init, so a 77-pid file blocked the window for ~5 s. The
        // restore now runs in the background; rule application awaits it.
        rules.restoreStaleInBackground()
        startTimers()
        Task {
            await session.resumeIfNeeded()
            refreshConfig()
            await refreshHelper()
            await refreshPower()
            await refreshNuclearReady()
            refreshRunningApps()
            await rulesTick()
            if config.backpack.enabled { await runBackpackStep() }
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

        let health = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshHelper()
                await self?.refreshPower()
                // The Dock badge and menu are the recovery path for a frozen
                // app, so they must not depend on the Workload tab being open.
                await self?.refreshFrozenNames()
            }
        }
        RunLoop.main.add(health, forMode: .common)
        healthTimer = health

        // Five seconds is fast enough to catch a lid-closed heat spike and
        // slow enough that the process walk stays cheap. The timer returns
        // immediately when Backpack Mode is off.
        let backpack = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.runBackpackStep() }
        }
        RunLoop.main.add(backpack, forMode: .common)
        backpackTimer = backpack
    }

    private func tickUI() {
        let snapshot = session.snapshot
        if snapshot != sessionSnapshot { sessionSnapshot = snapshot }
    }

    func requestTab(_ tab: DashboardTab) {
        requestedTab = tab
        tabRequestNonce &+= 1
        openDashboardAction?()
    }

    func consumeRequestedTab() -> DashboardTab? {
        let tab = requestedTab
        requestedTab = nil
        return tab
    }

    func setDashboardVisible(_ visible: Bool) {
        guard dashboardVisible != visible else { return }
        dashboardVisible = visible
        if visible {
            // A closed window reports not-visible; do not let that stale flag
            // keep the selected tab from loading when it is reopened. AppKit
            // posts a fresh occlusion change if it is still covered.
            dashboardOccluded = false
            Task {
                refreshRunningApps()
                await rulesTick()
                await refreshHelper()
                await refreshPower()
            }
            applyTabActivity()
        } else {
            stopMemoryTimer()
        }
    }

    /// The dashboard refreshes only what its selected tab shows. Sampling the
    /// whole process table, reading every sleep assertion and scanning tens of
    /// gigabytes of caches at every window open made the app feel heavy for
    /// data nobody was looking at.
    func setVisibleTab(_ tab: DashboardTab) {
        guard visibleTab != tab else { return }
        visibleTab = tab
        // Let the first frame of the new tab land before starting process
        // scans, focus-app discovery or a disk sweep. The loads still run;
        // they no longer make the sidebar click feel blocked.
        let generation = (tabActivityGeneration &+ 1)
        tabActivityGeneration = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard let self,
                  self.tabActivityGeneration == generation,
                  self.visibleTab == tab
            else { return }
            self.applyTabActivity()
        }
    }

    /// A covered, minimised or other-Space window cannot be looked at, so
    /// pause the panel work rather than sampling for an invisible view.
    func setDashboardOccluded(_ occluded: Bool) {
        guard dashboardOccluded != occluded else { return }
        dashboardOccluded = occluded
        if occluded {
            stopMemoryTimer()
        } else {
            applyTabActivity()
        }
    }

    /// Activating the app is the user asking to see current numbers. Refresh
    /// only the tab they are looking at, rather than every panel at once.
    func refreshVisibleTab() async {
        guard dashboardVisible, !dashboardOccluded, let tab = visibleTab else { return }
        switch tab {
        case .workload:
            // The process table and the core-rule badges share one snapshot.
            await refreshMemory()
            refreshRunningApps()
            await rulesTick()
        case .blockers:
            await refreshAssertions()
        case .disk:
            // The usage card and hibernation warning read the memory/system
            // snapshot, so the Disk tab needs it even though the sampler's
            // 10 s loop stays bound to Workload.
            await refreshMemory()
            await refreshDiskIfNeeded()
        case .focus:
            focus.refreshSnapshot()
            refreshRunningApps()
            await refreshFocusApps()
        case .timer:
            await refreshPower()
        case .settings:
            break
        }
    }

    private func applyTabActivity() {
        guard dashboardVisible, !dashboardOccluded else {
            stopMemoryTimer()
            return
        }
        guard let tab = visibleTab else {
            stopMemoryTimer()
            return
        }
        switch tab {
        case .workload:
            // Both views in this tab consume the sampled process table:
            // the process rows and the core-assignment badges.
            startMemoryTimer()
            refreshRunningApps()
            Task {
                await refreshMemory()
                await rulesTick()
            }
        case .disk:
            stopMemoryTimer()
            Task {
                await refreshMemory()
                await refreshDiskIfNeeded()
            }
        case .blockers:
            stopMemoryTimer()
            Task { await refreshAssertions() }
        case .focus:
            stopMemoryTimer()
            focus.refreshSnapshot()
            refreshRunningApps()
            Task { await refreshFocusApps() }
        case .timer:
            stopMemoryTimer()
            Task { await refreshPower() }
        case .settings:
            stopMemoryTimer()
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

    private func stopMemoryTimer() {
        memoryTimer?.invalidate()
        memoryTimer = nil
    }

    // MARK: - Config

    func refreshConfig() {
        config = session.currentConfig
        rulesState = rules.state(isPro: isPro)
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
        // stop() records a helper failure instead of throwing; without this
        // the UI would say "restored" while the Mac stays awake.
        if let error = session.lastError {
            banner = Banner(
                text: "Sleep was not restored: \(error). Retry, or use Install / Repair.",
                tone: .error
            )
        }
    }

    func setKeepDisplayAwake(_ enabled: Bool) {
        setConfig { $0.setKeepDisplayAwake(enabled) }
    }

    /// MCP path for the low-battery warning set. The 2% critical alert is
    /// always sent and is deliberately not part of this list.
    func setBatteryWarnPercents(_ percents: [Int]) {
        let cleaned = Array(Set(percents.filter { $0 > 2 && $0 <= 100 })).sorted()
        setConfig { $0.setBatteryWarnPercents(cleaned) }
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

    func setBackpack(_ settings: BackpackSettings) {
        setConfig { $0.setBackpack(settings) }
        Task { await runBackpackStep() }
    }

    func setSetupCompleted(_ completed: Bool) {
        setConfig { $0.setSetupCompleted(completed) }
        if completed { setupVisible = false }
    }

    func setLanguage(_ language: AppLanguage) {
        setConfig { $0.setLanguage(language) }
        LanguageSupport.apply(language)
    }

    func setUIWritingStyle(_ style: UIWritingStyle) {
        setConfig { $0.setUIWritingStyle(style) }
    }

    /// One Backpack tick. The timer calls it every five seconds; the settings
    /// panel also calls it immediately after a change so the card reacts
    /// without waiting for the next tick.
    func runBackpackStep() async {
        let settings = config.backpack
        guard settings.enabled else {
            if backpackWasActive || !backpackFrozen.isEmpty || !backpackBiasedPids.isEmpty {
                await releaseBackpack()
            }
            backpackStatus = BackpackStatus(
                enabled: false,
                thermal: thermalLevel,
                lidClosed: lidState.isClosed()
            )
            return
        }

        let snapshot = await sampler.snapshot()
        // The Workload tab owns its own sampling cadence. When it is visible,
        // reuse this snapshot so the table does not lag five seconds behind
        // the backpack decision.
        if dashboardVisible, !dashboardOccluded, visibleTab == .workload {
            memory = snapshot
            frozenNames = await sampler.frozenNames()
        }

        let measured = systemLoad.busyFraction().map { $0 * 100 }
        let fallback = min(
            100,
            snapshot.apps.reduce(0) { $0 + $1.cpu }
                / Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
        )
        let workload = measured ?? fallback
        let thermostat = temperatureSensor.celsius()

        let liveFrozen = Set(snapshot.apps.filter(\.frozen).map(\.name))
        backpackFrozen.formIntersection(liveFrozen)

        // Expired cooldowns are cheap to drop, and an app the owner just
        // resumed must not be re-frozen by the next five-second tick.
        let now = Date()
        backpackCooldowns = backpackCooldowns.filter { $0.value > now }
        let cooldownNames = Set(backpackCooldowns.keys)
        let lidClosed = lidState.isClosed()

        let input = BackpackPolicy.Input(
            settings: settings,
            thermal: thermalLevel,
            temperatureC: thermostat,
            workloadPercent: workload,
            apps: snapshot.apps,
            alreadyFrozen: liveFrozen,
            appNamesWithRules: Set(rulesState.rules.map(\.name)),
            wasActive: backpackWasActive,
            lidClosed: lidClosed,
            cooldownNames: cooldownNames,
            protectedBundleIds: backpackProtectedBundleIds
        )
        let plan = BackpackPolicy.plan(input)

        var acted = false
        var frozenThisTick = 0
        var biasedThisTick = 0
        for command in plan.commands {
            switch command {
            case .lowerPriority(let ids):
                let apps = snapshot.apps.filter { ids.contains($0.id) && !$0.frozen }
                let pids = apps.flatMap(\.pids)
                guard !pids.isEmpty else { continue }
                _ = await rules.applyPids(pids, mode: .eco)
                backpackBiasedPids.formUnion(pids)
                biasedThisTick += apps.count
                acted = true
            case .freeze(let names):
                for name in names {
                    guard let app = snapshot.apps.first(where: { $0.name == name }) else {
                        continue
                    }
                    let outcome = await sampler.freeze(app)
                    if outcome.ok {
                        backpackFrozen.insert(name)
                        frozenThisTick += 1
                        acted = true
                        if config.frostOverlay { frost.show(app) }
                    }
                }
                await refreshFrozenNames()
            case .restoreSleep:
                guard sessionActive else { continue }
                await stopSession()
                acted = true
                await notifier.notify(
                    title: "🎒 Backpack Mode restored sleep",
                    body: "The Mac was critically hot while closed. Sleep is back on so it can cool safely."
                )
            }
        }

        if plan.cooling {
            await releaseBackpack()
        } else {
            backpackWasActive = plan.triggered
        }

        if plan.triggered, acted, let last = lastBackpackNotify {
            if Date().timeIntervalSince(last) >= 300 {
                lastBackpackNotify = Date()
                await notifier.notify(
                    title: "🎒 Backpack Mode active",
                    body: "\(plan.reason). Lowered priority for \(biasedThisTick) app(s)"
                        + (frozenThisTick > 0 ? " and paused \(frozenThisTick)." : ".")
                )
            }
        } else if plan.triggered, acted {
            lastBackpackNotify = Date()
            await notifier.notify(
                title: "🎒 Backpack Mode active",
                body: "\(plan.reason). Lowered priority for \(biasedThisTick) app(s)"
                    + (frozenThisTick > 0 ? " and paused \(frozenThisTick)." : ".")
            )
        }

        if plan.cooling {
            backpackStatus = BackpackStatus(
                enabled: true,
                active: false,
                reason: lidClosed == false ? "Lid open" : "Cooled down",
                thermal: thermalLevel,
                temperatureC: thermostat,
                workloadPercent: workload,
                frozenNames: [],
                lastAction: Date(),
                lidClosed: lidClosed,
                hasSample: true
            )
        } else {
            backpackStatus = BackpackStatus(
                enabled: true,
                active: plan.triggered,
                reason: plan.reason,
                thermal: thermalLevel,
                temperatureC: thermostat,
                workloadPercent: workload,
                frozenNames: backpackFrozen.sorted(),
                lastAction: acted ? Date() : nil,
                lidClosed: lidClosed,
                hasSample: true
            )
        }
    }

    /// Thaw only what this guard froze, and promote only what it demoted.
    private func releaseBackpack() async {
        for name in backpackFrozen.sorted() {
            _ = await sampler.thaw(name: name)
            if config.frostOverlay { frost.hide(name: name) }
        }
        if !backpackBiasedPids.isEmpty {
            _ = await rules.applyPids(Array(backpackBiasedPids), mode: .full)
        }
        backpackFrozen.removeAll()
        backpackBiasedPids.removeAll()
        backpackWasActive = false
        await refreshFrozenNames()
    }

    func setRestoreWindow(_ enabled: Bool) {
        setConfig { $0.setRestoreWindow(enabled) }
    }

    func setAgentNativeRules(_ enabled: Bool) {
        guard config.agentNativeRules != enabled else { return }
        setConfig { $0.setAgentNativeRules(enabled) }
        if enabled {
            Task { await rulesTick() }
        } else {
            Task {
                await agentRules.restoreAll()
                let reset = AgentRulesState(sessions: [], rules: [], isPro: isPro)
                if reset != agentRulesState { agentRulesState = reset }
            }
        }
    }

    func saveWindowBounds(_ bounds: WindowBounds?) {
        session.setWindowBounds(bounds)
        config = session.currentConfig
    }

    // MARK: - Memory / heat

    /// `force` is for the MCP control path: an agent asking for a snapshot
    /// must not be silently answered by "the Workload tab is not visible".
    /// The UI path keeps the tab/occlusion guard so a hidden window still
    /// costs no process-table walk.
    /// The frozen list is the recovery path (Dock badge, Dock menu, menu-bar
    /// menu). Refresh it on its own cadence instead of only when Workload is
    /// visible, or a frozen app can hold a name no recovery UI knows about.
    func refreshFrozenNames() async {
        let names = await sampler.frozenNames()
        if names != frozenNames { frozenNames = names }
    }

    func refreshMemory(force: Bool = false) async {
        // Workload owns the recurring sampler, but Disk renders values from
        // the same snapshot (disk usage, RAM-based hibernation warning). Allow
        // that tab to take a snapshot; the 10 s loop still runs only while
        // Workload is selected.
        let consuming = visibleTab == .workload || visibleTab == .disk
        guard force || (dashboardVisible && !dashboardOccluded && consuming) else { return }
        memory = await sampler.snapshot()
        frozenNames = await sampler.frozenNames()
        thermalLevel = thermal.level
        if config.frostOverlay {
            let stopped = Set((memory?.apps ?? []).filter { $0.frozen || $0.partial }.map(\.name))
            frost.reconcile(frozen: stopped)
        }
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
            if config.frostOverlay {
                frost.show(app)
            }
        }
        await refreshFrozenNames()
        await refreshMemory()
    }

    func thaw(name: String) async {
        guard !busy.contains("memory") else { return }
        busy.insert("memory")
        defer { busy.remove("memory") }
        // Signal SIGCONT first. Pre-walking taskpolicy over a 20-process app
        // adds seconds before the process is even resumed; the rule engine
        // can re-apply a bias on its next tick, after the app is running.
        let outcome = await sampler.thaw(name: name, liveApps: memory?.apps)
        // The record is kept when a process is still stopped on purpose: a
        // half-thawed app with no record is exactly the state that used to
        // need the Terminal session killed by hand.
        if !outcome.ok {
            banner = Banner(
                text: outcome.error ?? "Could not resume \(name) completely. Try again, or use Kill.",
                tone: .warning
            )
        } else if config.frostOverlay {
            frost.hide(name: name)
        }
        if outcome.ok {
            banner = Banner(
                text: "Resumed \(name). A large app can take a few seconds to redraw; if it stays unresponsive, use Kill.",
                tone: .info
            )
        }
        // A human unfreeze is a request to leave this app alone. Without the
        // cooldown the next Backpack tick can pause it again immediately.
        if outcome.ok, config.backpack.respectManualThaw {
            backpackCooldowns[name] = Date().addingTimeInterval(
                TimeInterval(max(0, config.backpack.manualThawCooldownSeconds))
            )
        }
        await refreshFrozenNames()
        await refreshMemory()
    }

    func thawAll() async {
        guard !busy.contains("memory") else { return }
        busy.insert("memory")
        defer { busy.remove("memory") }
        // Capture what was stopped before the thaw so the cooldown covers
        // every app a human just asked to keep running.
        let stopped = Set(frozenNames)
            .union(memory?.apps.filter { $0.frozen || $0.partial }.map(\.name) ?? [])
            .union(backpackFrozen)
        // The snapshot lets Unfreeze All reach a partial group that has no record
        // (another tool, a job-control stop, or a crash between signal and save).
        _ = await sampler.thawAll(liveApps: memory?.apps)
        if config.frostOverlay { frost.hideAll() }
        if config.backpack.respectManualThaw {
            let until = Date().addingTimeInterval(
                TimeInterval(max(0, config.backpack.manualThawCooldownSeconds))
            )
            for name in stopped { backpackCooldowns[name] = until }
        }
        await refreshFrozenNames()
        await refreshMemory()
    }

    /// A lighter Activity Monitor force quit: SIGTERM first so the app can
    /// flush and quit on its own, then SIGKILL only what survives the grace
    /// period. Frozen processes are continued first.
    func kill(_ app: SampledApp) async {
        guard !busy.contains("memory") else { return }
        busy.insert("memory")
        defer { busy.remove("memory") }
        let outcome = await sampler.kill(app)
        if outcome.ok {
            let forced = outcome.forced > 0 ? ", \(outcome.forced) force-killed" : ""
            banner = Banner(
                text: "Killed \(app.name) — \(outcome.terminated) process(es) exited\(forced).",
                tone: .info
            )
            if config.frostOverlay { frost.hide(name: app.name) }
        } else {
            banner = Banner(text: outcome.error ?? "Could not kill \(app.name).", tone: .error)
        }
        await refreshFrozenNames()
        await refreshMemory()
    }

    func setFrostOverlay(_ enabled: Bool) {
        setConfig { $0.setFrostOverlay(enabled) }
        if enabled {
            guard let memory else { return }
            for app in memory.apps where app.frozen || app.partial {
                frost.show(app)
            }
            frost.applySettings()
        } else {
            frost.removeAll(animated: false)
        }
    }

    /// The overlay style, visibility and animation are independent settings:
    /// changing one must not reset the others.
    func setBatteryNotify(_ enabled: Bool) {
        setConfig { $0.setBatteryNotify(enabled) }
    }

    func setLowMotionInLowPower(_ enabled: Bool) {
        setConfig { $0.setLowMotionInLowPower(enabled) }
    }

    func toggleBatteryWarnPercent(_ percent: Int) {
        let current = config.batteryWarnPercents
        let next = current.contains(percent)
            ? current.filter { $0 != percent }
            : current + [percent]
        setConfig { $0.setBatteryWarnPercents(next) }
    }

    func setPinned(_ pinned: Bool) {
        setConfig { $0.setPinWindow(pinned) }
    }

    func setFrostEffect(_ effect: FrostEffect) {
        setConfig { $0.setFrostEffect(effect) }
        if effect == .off {
            frost.removeAll(animated: false)
            return
        }
        if let memory {
            for app in memory.apps where app.frozen || app.partial {
                frost.show(app)
            }
        }
        frost.applySettings()
    }

    func setFrostVisibility(_ value: FrostVisibility) {
        setConfig { $0.setFrostVisibility(value) }
        frost.applySettings()
    }

    func setFrostAnimation(_ value: FrostAnimation) {
        setConfig { $0.setFrostAnimation(value) }
    }


    // MARK: - Rules

    /// Bundle identity, not the display name: the thermal guard compares this
    /// against `SampledApp.bundleId`, which resolves the same `.app` path.
    private var frontBundleId: String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    /// Auto-pause is only safe for ordinary foreground apps. Input methods,
    /// menu-bar proxies and other non-regular agents are infrastructure: a
    /// frozen IME breaks every app that uses it, and a frozen Magpie breaks
    /// every agent request.
    private var backpackProtectedBundleIds: Set<String> {
        var ids = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            guard let bundleId = app.bundleIdentifier else { continue }
            if app.activationPolicy != .regular {
                ids.insert(bundleId)
            }
        }
        for app in runningApps {
            let lower = app.bundleId.lowercased()
            if ["inputmethod", "textinput", "keyboard", "ime"].contains(where: {
                lower.contains($0)
            }) {
                ids.insert(app.bundleId)
            }
        }
        return ids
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
        // The agent section is enforced by the same 2 s watcher, so an enabled
        // toggle must keep ticking even when no bundle rule is active. A store
        // still holding pids after the toggle went off gets the restoring tick.
        if rulesState.activeCount == 0 && rules.controlled.isEmpty
            && !config.agentNativeRules && agentRules.controlled.isEmpty {
            return
        }
        await rulesTick()
    }

    func rulesTick() async {
        let front = focusWatcher?.currentBundleId
            ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        await rules.tick(frontBundleId: front, isPro: isPro)
        let next = rules.state(isPro: isPro)
        if next != rulesState { rulesState = next }
        syncFocusWatcher()
        await agentRulesTick()
    }

    /// The opt-in agent pass. Discovery walks the whole process table, so it
    /// only runs while the toggle is on; turning it off promotes everything
    /// the store was holding and clears the published rows.
    private func agentRulesTick() async {
        guard config.agentNativeRules else {
            if !agentRulesState.sessions.isEmpty || !agentRules.controlled.isEmpty {
                await agentRules.restoreAll()
                let reset = AgentRulesState(sessions: [], rules: [], isPro: isPro)
                if reset != agentRulesState { agentRulesState = reset }
            }
            return
        }
        await agentRules.tick(isPro: isPro)
        let next = agentRules.state(isPro: isPro)
        if next != agentRulesState { agentRulesState = next }
    }

    @discardableResult
    func setRule(bundleId: String, name: String, mode: RuleMode, pids: [pid_t]? = nil) async -> RuleChangeResult {
        guard !busy.contains("rules") else { return .invalid }
        busy.insert("rules")
        defer { busy.remove("rules") }
        let result = await rules.set(
            bundleId: bundleId,
            name: name,
            mode: mode,
            isPro: isPro,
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
        await refreshMemory()
        return result
    }

    @discardableResult
    func removeRule(bundleId: String, pids: [pid_t]? = nil) async -> Bool {
        guard !busy.contains("rules") else { return false }
        busy.insert("rules")
        defer { busy.remove("rules") }
        let removed = await rules.remove(bundleId: bundleId, pids: pids)
        if !removed {
            banner = Banner(text: "Could not remove that rule.", tone: .error)
        }
        refreshConfig()
        await rulesTick()
        await refreshMemory()
        return removed
    }

    // MARK: - Agent-native rules

    @discardableResult
    func setAgentRule(target: AgentRuleTarget, mode: RuleMode) async -> RuleChangeResult {
        guard !busy.contains("agentRules") else { return .invalid }
        busy.insert("agentRules")
        defer { busy.remove("agentRules") }
        let result = await agentRules.set(target: target, mode: mode, isPro: isPro)
        switch result {
        case .ok:
            banner = nil
        case .pro:
            banner = Banner(
                text: "Agent-native rules are a Pro feature. Free keeps manual Eco and Full for apps only.",
                tone: .warning
            )
        case .limit(let limit):
            banner = Banner(
                text: "Free is limited to \(limit) active rules. Set another rule to Full or unlock Pro.",
                tone: .warning
            )
        case .invalid:
            banner = Banner(
                text: agentRules.lastError ?? "Could not save that agent rule.",
                tone: .error
            )
        }
        let next = agentRules.state(isPro: isPro)
        if next != agentRulesState { agentRulesState = next }
        return result
    }

    @discardableResult
    func clearAgentRule(target: AgentRuleTarget) async -> Bool {
        guard !busy.contains("agentRules") else { return false }
        busy.insert("agentRules")
        defer { busy.remove("agentRules") }
        let removed = await agentRules.remove(target: target, isPro: isPro)
        if !removed {
            banner = Banner(
                text: agentRules.lastError ?? "Could not remove that agent rule.",
                tone: .error
            )
        }
        let next = agentRules.state(isPro: isPro)
        if next != agentRulesState { agentRulesState = next }
        return removed
    }

    // MARK: - Focus

    /// The installed-app scan is tab-gated: it runs the first time Focus is
    /// selected and is cached on the main actor afterwards. The shield itself
    /// is not tab-gated — it observes activation while a session is active.
    func refreshFocusApps(force: Bool = false) async {
        if !force, !installedFocusApps.isEmpty { return }
        let apps = force
            ? await installedApps.reload()
            : await installedApps.loadIfNeeded()
        installedFocusApps = apps
        // Eligibility is a file-system check; compute it once per scan rather
        // than inside every row render.
        focusVaultEligibility = Dictionary(
            apps.map { app in
                (app.bundleId, focus.eligibility(bundleId: app.bundleId, path: app.path))
            },
            uniquingKeysWith: { _, last in last }
        )
    }

    func focusCanVault(bundleId: String, path: String) -> Bool {
        guard !path.isEmpty else { return false }
        if let known = focusVaultEligibility[bundleId] { return known == .eligible }
        return focus.eligibility(bundleId: bundleId, path: path) == .eligible
    }

    func startFocusSession(minutes: Int?) {
        focus.startSession(minutes: minutes)
    }

    func stopFocusSession() {
        focus.stopSession()
    }

    func setFocusChallenge(_ challenge: FocusChallenge) {
        focus.setChallenge(challenge)
    }

    func setFocusGraceMinutes(_ minutes: Int) {
        focus.setGraceMinutes(minutes)
    }

    func setFocusMode(
        _ mode: FocusAppMode,
        bundleId: String,
        name: String,
        path: String
    ) {
        Task { await focus.setMode(bundleId: bundleId, name: name, path: path, mode: mode) }
    }

    /// Awaitable variant for the MCP control path. The UI can fire and forget;
    /// an agent needs to know the vault move or block has landed before it
    /// reports success.
    func setFocusModeNow(
        _ mode: FocusAppMode,
        bundleId: String,
        name: String,
        path: String
    ) async {
        await focus.setMode(bundleId: bundleId, name: name, path: path, mode: mode)
    }

    func restoreVaultedApp(bundleId: String) {
        focus.beginRestore(bundleId: bundleId)
    }

    func clearFocusError() {
        focus.clearError()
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

    /// Identity is the executable path, not the process name: `pmset` prints
    /// a display name, and a recycled pid would receive the signal otherwise.
    /// Stop is offered only for caffeinate; Quit only for a regular app.
    func action(for assertion: SleepAssertion) -> BlockerAction {
        guard let path = executablePath(of: assertion.pid) else { return .system }
        if path == "/usr/bin/caffeinate" { return .stop }
        if Self.systemBlockerNames.contains(assertion.name) { return .system }
        if path.hasPrefix("/System/") || path.hasPrefix("/usr/") || path.hasPrefix("/sbin/") {
            return .system
        }
        guard let app = NSRunningApplication(processIdentifier: assertion.pid),
              app.activationPolicy == .regular
        else { return .system }
        return .quit
    }

    func stopBlocker(_ assertion: SleepAssertion) async {
        // The list can be up to 15 s old. Re-read it and require that this pid
        // still holds the same assertion before touching it.
        await refreshAssertions()
        guard let live = assertions.first(where: {
            $0.pid == assertion.pid && $0.kind == assertion.kind
        }) else {
            banner = Banner(text: "That blocker is gone already.", tone: .info)
            return
        }
        switch action(for: live) {
        case .stop:
            // Qualified: this type now has its own kill(_:) action.
            _ = Darwin.kill(live.pid, SIGTERM)
        case .quit:
            NSRunningApplication(processIdentifier: live.pid)?.terminate()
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
        // The usage card is built from the memory/system snapshot; a rescan
        // is also the moment its free-space number should catch up.
        await refreshMemory()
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
        await refreshMemory()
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
        // The 3 s health timer must not stack slow socket calls. Two status
        // queries can take up to 4 s each; overlapping polls would leave a
        // queue of clients waiting on the same stalled power daemon.
        guard !refreshingHelper else { return }
        refreshingHelper = true
        defer { refreshingHelper = false }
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
            ?? "2.2.0"
    }

    // MARK: - Nuclear

    /// Probes the live sudo grant rather than trusting the persisted flag: the
    /// user can revoke a sudoers file between launches, and then the first
    /// press would fail after everything had already been quit.
    func refreshNuclearReady() async {
        let installer = self.installer
        let available = await Task.detached(priority: .utility) {
            installer.passwordlessShutdownAvailable()
        }.value
        nuclearReady = available
        if config.nuclearSudoInstalled != available {
            session.setNuclearSudoInstalled(available)
            refreshConfig()
        }
    }

    func runNuclear(_ mode: NuclearMode) async {
        guard !busy.contains("nuclear") else { return }
        busy.insert("nuclear")
        defer { busy.remove("nuclear") }

        if !nuclearReady {
            let installer = self.installer
            let user = NSUserName()
            let outcome = await Task.detached(priority: .userInitiated) {
                installer.installShutdownRule(user: user)
            }.value
            guard outcome.ok else {
                banner = Banner(text: outcome.message, tone: .error)
                return
            }
            await refreshNuclearReady()
        }

        banner = Banner(
            text: "Restoring sleep, unfreezing apps, and quitting everything…",
            tone: .info
        )
        _ = await sampler.thawAll()
        frost.removeAll(animated: false)
        await rules.restoreAll()
        await agentRules.restoreAll()
        await session.stop(reason: "nuclear")

        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != getpid()
        }
        for app in apps { app.terminate() }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if apps.allSatisfy({ $0.isTerminated }) { break }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        for app in apps where !app.isTerminated { app.forceTerminate() }
        try? await Task.sleep(nanoseconds: 500_000_000)

        let installer = self.installer
        let restart = mode == .restart
        let result = await Task.detached(priority: .userInitiated) {
            installer.shutdown(restart)
        }.value
        if !result.ok {
            // Reaching this line means the Mac is still running, so it is safe
            // to say why instead of quitting the UI as if power-off had begun.
            banner = Banner(
                text: "Shutdown command failed: \(result.output)",
                tone: .error
            )
        }
    }

    @discardableResult
    func installHelper() async -> Bool {
        let log: @Sendable (String) -> Void = { text in
            FileHandle.standardError.write(Data("[MCA] helper install: \(text)\n".utf8))
        }
        guard !busy.contains("helper") else {
            log("already running")
            return false
        }
        busy.insert("helper")
        defer { busy.remove("helper") }

        guard let source = helperSourceURL() else {
            banner = Banner(
                text: "This build has no mca-helper binary. Run scripts/build-app.sh, or point MCA_HELPER_SOURCE at one.",
                tone: .error
            )
            log("no helper binary in the bundle")
            return false
        }

        let installer = self.installer
        let user = NSUserName()
        let outcome = await Task.detached(priority: .userInitiated) { () -> HelperInstallOutcome in
            let files = installer.installFiles(source: source)
            log("files ok=\(files.ok) \(files.message)")
            guard files.ok else { return files }
            let rules = installer.installPrivilegedRules(user: user)
            log("rules ok=\(rules.ok) \(rules.message)")
            guard rules.ok else { return rules }
            let activated = installer.activate()
            log("activate ok=\(activated.ok) \(activated.message)")
            return activated
        }.value

        guard outcome.ok else {
            banner = Banner(text: outcome.message, tone: .error)
            return false
        }

        // The shared socket alone is not proof: v2 answers there too. v3's pid
        // file naming this binary's path is what makes the answer v3's.
        var reachable = false
        for _ in 0..<10 {
            let serving = await Task.detached(priority: .userInitiated) {
                installer.v3Serving()
            }.value
            if serving {
                reachable = true
                break
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        guard reachable else {
            let restored = await Task.detached(priority: .userInitiated) {
                installer.restorePrevious()
            }.value
            banner = Banner(
                text: "Helper v3 did not answer. \(restored.message)",
                tone: .error
            )
            log("v3Serving failed; \(restored.message)")
            return false
        }

        // v3 owns the socket. Persistently disable v2/v1 so a reboot cannot
        // start them again and race for it. Plists stay for manual rollback.
        await Task.detached(priority: .utility) {
            installer.retireLegacyHelpers()
        }.value

        session.setHelperInstalled(true)
        await refreshHelper()
        await refreshNuclearReady()
        banner = Banner(
            text: "Helper v3 installed and answering. Sleep control is ready.",
            tone: .info
        )
        log("ok")
        return true
    }

    /// In an assembled .app the helper sits beside the main binary; while
    /// running straight out of `.build/debug` it is a sibling. The environment
    /// override exists for packaging tests that run neither layout.
    private func helperSourceURL() -> URL? {
        if let override = ProcessInfo.processInfo.environment["MCA_HELPER_SOURCE"],
           !override.isEmpty,
           FileManager.default.isExecutableFile(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/mca-helper"),
            Bundle.main.bundleURL.appendingPathComponent("mca-helper"),
        ]
        return candidates.first {
            FileManager.default.isExecutableFile(atPath: $0.path)
        }
    }

    // MARK: - Return value helpers

    var isPro: Bool { config.isPro || isTrialActive }

    var isTrialActive: Bool {
        !config.isPro && Trial.isActive(millis: config.trialStartedAt)
    }

    var trialDaysRemaining: Int {
        isTrialActive ? Trial.daysRemaining(millis: config.trialStartedAt) : 0
    }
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
            if !config.batteryProtect {
                return "Critical battery (\(percent)%) — automatic sleep protection is off. Plug in now."
            }
            if config.forceSleep {
                if config.sleepGrace {
                    return "Critical battery (\(percent)%) — 60 seconds to plug in before the Mac sleeps."
                }
                return "Critical battery (\(percent)%) — the Mac will sleep to protect your data."
            }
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
