import AppKit
import CoreGraphics
import MCACore
import QuartzCore

/// Draws a static ice layer over the windows of a frozen app.
///
/// This is our own borderless window, not an injected view: no Accessibility
/// or Screen Recording permission is involved. The frozen app is SIGSTOPped,
/// so its window bounds cannot change; the layer is built once and then idle.
/// There is no blur, no timer and no polling — the only animation is the
/// one-shot melt when the user unlocks.
@MainActor
final class FrostOverlayController {
    private final class Group {
        let name: String
        let pids: Set<pid_t>
        let ice: [FrostWindow]
        let pill: FrostPillPanel?
        var closed = false

        init(name: String, pids: Set<pid_t>, ice: [FrostWindow], pill: FrostPillPanel?) {
            self.name = name
            self.pids = pids
            self.ice = ice
            self.pill = pill
        }
    }

    private var groups: [String: Group] = [:]
    private var observers: [NSObjectProtocol] = []
    private let unlock: @MainActor (String) -> Void
    private let windowLister: ([Int32]) -> [FrostTargetWindow]
    /// The last app the user was in before opening our panel. A split terminal
    /// such as Orca runs sessions in a helper app that owns no window, so this
    /// is the fallback surface for a frozen claude.exe row.
    private var lastExternalFront: (pid: pid_t, name: String)?

    private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    init(
        unlock: @escaping @MainActor (String) -> Void,
        windowLister: @escaping ([Int32]) -> [FrostTargetWindow] = FrostOverlayController.systemWindows
    ) {
        self.unlock = unlock
        self.windowLister = windowLister
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != getpid() {
            lastExternalFront = (front.processIdentifier, front.localizedName ?? "")
        }
        // The ice belongs to the frozen app, not to us: show it only while
        // that app is frontmost, so a floating layer never frosts another app
        // that happens to overlap it.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else {
                    self?.frontmostChanged(to: nil)
                    return
                }
                if app.processIdentifier != getpid() {
                    self?.lastExternalFront = (app.processIdentifier, app.localizedName ?? "")
                }
                self?.frontmostChanged(to: app.processIdentifier)
            }
        })
    }

    /// Permission-free: `CGWindowListCopyWindowInfo` returns owner pid, layer,
    /// alpha and bounds without Screen Recording or Accessibility.
    nonisolated static func systemWindows(for pids: [Int32]) -> [FrostTargetWindow] {
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo(
                  [.optionOnScreenOnly, .excludeDesktopElements],
                  kCGNullWindowID
              ) as? [[String: Any]]
        else { return [] }
        return FrostGeometry.targets(from: list, pids: Set(pids))
    }

    func show(_ app: SampledApp) {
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
        for target in targets {
            let frame = FrostGeometry.appKitFrame(target.frame, primaryHeight: height)
            guard frame.width >= 80, frame.height >= 60 else { continue }
            let window = FrostWindow(frame: frame)
            window.contentView = FrostIceView(frame: NSRect(origin: .zero, size: frame.size))
            ice.append(window)
        }
        guard !ice.isEmpty else { return }

        let largest = targets.max { lhs, rhs in
            lhs.frame.width * lhs.frame.height < rhs.frame.width * rhs.frame.height
        } ?? targets[0]
        let mainFrame = FrostGeometry.appKitFrame(largest.frame, primaryHeight: height)
        let screen = NSScreen.screens.first {
            $0.frame.contains(NSPoint(x: mainFrame.midX, y: mainFrame.midY))
        }
        let pillFrame = FrostGeometry.pillFrame(
            for: mainFrame,
            size: FrostPillPanel.size,
            visibleFrame: screen?.visibleFrame
        )
        let pill = FrostPillPanel(frame: pillFrame, action: { [weak self] in
            self?.unlock(app.name)
        })

        let frontPids = Set(targetPids).union(targets.map(\.ownerPID))
        let group = Group(name: app.name, pids: frontPids, ice: ice, pill: pill)
        groups[app.name] = group
        frontmostChanged(to: NSWorkspace.shared.frontmostApplication?.processIdentifier)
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
        var remaining = group.ice.count + (group.pill == nil ? 0 : 1)
        guard remaining > 0 else {
            close(group)
            return
        }
        let done: () -> Void = { [weak self] in
            remaining -= 1
            if remaining <= 0 { self?.close(group) }
        }
        for window in group.ice {
            (window.contentView as? FrostIceView)?.melt(completion: done)
        }
        group.pill?.fadeOut(completion: done)
        // A layer that never calls back (its window was closed by the system)
        // must not leak the group forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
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

    // MARK: - Ordering

    private func orderFront(_ group: Group) {
        guard !group.closed else { return }
        for window in group.ice { window.orderFrontRegardless() }
        group.pill?.orderFrontRegardless()
    }

    private func orderOut(_ group: Group) {
        guard !group.closed else { return }
        for window in group.ice { window.orderOut(nil) }
        group.pill?.orderOut(nil)
    }

    private func frontmostChanged(to pid: pid_t?) {
        for group in groups.values {
            if let pid, pid != getpid(), group.pids.contains(pid) {
                orderFront(group)
            } else {
                orderOut(group)
            }
        }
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
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
    }

    required init?(coder: NSCoder) { nil }
}

