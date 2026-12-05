import AppKit
import CoreGraphics
import MCACore
import QuartzCore

/// Draws a static ice layer over the windows of a frozen app.
///
/// This is our own borderless window, not an injected view: no Accessibility
/// or Screen Recording permission is involved. The frozen app is SIGSTOPped,
/// so its window bounds cannot change; the layer is built once and then idle.
/// There is no blur, no timer and no polling. The ice is clipped to the part
/// of the app that is actually visible, so it also works while the app is in
/// the background (it never frosts the app in front), and a screen-saver-level
/// window lets it follow the app into full-screen. The only animations are the
/// short crystallise when the ice first appears and the one-shot melt when the
/// user unfreezes.
@MainActor
final class FrostOverlayController {
    private final class Group {
        let name: String
        let targets: [FrostTargetWindow]
        let ice: [FrostWindow]
        let pill: FrostPillPanel?
        var closed = false

        init(
            name: String,
            targets: [FrostTargetWindow],
            ice: [FrostWindow],
            pill: FrostPillPanel?
        ) {
            self.name = name
            self.targets = targets
            self.ice = ice
            self.pill = pill
        }
    }

    private var groups: [String: Group] = [:]
    private var observers: [NSObjectProtocol] = []
    private let unfreeze: @MainActor (String) -> Void
    private let windowLister: ([Int32]) -> [FrostTargetWindow]
    private let effectProvider: () -> FrostEffect
    private let visibilityProvider: () -> FrostVisibility
    private let animationProvider: () -> FrostAnimation
    /// The last app the user was in before opening our panel. A split terminal
    /// such as Orca runs sessions in a helper app that owns no window, so this
    /// is the fallback surface for a frozen claude.exe row.
    private var lastExternalFront: (pid: pid_t, name: String)?

