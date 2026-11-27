import AppKit
import Foundation

/// Tracks the authoritative frontmost application. NSWorkspace's activation
/// notification is the primary signal; a light poll is the safety net, because
/// a missed notification would strand an Auto app on Eco.
@MainActor
public final class FocusWatcher {
    public var onChange: ((String?) -> Void)?
    public private(set) var currentBundleId: String?

    private let workspace: NSWorkspace
    private let pollInterval: TimeInterval
    private let frontProvider: () -> String?
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    private var tracker = FocusTracker()

    public init(
        workspace: NSWorkspace = .shared,
        pollInterval: TimeInterval = 0.7,
        frontProvider: (() -> String?)? = nil
    ) {
        self.workspace = workspace
        self.pollInterval = pollInterval
        self.frontProvider = frontProvider ?? {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        }
        self.currentBundleId = self.frontProvider()
        tracker.seed(self.currentBundleId)
    }

    public func start() {
        guard observer == nil else { return }
        observer = workspace.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { () -> Void in
                _ = self?.refresh()
            }
        }
        let timer = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { () -> Void in
                _ = self?.refresh()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stop() {
        if let observer {
            workspace.notificationCenter.removeObserver(observer)
            self.observer = nil
        }
        timer?.invalidate()
        timer = nil
    }

    /// Returns true when this call observed a real change worth a tick.
    @discardableResult
    public func refresh() -> Bool {
        let next = frontProvider()
        let changed = tracker.update(next)
        currentBundleId = next
        if changed { onChange?(next) }
        return changed
    }

    deinit {
        if let observer {
            workspace.notificationCenter.removeObserver(observer)
        }
        timer?.invalidate()
    }
}

/// The comparison rule from 1.12: the first reading only establishes a
/// baseline; a change is reported only against an earlier real reading. That
/// keeps launch from firing a spurious reconciliation tick.
public struct FocusTracker: Equatable, Sendable {
    private(set) var last: String?

    public init() {}

    public mutating func seed(_ bundleId: String?) {
        last = bundleId
    }

    public mutating func update(_ bundleId: String?) -> Bool {
        defer { last = bundleId }
        guard let previous = last else { return false }
        return previous != bundleId
    }
}