private final class FrostPillPanel: NSPanel {
    static let size = CGSize(width: 138, height: 34)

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
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false

        let button = FrostUnlockButton(frame: NSRect(origin: .zero, size: frame.size))
        button.autoresizingMask = [.width, .height]
        button.actionClosure = action
        contentView = button
    }

    // A borderless panel refuses key status by default, and a button that can
    // never become key never receives the click.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func fadeOut(completion: @escaping () -> Void) {
        guard let view = contentView else {
            completion()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            view.animator().alphaValue = 0
        } completionHandler: {
            completion()
        }
    }
}

/// `.nonactivatingPanel` keeps the click from activating MacClosedAwake, so
/// the app stays inactive and the ice remains visible through the melt.
private final class FrostUnlockButton: NSButton {
    var actionClosure: (@MainActor () -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.06, alpha: 0.86).cgColor
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(calibratedRed: 0.55, green: 0.8, blue: 0.95, alpha: 0.55).cgColor
        contentTintColor = .white
        image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Unlock")
        imagePosition = .imageLeading
        imageScaling = .scaleProportionallyDown
        attributedTitle = NSAttributedString(
            string: "Unlock",
            attributes: [
                .foregroundColor: NSColor.white,
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            ]
        )
        target = self
        action = #selector(fire)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func fire() {
        actionClosure?()
    }
}

// MARK: - Ice

private final class FrostIceView: NSView {
    private let tint = CAGradientLayer()
    private let texture = CALayer()
    private let shards = CALayer()
    private let vignette = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true

        tint.colors = [
            NSColor(calibratedRed: 0.62, green: 0.84, blue: 0.98, alpha: 0.30).cgColor,
            NSColor(calibratedRed: 0.78, green: 0.92, blue: 1.00, alpha: 0.16).cgColor,
            NSColor(calibratedRed: 0.52, green: 0.76, blue: 0.92, alpha: 0.34).cgColor,
        ]
        tint.startPoint = CGPoint(x: 0.1, y: 0.9)
        tint.endPoint = CGPoint(x: 0.9, y: 0.1)

        texture.contents = FrostTexture.image
        texture.contentsGravity = .resizeAspectFill
        texture.opacity = 0.85

        vignette.type = .radial
        vignette.colors = [NSColor.clear.cgColor, NSColor(calibratedWhite: 1, alpha: 0.10).cgColor]
        vignette.startPoint = CGPoint(x: 0.5, y: 0.5)
        vignette.endPoint = CGPoint(x: 1.05, y: 1.05)