    private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    init(
        effect: @escaping () -> FrostEffect = { .frost },
        visibility: @escaping () -> FrostVisibility = { .always },
        animation: @escaping () -> FrostAnimation = { .melt },
        unfreeze: @escaping @MainActor (String) -> Void,
        windowLister: @escaping ([Int32]) -> [FrostTargetWindow] = FrostOverlayController.systemWindows
    ) {
        self.effectProvider = effect
        self.visibilityProvider = visibility
        self.animationProvider = animation
        self.unfreeze = unfreeze
        self.windowLister = windowLister
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != getpid() {
            lastExternalFront = (front.processIdentifier, front.localizedName ?? "")
        }

        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication,
                   app.processIdentifier != getpid() {
                    self?.lastExternalFront = (app.processIdentifier, app.localizedName ?? "")
                }
                self?.updateVisibility()
            }
        })

        // A full-screen app lives in its own Space. Activation may not fire for
        // a stopped app, so the ice also follows Space changes. This is the
        // event that makes the overlay appear when the user returns to the
        // app's full-screen Space.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateVisibility() }
        })

        // Closing the app that was covering a frozen window can reveal it
        // without activating the frozen app (it is stopped).
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateVisibility() }
        })
    }

    /// Permission-free: `CGWindowListCopyWindowInfo` returns owner pid, layer,
    /// alpha and bounds without Screen Recording or Accessibility. `optionAll`
    /// rather than `optionOnScreenOnly` so a full-screen app on another Space
    /// is still found when the freeze is started from the dashboard.
    nonisolated static func systemWindows(for pids: [Int32]) -> [FrostTargetWindow] {
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo(
                  [.optionAll, .excludeDesktopElements],
                  kCGNullWindowID
              ) as? [[String: Any]]
        else { return [] }
        return FrostGeometry.targets(from: list, pids: Set(pids))
    }

    func show(_ app: SampledApp) {
        guard effectProvider() != .off else { return }
        guard groups[app.name] == nil else { return }
        let height = primaryHeight
        guard height > 0 else { return }

        var targetPids = app.pids + app.origins.flatMap(\.pids)
        var targets = windowLister(targetPids)
        if targets.isEmpty, app.kind == "bin",
           let last = lastExternalFront,
           app.origins.contains(where: {
               $0.kind == "app" && Self.nameMatches($0.name, last.name)
           }) {
            // Orca-style split: the session host owns no window; the terminal
            // app the user just came from is the visible surface.
            targetPids.append(last.pid)
            targets = windowLister(targetPids)
        }
        guard !targets.isEmpty else { return }

        var ice: [FrostWindow] = []
        var usedTargets: [FrostTargetWindow] = []
        for target in targets {
            let frame = FrostGeometry.appKitFrame(target.frame, primaryHeight: height)
            guard frame.width >= 80, frame.height >= 60 else { continue }
            let window = FrostWindow(frame: frame)
            window.contentView = FrostIceView(
                frame: NSRect(origin: .zero, size: frame.size),
                style: effectProvider()
            )
            ice.append(window)
            usedTargets.append(target)
        }
        guard !ice.isEmpty else { return }

        let pill = FrostPillPanel(
            frame: NSRect(origin: .zero, size: FrostPillPanel.size),
            action: { [weak self] in self?.unfreeze(app.name) }
        )
        let group = Group(
            name: app.name,
            targets: usedTargets,
            ice: ice,
            pill: pill
        )
        groups[app.name] = group
        updateVisibility()
    }

    private static func nameMatches(_ a: String, _ b: String) -> Bool {
        let x = a.lowercased()
        let y = b.lowercased()
        guard x.count >= 3, y.count >= 3 else { return false }
        return x.hasPrefix(y) || y.hasPrefix(x)
    }

    func hide(name: String, animated: Bool = true) {
        guard let group = groups.removeValue(forKey: name) else { return }
        guard animated else {
            close(group)
            return
        }
        switch animationProvider() {
        case .none:
            close(group)
            return
        case .fade, .melt:
            break
        }

        var remaining = group.ice.count + (group.pill == nil ? 0 : 1)
        guard remaining > 0 else {
            close(group)
            return
        }
        let done: () -> Void = { [weak self] in
            remaining -= 1
            if remaining <= 0 { self?.close(group) }
        }

        if animationProvider() == .fade {
            for window in group.ice {
                (window.contentView as? FrostIceView)?.fadeOut(completion: done)
            }
        } else {
            // The ice melts outward from the Unfreeze pill. The pill is on
            // the largest visible region, so the other windows melt from their
            // nearest edge.
            let pillCenter = group.pill.map {
                NSPoint(x: $0.frame.midX, y: $0.frame.midY)
            }
            for window in group.ice {
                let local = pillCenter.map {
                    CGPoint(x: $0.x - window.frame.minX, y: $0.y - window.frame.minY)
                }
                (window.contentView as? FrostIceView)?.melt(from: local, completion: done)
            }
        }
        group.pill?.fadeOut(completion: done)
        // A layer that never calls back (its window was closed by the system)
        // must not leak the group forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.close(group)
        }
    }

    func hideAll(animated: Bool = true) {
        for name in Array(groups.keys) { hide(name: name, animated: animated) }
    }

    func removeAll(animated: Bool = false) {
        hideAll(animated: animated)
    }

    func shutdown() {
        removeAll(animated: false)
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
    }

    /// The panel is the source of truth: an app that is no longer frozen or
    /// partial (external resume, app quit) must lose its ice.
    func reconcile(frozen: Set<String>) {
        for name in Array(groups.keys) where !frozen.contains(name) {
            hide(name: name)
        }
    }

    var activeNames: Set<String> { Set(groups.keys) }

    // MARK: - Visibility

    /// Recompute which pieces of each frozen window are visible right now.
    /// Running this on activation, Space changes and app termination keeps the
    /// ice precise without a timer: the frozen app cannot move its own
    /// windows, so no polling is needed.
    private func updateVisibility() {
        guard !groups.isEmpty else { return }
        let height = primaryHeight
        guard height > 0 else { return }
        let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []

        let visibility = visibilityProvider()
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for group in groups.values where !group.closed {
            // "Frontmost only" restores the pre-2.6 behaviour: no ice while
            // the frozen app is behind another app.
            if visibility == .frontmost {
                let owners = Set(group.targets.map(\.ownerPID))
                let isFrontmost = front.map { $0 != getpid() && owners.contains($0) } ?? false
                if !isFrontmost {
                    for window in group.ice { window.orderOut(nil) }
                    group.pill?.orderOut(nil)
                    continue
                }
            }

            var bestIndex: Int?
            var bestRegion: CGRect?
            var localByIndex: [[CGRect]] = []

            for (index, target) in group.targets.enumerated() {
                let regions = FrostGeometry.visibleRegions(target: target, in: windows)
                let targetFrame = FrostGeometry.appKitFrame(
                    target.frame,
                    primaryHeight: height
                )
                let local = regions.map { region -> CGRect in
                    let appKit = FrostGeometry.appKitFrame(
                        region,
                        primaryHeight: height
                    )
                    return CGRect(
                        x: appKit.minX - targetFrame.minX,
                        y: appKit.minY - targetFrame.minY,
                        width: appKit.width,
                        height: appKit.height
                    )
                }
                localByIndex.append(local)

                if let largest = regions.max(by: {
                    $0.width * $0.height < $1.width * $1.height
                }) {
                    let area = largest.width * largest.height
                    if let current = bestRegion,
                       current.width * current.height >= area {
                        continue
                    }
                    bestIndex = index
                    bestRegion = largest
                }
            }

            for (index, window) in group.ice.enumerated() {
                let view = window.contentView as? FrostIceView
                view?.setVisible(
                    localByIndex[index],
                    showHint: index == bestIndex
                )
                if localByIndex[index].isEmpty {
                    window.orderOut(nil)
                } else {
                    view?.appear(animation: animationProvider())
                    window.orderFrontRegardless()
                }
            }

            guard let bestRegion,
                  bestRegion.width >= FrostPillPanel.size.width + 20,
                  bestRegion.height >= FrostPillPanel.size.height + 20
            else {
                group.pill?.orderOut(nil)
                continue
            }

            let appKit = FrostGeometry.appKitFrame(bestRegion, primaryHeight: height)
            let screen = NSScreen.screens.first {
                $0.frame.contains(NSPoint(x: appKit.midX, y: appKit.midY))
            }
            var pillFrame = FrostGeometry.pillFrame(
                for: appKit,
                size: FrostPillPanel.size,
                visibleFrame: screen?.visibleFrame
            )
            // Keep the pill inside the visible region, not merely on screen:
            // the region can be a side strip beside another app.
            pillFrame.origin.x = min(
                max(pillFrame.minX, appKit.minX + 8),
                appKit.maxX - FrostPillPanel.size.width - 8
            )
            pillFrame.origin.y = min(
                max(pillFrame.minY, appKit.minY + 8),
                appKit.maxY - FrostPillPanel.size.height - 8
            )
            group.pill?.setFrame(pillFrame, display: true)
            group.pill?.appear()
            group.pill?.orderFrontRegardless()
        }
    }

    /// Re-applies effect and visibility after a settings change. Called by
    /// AppState; no polling.
    func applySettings() {
        if effectProvider() == .off {
            removeAll(animated: false)
            return
        }
        for group in groups.values where !group.closed {
            for window in group.ice {
                (window.contentView as? FrostIceView)?.setStyle(effectProvider())
            }
        }
        updateVisibility()
    }

    private func close(_ group: Group) {
        guard !group.closed else { return }
        group.closed = true
        for window in group.ice {
            window.orderOut(nil)
            window.close()
        }
        group.pill?.orderOut(nil)
        group.pill?.close()
    }
}

