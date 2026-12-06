import AppKit
import Combine
import MCACore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let state = AppState()
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var dashboard: NSWindow?
    private var cancellables: Set<AnyCancellable> = []
    private var saveWorkItem: DispatchWorkItem?
    private var zoomMonitor: Any?
    private var terminating = false
    private var controlServer: AppControlServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A normal app: Dock icon, menu bar, and a window on launch. The
        // status item remains as a shortcut, but it is no longer the only
        // way in.
        NSApp.setActivationPolicy(.regular)
        state.openDashboardAction = { [weak self] in
            self?.popover?.performClose(nil)
            self?.showDashboard()
        }
        state.start()
        // First launch of a fresh install gets Setup. A smoke run or a dev
        // config directory can opt out; an upgraded config decodes as
        // completed and never sees this sheet.
        if ProcessInfo.processInfo.environment["MCA_SMOKE_DASHBOARD"] == nil,
           ProcessInfo.processInfo.environment["MCA_SKIP_SETUP"] == nil {
            state.setupVisible = !state.config.setupCompleted
        }
        startControlServer()
        installStatusItem()
        installZoomShortcut()
        observeSession()
        // Headless helper installation, used by the release verification so
        // the tested HelperInstaller path runs unchanged. Not a user feature.
        if ProcessInfo.processInfo.environment["MCA_INSTALL_HELPER"] != nil {
            Task { [weak self] in
                guard let self else { return }
                let ok = await self.state.installHelper()
                FileHandle.standardError.write(
                    Data("[MCA] helper install \(ok ? "ok" : "failed")\n".utf8)
                )
                exit(ok ? 0 : 1)
            }
        }
        if ProcessInfo.processInfo.environment["MCA_SMOKE_DASHBOARD"] != nil {
            presentDashboard(activate: false, forcedSize: NSSize(width: 640, height: 600))
        } else if ProcessInfo.processInfo.environment["MCA_INSTALL_HELPER"] == nil {
            presentDashboard(activate: true, forcedSize: nil)
        }
    }

    /// The MCP server is a separate process; it reaches the app through this
    /// same-user Unix socket. The app remains the owner of every state change.
    private func startControlServer() {
        let api = AppControlAPI(state: state)
        let path = AppConfig.defaultStoreURL()
            .deletingLastPathComponent()
            .appendingPathComponent("control.sock", isDirectory: false)
        let server = AppControlServer(path: path) { data in
            await api.handle(data)
        }
        controlServer = server
        server.start()
    }

    /// Clicking the Dock icon brings the dashboard back, the way a normal
    /// app behaves after its window has been closed.
    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        presentDashboard(activate: true, forcedSize: nil)
        return true
    }

    /// Activating the app is also the user asking to see current state. Do
    /// not wait for the 3 s health poll or 10 s memory poll to catch up.
    func applicationDidBecomeActive(_ notification: Notification) {
        // Activating the app (Dock, Cmd-Tab, menu bar) is a request to see it.
        // A minimised dashboard has no visible window, so bring it back
        // instead of leaving the user with an app that appears not to open.
        if let dashboard, dashboard.isMiniaturized {
            dashboard.deminiaturize(nil)
        }
        Task { [weak self] in
            guard let self else { return }
            await self.state.refreshHelper()
            await self.state.refreshPower()
            await self.state.refreshVisibleTab()
        }
    }

    // MARK: - Status item

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(
                systemSymbolName: "moon.zzz.fill",
                accessibilityDescription: "MacClosedAwake"
            )
            button.image?.isTemplate = true
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "MacClosedAwake — Lid closed. Still awake."
        }
        statusItem = item
        updateStatusItem()
    }

    private func observeSession() {
        state.$sessionSnapshot
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
            .store(in: &cancellables)
        state.$config
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItem()
                self?.applyPin()
            }
            .store(in: &cancellables)
        state.$frozenNames
            .receive(on: RunLoop.main)
            .sink { [weak self] names in
                self?.updateDockBadge(names)
                self?.updateStatusItem()
            }
            .store(in: &cancellables)
    }

    /// A frozen app cannot answer its own Dock icon, so the recovery entry
    /// points live on our Dock icon: a count badge here and a right-click menu
    /// listing every frozen app.
    private func updateDockBadge(_ names: [String]) {
        NSApp.dockTile.badgeLabel = names.isEmpty ? nil : "\(names.count)"
        NSApp.dockTile.display()
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let names = state.frozenNames
        guard !names.isEmpty else { return nil }

        let menu = NSMenu()
        let header = NSMenuItem(title: "Frozen apps", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for name in names {
            let item = NSMenuItem(
                title: "Unfreeze \(name)",
                action: #selector(unfreezeFromDock(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = name
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let all = NSMenuItem(
            title: "Unfreeze All",
            action: #selector(unfreezeAllFromDock),
            keyEquivalent: ""
        )
        all.target = self
        menu.addItem(all)
        return menu
    }

    @objc private func unfreezeFromDock(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        Task { [weak self] in await self?.state.thaw(name: name) }
    }

    @objc private func unfreezeAllFromDock() {
        Task { [weak self] in await self?.state.thawAll() }
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let snapshot = state.sessionSnapshot
        let symbol = snapshot.isActive ? "moon.zzz.fill" : "moon.fill"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "MacClosedAwake")
        button.image?.isTemplate = true
        switch snapshot.kind {
        case .idle:
            button.title = ""
        case .forever:
            button.title = " ∞"
        case .timed:
            button.title = " " + Format.clock(snapshot.remaining)
        }
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let frozen = state.frozenNames.isEmpty
            ? ""
            : " · \(state.frozenNames.count) frozen (right-click the Dock icon)"
        statusItem?.button?.toolTip = "MacClosedAwake — \(state.statusTitle)\(frozen)"
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else {
            togglePopover()
        }
    }

    // MARK: - Popover

    private func togglePopover() {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        let popover = self.popover ?? makePopover()
        self.popover = popover
        guard let button = statusItem?.button else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func makePopover() -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        let hosting = NSHostingController(
            rootView: PopoverView().environmentObject(state)
        )
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        let fitting = hosting.view.fittingSize
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 800
        let height = min(max(fitting.height, 320), screenHeight - 80)
        popover.contentSize = NSSize(width: 340, height: height)
        return popover
    }

    // MARK: - Right-click menu

    private func showMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()

        let status = NSMenuItem(title: state.statusTitle, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        // A frozen app cannot answer its own Dock icon. The menu-bar menu is a
        // second recovery path beside the Dock menu and the Workload row.
        let frozenNames = state.frozenNames
        if !frozenNames.isEmpty {
            let frozen = NSMenu()
            for name in frozenNames {
                let item = NSMenuItem(
                    title: "Unfreeze \(name)",
                    action: #selector(unfreezeFromDock(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = name
                frozen.addItem(item)
            }
            frozen.addItem(.separator())
            let all = NSMenuItem(
                title: "Unfreeze All",
                action: #selector(unfreezeAllFromDock),
                keyEquivalent: ""
            )
            all.target = self
            frozen.addItem(all)
            let parent = NSMenuItem(
                title: "Frozen apps (\(frozenNames.count))",
                action: nil,
                keyEquivalent: ""
            )
            parent.submenu = frozen
            menu.addItem(parent)
            menu.addItem(.separator())
        }

        let presets = NSMenu()
        for (label, seconds) in [("30 minutes", 1800), ("1 hour", 3600), ("2 hours", 7200), ("4 hours", 14_400)] {
            let item = NSMenuItem(title: label, action: #selector(startPreset(_:)), keyEquivalent: "")
            item.target = self
            item.tag = seconds
            presets.addItem(item)
        }
        let presetItem = NSMenuItem(title: "Timer", action: nil, keyEquivalent: "")
        presetItem.submenu = presets
        menu.addItem(presetItem)

        let forever = NSMenuItem(title: "Forever", action: #selector(startForever), keyEquivalent: "")
        forever.target = self
        menu.addItem(forever)

        let restore = NSMenuItem(title: "Restore Sleep", action: #selector(restoreSleep), keyEquivalent: "")
        restore.target = self
        restore.isEnabled = state.sessionActive
        menu.addItem(restore)

        let display = NSMenuItem(
            title: "Keep Display Awake",
            action: #selector(toggleDisplay),
            keyEquivalent: ""
        )
        display.target = self
        display.state = state.config.keepDisplayAwake ? .on : .off
        menu.addItem(display)

        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open Dashboard…", action: #selector(showDashboard), keyEquivalent: "")
        open.target = self
        menu.addItem(open)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit MacClosedAwake", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func startPreset(_ sender: NSMenuItem) {
        Task { await state.startTimed(sender.tag) }
    }

    @objc private func startForever() {
        Task { await state.startForever() }
    }

    @objc private func restoreSleep() {
        Task { await state.stopSession() }
    }

    @objc private func toggleDisplay() {
        state.setKeepDisplayAwake(!state.config.keepDisplayAwake)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Dashboard zoom

    /// Ctrl + − / Ctrl + = resize the dashboard in ten-percent steps. The
    /// window is resizable by dragging its edge already; this adds the
    /// keyboard path people expect from zoomable apps.
    private func installZoomShortcut() {
        zoomMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  let window = self.dashboard,
                  window.isVisible,
                  window.isKeyWindow else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard let command = DashboardZoom.command(
                keyCode: event.keyCode,
                control: flags.contains(.control),
                option: flags.contains(.option)
            ) else { return event }
            switch command {
            case .shrink:
                self.zoomDashboard(by: DashboardZoom.out)
            case .grow:
                self.zoomDashboard(by: DashboardZoom.in)
            }
            return nil
        }
    }

    private func zoomDashboard(by factor: Double) {
        guard let window = dashboard else { return }
        let visible = window.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let current = window.contentRect(forFrameRect: window.frame).size
        let screenContent = window.contentRect(
            forFrameRect: NSRect(origin: .zero, size: visible.size)
        ).size
        let minimum = ViewportSize(
            width: Double(window.contentMinSize.width),
            height: Double(window.contentMinSize.height)
        )
        let maximum = ViewportSize(
            width: max(minimum.width, Double(screenContent.width) - 40),
            height: max(minimum.height, Double(screenContent.height) - 40)
        )
        let target = DashboardZoom.scaled(
            ViewportSize(width: Double(current.width), height: Double(current.height)),
            by: factor,
            minimum: minimum,
            maximum: maximum
        )
        let oldFrame = window.frame
        let center = NSPoint(x: oldFrame.midX, y: oldFrame.midY)
        window.setContentSize(NSSize(width: target.width, height: target.height))

        var frame = window.frame
        frame.origin = NSPoint(
            x: center.x - frame.width / 2,
            y: center.y - frame.height / 2
        )
        frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.origin.y, visible.minY), visible.maxY - frame.height)
        window.setFrame(frame, display: true)
    }

    // MARK: - Dashboard

    @objc private func showDashboard() {
        presentDashboard(activate: true, forcedSize: nil)
    }

    private func presentDashboard(activate: Bool, forcedSize: NSSize?) {
        if let dashboard {
            applySavedFrame(to: dashboard)
            if let forcedSize {
                dashboard.setContentSize(forcedSize)
            }
            applyPin()
            reveal(dashboard, activate: activate)
            return
        }

        let hosting = NSHostingController(
            rootView: DashboardView().environmentObject(state)
        )
        // Without this, NSHostingController publishes the content's intrinsic
        // size as preferredContentSize and AppKit resizes the window to it —
        // the Core tab's long list once produced an 855×3015 pt window.
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.title = "MacClosedAwake"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        // Content size, not frame size: the 640×600 contract is about the
        // SwiftUI content area, and a frame-based minimum silently subtracts
        // the titlebar from it.
        window.contentMinSize = NSSize(width: 640, height: 600)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(Theme.background)
        window.delegate = self
        window.center()
        if !applySavedFrame(to: window) {
            // NSWindow(contentViewController:) takes its initial size from the
            // hosting view's fitting size, and SwiftUI reports a 1×32 sliver
            // here until it has been laid out. A fresh install has no saved
            // frame, so open at the documented content minimum.
            window.setContentSize(window.contentMinSize)
        }
        if let forcedSize {
            window.setContentSize(forcedSize)
        }
        dashboard = window
        applyPin()
        reveal(window, activate: activate)
    }

    /// The Timer page's pin keeps the dashboard above other windows. It is a
    /// window level, not a new window: the timer stays where the user put it.
    private func applyPin() {
        guard let dashboard else { return }
        if state.config.pinWindow {
            dashboard.level = .floating
            dashboard.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            dashboard.hidesOnDeactivate = false
        } else {
            dashboard.level = .normal
            dashboard.collectionBehavior = []
        }
    }

    private func reveal(_ window: NSWindow, activate: Bool) {
        // Reopening a minimised dashboard must actually bring it back; a
        // key-and-order-front on a minimised window does not, and the panel
        // would keep sampling for a window nobody can see.
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        state.setDashboardVisible(true)
        if activate {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            window.orderFront(nil)
        }
    }

    /// Returns true when a saved frame was usable, false when the caller must
    /// choose a default size.
    @discardableResult
    private func applySavedFrame(to window: NSWindow) -> Bool {
        guard state.config.restoreWindow, let bounds = state.config.windowBounds else { return false }
        let frame = NSRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height)
        let content = window.contentRect(forFrameRect: frame)
        guard content.width >= window.contentMinSize.width,
              content.height >= window.contentMinSize.height else { return false }
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(frame) })
        else { return false }
        var clamped = frame
        let visible = screen.visibleFrame
        clamped.size.width = min(clamped.width, visible.width)
        clamped.size.height = min(clamped.height, visible.height)
        clamped.origin.x = min(max(clamped.origin.x, visible.minX), visible.maxX - clamped.width)
        clamped.origin.y = min(max(clamped.origin.y, visible.minY), visible.maxY - clamped.height)
        window.setFrame(clamped, display: false)
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === dashboard else { return }
        state.setDashboardVisible(false)
        scheduleSaveFrame()
    }

    func windowDidMove(_ notification: Notification) {
        scheduleSaveFrame()
    }

    /// A minimised dashboard cannot be looked at, so stop the 10 s sampler
    /// rather than spending CPU on numbers nobody can see.
    func windowDidMiniaturize(_ notification: Notification) {
        guard notification.object as? NSWindow === dashboard else { return }
        state.setDashboardVisible(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard notification.object as? NSWindow === dashboard else { return }
        state.setDashboardVisible(true)
    }

    /// A dashboard covered by other windows, or parked on another Space, is
    /// not being looked at. Pause the panel work instead of sampling for an
    /// invisible view.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard notification.object as? NSWindow === dashboard else { return }
        state.setDashboardOccluded(!(dashboard?.occlusionState.contains(.visible) ?? false))
    }

    func windowDidResize(_ notification: Notification) {
        scheduleSaveFrame()
    }

    private func scheduleSaveFrame() {
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveFrame() }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func saveFrame() {
        guard let window = dashboard, window.isVisible else { return }
        guard state.config.restoreWindow else { return }
        let frame = window.frame
        state.saveWindowBounds(
            WindowBounds(
                x: frame.origin.x,
                y: frame.origin.y,
                width: frame.size.width,
                height: frame.size.height
            )
        )
    }

    // MARK: - Quit

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateNow }
        terminating = true
        controlServer?.stop()
        saveFrame()
        Task {
            // Quitting ends a focus session; persist the stopped state before
            // the process goes away so the next launch cannot resume it.
            state.focus.shutdown()
            state.frost.shutdown()
            await state.session.shutdown()
            _ = await state.sampler.thawAll()
            await state.rules.restoreAll()
            await state.agentRules.restoreAll()
            await MainActor.run {
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}