        layer?.addSublayer(tint)
        layer?.addSublayer(texture)
        layer?.addSublayer(shards)
        layer?.addSublayer(vignette)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.frame = bounds
        texture.frame = bounds
        shards.frame = bounds
        vignette.frame = bounds
        layoutShards()
        CATransaction.commit()
    }

    func melt(completion: @escaping () -> Void) {
        guard let layer else {
            completion()
            return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.45
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1
        scale.toValue = 1.03
        scale.duration = 0.45

        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        layer.add(fade, forKey: "frostMelt")
        layer.add(scale, forKey: "frostScale")
        layer.opacity = 0
        CATransaction.commit()
        addDroplets()
    }

    private func layoutShards() {
        shards.sublayers?.forEach { $0.removeFromSuperlayer() }
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        let corners: [(CGPoint, CGPoint, CGPoint)] = [
            (CGPoint(x: 0, y: h), CGPoint(x: w * 0.22, y: h), CGPoint(x: 0, y: h * 0.72)),
            (CGPoint(x: w, y: h), CGPoint(x: w * 0.80, y: h), CGPoint(x: w, y: h * 0.76)),
            (CGPoint(x: 0, y: 0), CGPoint(x: w * 0.18, y: 0), CGPoint(x: 0, y: h * 0.20)),
            (CGPoint(x: w, y: 0), CGPoint(x: w * 0.84, y: 0), CGPoint(x: w, y: h * 0.16)),
            (CGPoint(x: w * 0.30, y: h), CGPoint(x: w * 0.42, y: h), CGPoint(x: w * 0.34, y: h * 0.82)),
            (CGPoint(x: w * 0.62, y: 0), CGPoint(x: w * 0.74, y: 0), CGPoint(x: w * 0.70, y: h * 0.15)),
        ]
        for (index, corner) in corners.enumerated() {
            let shape = CAShapeLayer()
            let path = CGMutablePath()
            path.addLines(between: [corner.0, corner.1, corner.2])
            path.closeSubpath()
            shape.path = path
            shape.fillColor = NSColor(
                calibratedRed: 0.78, green: 0.92, blue: 1,
                alpha: index % 2 == 0 ? 0.16 : 0.10
            ).cgColor
            shape.strokeColor = NSColor(calibratedWhite: 1, alpha: 0.18).cgColor
            shape.lineWidth = 1
            shards.addSublayer(shape)
        }
    }

    private func addDroplets() {
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0, let layer else { return }
        for _ in 0 ..< 6 {
            let drop = CAShapeLayer()
            let radius = CGFloat.random(in: 2 ... 5)
            let x = CGFloat.random(in: 0.15 ... 0.85) * w
            let y = h * 0.20 + CGFloat.random(in: 0 ... 0.25) * h
            drop.path = CGPath(
                ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2),
                transform: nil
            )
            drop.fillColor = NSColor(
                calibratedRed: 0.75, green: 0.90, blue: 1, alpha: 0.55
            ).cgColor
            drop.position = CGPoint(x: x, y: y)
            layer.addSublayer(drop)

            let move = CABasicAnimation(keyPath: "position.y")
            move.fromValue = y
            move.toValue = y - 60
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.7
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [move, fade]
            group.duration = 0.45
            group.timingFunction = CAMediaTimingFunction(name: .easeIn)
            drop.add(group, forKey: "melt")
            drop.opacity = 0
        }
    }
}

// MARK: - Texture

/// One 512×512 frost texture, generated once and shared by every overlay.
/// Drawing it costs a few milliseconds; after that it is a static image.
private enum FrostTexture {
    static let image: CGImage? = make()

    private static func make() -> CGImage? {
        let size = 512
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

        var rng = SystemRandomNumberGenerator()
        func rand(_ range: ClosedRange<CGFloat>) -> CGFloat {
            CGFloat.random(in: range, using: &rng)
        }

        // Fine frost specks.
        for _ in 0 ..< 520 {
            let x = rand(0 ... CGFloat(size))
            let y = rand(0 ... CGFloat(size))
            let radius = rand(0.5 ... 2.6)
            ctx.setFillColor(CGColor(gray: 1, alpha: rand(0.03 ... 0.13)))
            ctx.fillEllipse(in: CGRect(
                x: x - radius,
                y: y - radius,
                width: radius * 2,
                height: radius * 2
            ))
        }

        // Six-spoke crystals.
        ctx.setLineWidth(1)
        for _ in 0 ..< 34 {
            let cx = rand(0 ... CGFloat(size))
            let cy = rand(0 ... CGFloat(size))
            let radius = rand(6 ... 26)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: rand(0.05 ... 0.14)))
            for spoke in 0 ..< 6 {
                let angle = CGFloat(spoke) * .pi / 3
                ctx.move(to: CGPoint(x: cx, y: cy))
                ctx.addLine(to: CGPoint(
                    x: cx + cos(angle) * radius,
                    y: cy + sin(angle) * radius
                ))
            }
            ctx.strokePath()
        }

        // Long cracks.
        for _ in 0 ..< 10 {
            var x = rand(0 ... CGFloat(size))
            var y = rand(0 ... CGFloat(size))
            ctx.setStrokeColor(CGColor(gray: 1, alpha: rand(0.04 ... 0.10)))
            ctx.setLineWidth(rand(0.5 ... 1.2))
            ctx.move(to: CGPoint(x: x, y: y))
            for _ in 0 ..< 4 {
                x += rand(-70 ... 70)
                y += rand(-70 ... 70)
                ctx.addLine(to: CGPoint(x: x, y: y))
            }
            ctx.strokePath()
        }

        return ctx.makeImage()
    }
}