// MARK: - Windows


private final class FrostWindow: NSWindow {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
    }

    required init?(coder: NSCoder) { nil }
}

private final class FrostPillPanel: NSPanel {
    static let size = CGSize(width: 150, height: 36)
    private var hasAppeared = false

    init(frame: NSRect, action: @escaping @MainActor () -> Void) {
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        // `isFloatingPanel` resets the level to .floating, so it must run
        // before the screen-saver level that lets the pill follow a
        // full-screen app.
        isFloatingPanel = true
        level = .screenSaver
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false

        let button = FrostUnfreezeButton(frame: NSRect(origin: .zero, size: frame.size))
        button.autoresizingMask = [.width, .height]
        button.actionClosure = action
        contentView = button
    }

    // A borderless panel refuses key status by default, and a button that can
    // never become key never receives the click.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func appear() {
        guard !hasAppeared else { return }
        hasAppeared = true
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    func fadeOut(completion: @escaping () -> Void) {
        guard let view = contentView else {
            completion()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            view.animator().alphaValue = 0
        } completionHandler: {
            completion()
        }
    }
}

/// `.nonactivatingPanel` keeps the click from activating MacClosedAwake, so
/// the app stays inactive and the ice remains visible through the melt.
private final class FrostUnfreezeButton: NSButton {
    var actionClosure: (@MainActor () -> Void)?
    private var hovering = false
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        wantsLayer = true
        layer?.masksToBounds = true
        contentTintColor = NSColor(calibratedRed: 0.78, green: 0.94, blue: 1, alpha: 1)
        image = NSImage(systemSymbolName: "snowflake", accessibilityDescription: "Unfreeze")
        imagePosition = .imageLeading
        imageHugsTitle = true
        imageScaling = .scaleProportionallyDown
        attributedTitle = NSAttributedString(
            string: "Unfreeze",
            attributes: [
                .foregroundColor: NSColor.white,
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            ]
        )
        target = self
        action = #selector(fire)
        toolTip = "Unfreeze this app and melt the ice"
        setAccessibilityLabel("Unfreeze")
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(
            roundedRect: rect,
            xRadius: rect.height / 2,
            yRadius: rect.height / 2
        )
        let colors: [NSColor] = hovering
            ? [
                NSColor(calibratedRed: 0.16, green: 0.30, blue: 0.42, alpha: 0.96),
                NSColor(calibratedRed: 0.07, green: 0.14, blue: 0.22, alpha: 0.94),
            ]
            : [
                NSColor(calibratedRed: 0.12, green: 0.23, blue: 0.34, alpha: 0.92),
                NSColor(calibratedRed: 0.05, green: 0.11, blue: 0.18, alpha: 0.90),
            ]
        NSGradient(colors: colors)?.draw(in: path, angle: -90)

        // A thin highlight across the top sells the glassy edge.
        let sheen = NSBezierPath(
            roundedRect: rect.insetBy(dx: 7, dy: 1.5),
            xRadius: rect.height / 2,
            yRadius: rect.height / 2
        )
        NSColor.white.withAlphaComponent(hovering ? 0.26 : 0.14).setStroke()
        sheen.lineWidth = 1
        sheen.stroke()

        NSColor(
            calibratedRed: 0.62, green: 0.86, blue: 1,
            alpha: hovering ? 0.92 : 0.52
        ).setStroke()
        path.lineWidth = 1
        path.stroke()

        super.draw(dirtyRect)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    @objc private func fire() {
        actionClosure?()
    }
}

// MARK: - Ice

private final class FrostIceView: NSView {
    /// Everything that is ice. Kept in one container so the melt mask can
    /// reveal it without also hiding the droplets.
    private let ice = CALayer()
    private let tint = CAGradientLayer()
    private let texture = CALayer()
    private let edgeFrost = CAGradientLayer()
    private let sheen = CAGradientLayer()
    private let glint = CAGradientLayer()
    private let cracks = CALayer()
    private let shards = CALayer()
    private let vignette = CAGradientLayer()
    private let rim = CAShapeLayer()
    private let droplets = CALayer()
    /// Visibility clip: the ice is only drawn where the frozen app is not
    /// covered by another app. The melt mask lives on `ice`, inside this clip.
    private let clip = CALayer()
    private let hint = CALayer()
    private let hintText = CATextLayer()
    private static let hintString: NSAttributedString = {
        let title = NSMutableAttributedString(
            string: "Frozen in MacClosedAwake\n",
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
        )
        title.append(NSAttributedString(
            string: "Unfreeze to use it again.",
            attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor.white.withAlphaComponent(0.72),
            ]
        ))
        return title
    }()
    private static let compactHintString = NSAttributedString(
        string: "Frozen in MacClosedAwake",
        attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
    )
    private var visibleRects: [CGRect] = []
    private var hintWanted = false
    private var style: FrostEffect = .frost

    private var hasAppeared = false
    private var isMelting = false

    init(frame: NSRect, style: FrostEffect = .frost) {
        self.style = style
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true

        ice.masksToBounds = true
        clip.masksToBounds = true
        layer?.addSublayer(clip)
        clip.addSublayer(ice)

        tint.colors = [
            NSColor(calibratedRed: 0.55, green: 0.80, blue: 0.98, alpha: 0.22).cgColor,
            NSColor(calibratedRed: 0.82, green: 0.95, blue: 1.00, alpha: 0.10).cgColor,
            NSColor(calibratedRed: 0.48, green: 0.74, blue: 0.95, alpha: 0.24).cgColor,
        ]
        tint.locations = [0, 0.52, 1]
        tint.startPoint = CGPoint(x: 0.05, y: 0.95)
        tint.endPoint = CGPoint(x: 0.95, y: 0.05)

        texture.contents = FrostTexture.image
        texture.contentsGravity = .resize
        texture.opacity = 0.92

        // Frost creeps in from the edges; the middle stays readable.
        edgeFrost.type = .radial
        edgeFrost.colors = [
            NSColor.clear.cgColor,
            NSColor.white.withAlphaComponent(0.03).cgColor,
            NSColor(calibratedRed: 0.88, green: 0.97, blue: 1, alpha: 0.30).cgColor,
        ]
        edgeFrost.locations = [0, 0.52, 1]
        edgeFrost.startPoint = CGPoint(x: 0.5, y: 0.5)
        edgeFrost.endPoint = CGPoint(x: 1.08, y: 1.08)

        // A single soft reflection band.
        sheen.colors = [
            NSColor.clear.cgColor,
            NSColor.white.withAlphaComponent(0.16).cgColor,
            NSColor.white.withAlphaComponent(0.02).cgColor,
            NSColor.clear.cgColor,
        ]
        sheen.locations = [0, 0.26, 0.40, 0.72]
        sheen.startPoint = CGPoint(x: 0.0, y: 1.0)
        sheen.endPoint = CGPoint(x: 1.0, y: 0.0)

        // A narrow specular band that sweeps across the ice once when it
        // appears. It is separate from `sheen` so moving it does not leave a
        // transparent gap in the static reflection.
        glint.colors = [
            NSColor.white.withAlphaComponent(0.0).cgColor,
            NSColor.white.withAlphaComponent(0.22).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor,
        ]
        glint.locations = [0, 0.5, 1]
        glint.startPoint = CGPoint(x: 0, y: 0.5)
        glint.endPoint = CGPoint(x: 1, y: 0.5)
        glint.opacity = 0

        vignette.type = .radial
        vignette.colors = [
            NSColor.clear.cgColor,
            NSColor(calibratedRed: 0.20, green: 0.44, blue: 0.70, alpha: 0.10).cgColor,
        ]
        vignette.locations = [0, 1]
        vignette.startPoint = CGPoint(x: 0.5, y: 0.5)
        vignette.endPoint = CGPoint(x: 1.08, y: 1.08)

        rim.fillColor = nil
        rim.strokeColor = NSColor.white.withAlphaComponent(0.26).cgColor
        rim.lineWidth = 1.2

        ice.addSublayer(tint)
        ice.addSublayer(texture)
        ice.addSublayer(edgeFrost)
        ice.addSublayer(cracks)
        ice.addSublayer(sheen)
        ice.addSublayer(glint)
        ice.addSublayer(shards)
        ice.addSublayer(vignette)
        ice.addSublayer(rim)

        hint.backgroundColor = NSColor(
            calibratedRed: 0.05, green: 0.12, blue: 0.20, alpha: 0.82
        ).cgColor
        hint.cornerRadius = 14
        hint.borderWidth = 1
        hint.borderColor = NSColor(
            calibratedRed: 0.62, green: 0.86, blue: 1, alpha: 0.35
        ).cgColor
        hint.masksToBounds = true
        hintText.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        hintText.alignmentMode = .center
        hintText.isWrapped = true
        hintText.string = Self.hintString
        hint.addSublayer(hintText)
        hint.isHidden = true
        ice.addSublayer(hint)
        ice.opacity = 0

        droplets.masksToBounds = true
        clip.addSublayer(droplets)
        applyStyle()
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.frame = bounds
        ice.frame = bounds
        tint.frame = bounds
        texture.frame = bounds
        edgeFrost.frame = bounds
        sheen.frame = bounds
        // Static position; `sweepGlint()` animates the presentation only.
        let band = max(80, bounds.width * 0.22)
        glint.bounds = CGRect(x: 0, y: 0, width: band, height: bounds.height)
        glint.position = CGPoint(x: -band, y: bounds.height / 2)
        cracks.frame = bounds
        shards.frame = bounds
        vignette.frame = bounds
        rim.frame = bounds
        droplets.frame = bounds
        layoutShards()
        layoutCracks()
        layoutRim()
        applyVisibilityMask()
        layoutHint()
        CATransaction.commit()
    }

    /// Crystallise once, the first time the ice is actually on screen.
    func appear(animation: FrostAnimation = .melt) {
        guard !hasAppeared else { return }
        hasAppeared = true
        guard !isMelting else { return }
        switch animation {
        case .none:
            ice.opacity = 1
        case .fade:
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.22
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ice.add(fade, forKey: "frostIn")
            ice.opacity = 1
            sweepGlint()
        case .melt:
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.28
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.972
            scale.toValue = 1
            scale.duration = 0.36
            scale.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ice.add(fade, forKey: "frostIn")
            ice.add(scale, forKey: "frostInScale")
            ice.opacity = 1
            sweepGlint()
        }
    }

    /// A single specular pass, left-to-right. The layer's model position stays
    /// off-screen, so the effect is one-shot and costs nothing afterwards.
    private func sweepGlint() {
        let w = bounds.width
        guard w > 0 else { return }
        let band = max(80, w * 0.22)
        let move = CABasicAnimation(keyPath: "position.x")
        move.fromValue = -band
        move.toValue = w + band
        move.duration = 0.85
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        glint.add(move, forKey: "glintSweep")

        let glow = CAKeyframeAnimation(keyPath: "opacity")
        glow.values = [0, 1, 1, 0]
        glow.keyTimes = [0, 0.18, 0.62, 1]
        glow.duration = 0.85
        glint.add(glow, forKey: "glintFade")
    }

    func setStyle(_ value: FrostEffect) {
        guard style != value else { return }
        style = value
        applyStyle()
    }

    /// Frost is the full ice; Edge keeps a clear centre; Glass is a clean
    /// tinted sheen. The hint and the Unfreeze pill are always part of the
    /// style.
    private func applyStyle() {
        switch style {
        case .off:
            ice.isHidden = true
        case .frost:
            ice.isHidden = false
            texture.isHidden = false
            texture.opacity = 0.92
            cracks.isHidden = false
            cracks.opacity = 1
            shards.isHidden = false
            shards.opacity = 1
            edgeFrost.isHidden = false
            edgeFrost.opacity = 0.8
            tint.opacity = 1
            sheen.opacity = 0.8
            vignette.opacity = 1
        case .edge:
            ice.isHidden = false
            texture.isHidden = false
            texture.opacity = 0.14
            cracks.isHidden = true
            shards.isHidden = false
            shards.opacity = 0.55
            edgeFrost.isHidden = false
            edgeFrost.opacity = 1
            // Keep the middle readable: only a light wash under the frost.
            tint.opacity = 0.3
            sheen.opacity = 0.9
            vignette.opacity = 0.6
        case .glass:
            ice.isHidden = false
            texture.isHidden = true
            cracks.isHidden = true
            shards.isHidden = true
            edgeFrost.isHidden = true
            tint.opacity = 0.8
            sheen.opacity = 1
            vignette.opacity = 0.35
        }
    }

    /// A plain fade for the "Fade" animation setting.
    func fadeOut(completion: @escaping () -> Void) {
        guard let layer else {
            completion()
            return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.28
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        layer.add(fade, forKey: "fadeOut")
        layer.opacity = 0
        CATransaction.commit()
    }

    /// Clips the ice to the visible parts of the app. Empty means a covering
    /// app hides the whole window; the controller orders it out in that case.
    func setVisible(_ rects: [CGRect], showHint: Bool) {
        guard rects != visibleRects || showHint != hintWanted else { return }
        visibleRects = rects
        hintWanted = showHint
        applyVisibilityMask()
        layoutHint()
    }

    private func applyVisibilityMask() {
        guard let layer else { return }
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        if visibleRects.isEmpty {
            let mask = CAShapeLayer()
            mask.frame = bounds
            mask.path = CGMutablePath()
            clip.mask = mask
            return
        }
        if visibleRects.count == 1 {
            let rect = visibleRects[0]
            if rect.minX <= 0.5, rect.minY <= 0.5,
               rect.maxX >= w - 0.5, rect.maxY >= h - 0.5 {
                clip.mask = nil
                return
            }
        }
        let flipped = layer.isGeometryFlipped
        let path = CGMutablePath()
        for rect in visibleRects {
            let y = flipped ? h - rect.maxY : rect.minY
            path.addRect(CGRect(
                x: rect.minX,
                y: y,
                width: rect.width,
                height: rect.height
            ))
        }
        let mask = CAShapeLayer()
        mask.frame = bounds
        mask.fillColor = NSColor.white.cgColor
        mask.path = path
        clip.mask = mask
    }

    private func layoutHint() {
        guard hintWanted,
              let rect = visibleRects.max(by: {
                  $0.width * $0.height < $1.width * $1.height
              }),
              rect.height >= 110
        else {
            hint.isHidden = true
            return
        }

        let size: CGSize
        let insets: (dx: CGFloat, dy: CGFloat)
        if rect.width >= 316 {
            size = CGSize(width: 300, height: 56)
            insets = (12, 7)
            hintText.string = Self.hintString
        } else if rect.width >= 190 {
            // Narrow window: one line, sized to the visible strip.
            size = CGSize(width: min(rect.width - 24, 260), height: 36)
            insets = (10, 8)
            hintText.string = Self.compactHintString
        } else {
            hint.isHidden = true
            return
        }

        let x = min(
            max(rect.midX - size.width / 2, rect.minX + 8),
            rect.maxX - size.width - 8
        )
        let y = layer?.isGeometryFlipped == true
            ? rect.minY + 24
            : rect.maxY - size.height - 24
        hint.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
        hintText.frame = hint.bounds.insetBy(dx: insets.dx, dy: insets.dy)
        hint.isHidden = false
    }

    /// One-shot melt. The ice dissolves outward from the Unfreeze pill (or the
    /// centre), shards drop, and a handful of droplets fall with it.
    func melt(from viewPoint: CGPoint?, completion: @escaping () -> Void) {
        guard !isMelting else {
            completion()
            return
        }
        isMelting = true
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else {
            completion()
            return
        }

        var center = viewPoint ?? CGPoint(x: w / 2, y: h / 2)
        // The view is bottom-left based; the backing layer may be flipped.
        if layer?.isGeometryFlipped == true { center.y = h - center.y }
        center.x = min(max(center.x, 0), w)
        center.y = min(max(center.y, 0), h)

        let radius = max(
            hypot(center.x, center.y),
            hypot(w - center.x, center.y),
            hypot(center.x, h - center.y),
            hypot(w - center.x, h - center.y)
        ) + 16
        let mask = CAShapeLayer()
        mask.fillRule = .evenOdd
        mask.frame = CGRect(origin: .zero, size: bounds.size)
        mask.path = holePath(center: center, radius: radius)
        ice.mask = mask

        let reveal = CABasicAnimation(keyPath: "path")
        reveal.fromValue = holePath(center: center, radius: 0.01)
        reveal.toValue = holePath(center: center, radius: radius)
        reveal.duration = 0.58
        reveal.timingFunction = CAMediaTimingFunction(name: .easeIn)
        mask.add(reveal, forKey: "reveal")

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        // Longer than the reveal: the window stays transparent long enough
        // for the droplets to finish their fall, then closes.
        fade.duration = 1.0
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)

        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        ice.add(fade, forKey: "frostMelt")
        ice.opacity = 0
        flyShards()
        CATransaction.commit()

        addDroplets()
    }

    private func holePath(center: CGPoint, radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addRect(CGRect(origin: .zero, size: bounds.size))
        path.addEllipse(in: CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        ))
        return path
    }

    private func layoutRim() {
        rim.path = CGPath(
            roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75),
            cornerWidth: 9,
            cornerHeight: 9,
            transform: nil
        )
    }

    private func layoutShards() {
        shards.sublayers?.forEach { $0.removeFromSuperlayer() }
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        // Small corner facets, not window-sized panes: they should read as
        // broken ice at the edges, not as a tinted sheet over the content.
        let corners: [(CGPoint, CGPoint, CGPoint)] = [
            (CGPoint(x: 0, y: h), CGPoint(x: w * 0.11, y: h), CGPoint(x: 0, y: h * 0.86)),
            (CGPoint(x: w, y: h), CGPoint(x: w * 0.89, y: h), CGPoint(x: w, y: h * 0.87)),
            (CGPoint(x: 0, y: 0), CGPoint(x: w * 0.10, y: 0), CGPoint(x: 0, y: h * 0.12)),
            (CGPoint(x: w, y: 0), CGPoint(x: w * 0.90, y: 0), CGPoint(x: w, y: h * 0.11)),
            (CGPoint(x: w * 0.31, y: h), CGPoint(x: w * 0.37, y: h), CGPoint(x: w * 0.33, y: h * 0.91)),
            (CGPoint(x: w * 0.66, y: 0), CGPoint(x: w * 0.72, y: 0), CGPoint(x: w * 0.69, y: h * 0.07)),
        ]
        for (index, corner) in corners.enumerated() {
            let shape = CAShapeLayer()
            let path = CGMutablePath()
            path.addLines(between: [corner.0, corner.1, corner.2])
            path.closeSubpath()
            shape.path = path
            shape.fillColor = NSColor(
                calibratedRed: 0.84, green: 0.95, blue: 1,
                alpha: index % 2 == 0 ? 0.10 : 0.06
            ).cgColor
            shape.strokeColor = NSColor.white.withAlphaComponent(0.16).cgColor
            shape.lineWidth = 0.8
            shards.addSublayer(shape)
        }
    }

    private func layoutCracks() {
        cracks.sublayers?.forEach { $0.removeFromSuperlayer() }
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        var generator = FrostRandom(seed: UInt64(w) &* 31 &+ UInt64(h))
        for _ in 0 ..< 7 {
            var x = CGFloat.random(in: 0 ... w, using: &generator)
            var y = CGFloat.random(in: 0 ... h, using: &generator)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x, y: y))
            let segments = Int.random(in: 3 ... 5, using: &generator)
            for _ in 0 ..< segments {
                x += CGFloat.random(in: -70 ... 70, using: &generator)
                y += CGFloat.random(in: -70 ... 70, using: &generator)
                path.addLine(to: CGPoint(x: x, y: y))
            }
            let line = CAShapeLayer()
            line.path = path
            line.fillColor = nil
            line.strokeColor = NSColor(
                calibratedRed: 0.90, green: 0.97, blue: 1,
                alpha: CGFloat.random(in: 0.07 ... 0.15, using: &generator)
            ).cgColor
            line.lineWidth = CGFloat.random(in: 0.6 ... 1.3, using: &generator)
            line.lineCap = .round
            cracks.addSublayer(line)
        }
    }

    private func flyShards() {
        let down: CGFloat = layer?.isGeometryFlipped == true ? 1 : -1
        for (index, shard) in (shards.sublayers ?? []).enumerated() {
            guard let shard = shard as? CAShapeLayer else { continue }
            let dx = CGFloat.random(in: -34 ... 34)
            let dy = down * CGFloat.random(in: 26 ... 74)
            let move = CABasicAnimation(keyPath: "transform.translation")
            move.fromValue = NSValue(point: .zero)
            move.toValue = NSValue(point: CGPoint(x: dx, y: dy))
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = CGFloat.random(in: -0.55 ... 0.55)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [move, spin, fade]
            group.duration = Double.random(in: 0.42 ... 0.66)
            group.beginTime = CACurrentMediaTime() + Double(index) * 0.012
            group.timingFunction = CAMediaTimingFunction(name: .easeIn)
            group.fillMode = .backwards
            shard.add(group, forKey: "shardMelt")
            shard.opacity = 0
        }
    }

    private func addDroplets() {
        droplets.sublayers?.forEach { $0.removeFromSuperlayer() }
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        let down: CGFloat = layer?.isGeometryFlipped == true ? 1 : -1
        for index in 0 ..< 14 {
            let radius = CGFloat.random(in: 1.2 ... 4.2)
            let tall = index % 3 == 0
            let drop = CAShapeLayer()
            drop.path = CGPath(
                ellipseIn: CGRect(
                    x: -radius,
                    y: -radius * (tall ? 1.8 : 1),
                    width: radius * 2,
                    height: radius * (tall ? 3.6 : 2)
                ),
                transform: nil
            )
            drop.fillColor = NSColor(
                calibratedRed: 0.80, green: 0.93, blue: 1, alpha: 0.58
            ).cgColor
            let x = CGFloat.random(in: 0.08 ... 0.92) * w
            let y = CGFloat.random(in: 0.05 ... 0.80) * h
            drop.position = CGPoint(x: x, y: y)
            droplets.addSublayer(drop)

            let fall = CABasicAnimation(keyPath: "position.y")
            fall.fromValue = y
            fall.toValue = y + down * (h * CGFloat.random(in: 0.18 ... 0.42) + 50)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.85
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [fall, fade]
            group.duration = Double.random(in: 0.55 ... 0.95)
            group.beginTime = CACurrentMediaTime() + Double.random(in: 0 ... 0.16)
            group.timingFunction = CAMediaTimingFunction(name: .easeIn)
            group.fillMode = .backwards
            drop.add(group, forKey: "dropMelt")
            drop.opacity = 0
        }
    }
}

// MARK: - Texture

/// A small deterministic generator so the cracks are stable for a given size.
private struct FrostRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

/// One frost texture, generated once and shared by every overlay. Drawing it
/// costs a few milliseconds; after that it is a static image.
private enum FrostTexture {
    static let image: CGImage? = make()

    private static func make() -> CGImage? {
        let size = 640
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))

        var rng = FrostRandom(seed: 0xC0FFEE)
        func rand(_ range: ClosedRange<CGFloat>) -> CGFloat {
            CGFloat.random(in: range, using: &rng)
        }

        // Soft cloudy patches give the surface depth. Drawn as radial
        // gradients so they have no visible circular edge.
        let cloudColors = [
            CGColor(gray: 1, alpha: 0),
            CGColor(gray: 1, alpha: 0.035),
            CGColor(gray: 1, alpha: 0),
        ] as CFArray
        if let clouds = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: cloudColors,
            locations: [0, 0.55, 1]
        ) {
            for _ in 0 ..< 34 {
                let radius = rand(26 ... 110)
                let center = CGPoint(
                    x: rand(0 ... CGFloat(size)),
                    y: rand(0 ... CGFloat(size))
                )
                ctx.drawRadialGradient(
                    clouds,
                    startCenter: center,
                    startRadius: 0,
                    endCenter: center,
                    endRadius: radius,
                    options: []
                )
            }
        }

        // Fine frost specks.
        for _ in 0 ..< 900 {
            let x = rand(0 ... CGFloat(size))
            let y = rand(0 ... CGFloat(size))
            let radius = rand(0.4 ... 2.2)
            ctx.setFillColor(CGColor(gray: 1, alpha: rand(0.03 ... 0.14)))
            ctx.fillEllipse(in: CGRect(
                x: x - radius,
                y: y - radius,
                width: radius * 2,
                height: radius * 2
            ))
        }

        // Feathery fern crystals: a stem with angled branches.
        for _ in 0 ..< 46 {
            let start = CGPoint(x: rand(0 ... CGFloat(size)), y: rand(0 ... CGFloat(size)))
            let angle = rand(0 ... (.pi * 2))
            let length = rand(10 ... 32)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: rand(0.04 ... 0.11)))
            ctx.setLineWidth(rand(0.5 ... 0.9))
            let end = CGPoint(
                x: start.x + cos(angle) * length,
                y: start.y + sin(angle) * length
            )
            ctx.move(to: start)
            ctx.addLine(to: end)
            let branches = Int.random(in: 3 ... 5, using: &rng)
            for branch in 0 ..< branches {
                let t = CGFloat(branch + 1) / CGFloat(branches + 1)
                let point = CGPoint(
                    x: start.x + (end.x - start.x) * t,
                    y: start.y + (end.y - start.y) * t
                )
                for side in [CGFloat(-1), CGFloat(1)] {
                    let branchAngle = angle + side * (.pi / 3)
                    let branchLength = length * (0.24 + 0.18 * rand(0 ... 1)) * (1 - t * 0.35)
                    ctx.move(to: point)
                    ctx.addLine(to: CGPoint(
                        x: point.x + cos(branchAngle) * branchLength,
                        y: point.y + sin(branchAngle) * branchLength
                    ))
                }
            }
            ctx.strokePath()
        }

        // Long cracks, with a faint cold shadow under a brighter core.
        for _ in 0 ..< 12 {
            var x = rand(0 ... CGFloat(size))
            var y = rand(0 ... CGFloat(size))
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x, y: y))
            for _ in 0 ..< 4 {
                x += rand(-78 ... 78)
                y += rand(-78 ... 78)
                path.addLine(to: CGPoint(x: x, y: y))
            }
            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(
                red: 0.10, green: 0.24, blue: 0.38, alpha: rand(0.05 ... 0.10)
            ))
            ctx.setLineWidth(1.8)
            ctx.strokePath()
            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: rand(0.06 ... 0.13)))
            ctx.setLineWidth(0.7)
            ctx.strokePath()
        }

        // A few sparkles where the frost catches the light.
        for _ in 0 ..< 20 {
            let x = rand(0 ... CGFloat(size))
            let y = rand(0 ... CGFloat(size))
            let r = rand(1.4 ... 3.6)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: rand(0.12 ... 0.26)))
            ctx.setLineWidth(0.7)
            ctx.move(to: CGPoint(x: x - r, y: y))
            ctx.addLine(to: CGPoint(x: x + r, y: y))
            ctx.move(to: CGPoint(x: x, y: y - r))
            ctx.addLine(to: CGPoint(x: x, y: y + r))
            ctx.strokePath()
        }

        return ctx.makeImage()
    }
}
