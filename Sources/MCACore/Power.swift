import Foundation
import IOKit.pwr_mgt

public struct PowerSnapshot: Equatable, Sendable {
    public let onAC: Bool
    public let percent: Int?

    public init(onAC: Bool, percent: Int?) {
        self.onAC = onAC
        self.percent = percent
    }
}

public protocol PowerReading: Sendable {
    func snapshot() async -> PowerSnapshot
}

public struct PMSetPowerReader: PowerReading {
    public init() {}

    public func snapshot() async -> PowerSnapshot {
        await Task.detached(priority: .utility) {
            do {
                // BoundedProcess waits on a termination handler and caps the
                // run, so a stalled power daemon becomes a quick fallback
                // instead of a 60 ms-per-poll run-loop wait.
                let result = try BoundedProcess.run(
                    executable: "/usr/bin/pmset",
                    arguments: ["-g", "batt"],
                    timeout: 4
                )
                return Self.parseBattery(result.stdout)
            } catch {
                // Same conservative fallback as 1.12: if the reading fails, do
                // not treat the machine as being on critical battery.
                return PowerSnapshot(onAC: true, percent: nil)
            }
        }.value
    }

    public static func parseBattery(_ output: String) -> PowerSnapshot {
        let onAC = output.contains("AC Power")
        let percent: Int?
        if let range = output.range(of: #"(\d+)%"#, options: .regularExpression) {
            percent = Int(output[range].dropLast())
        } else {
            percent = nil
        }
        return PowerSnapshot(onAC: onAC, percent: percent)
    }
}

/// The pure half of battery protection. Keeping this separate means the 60 s
/// grace path can be tested without waiting a minute or draining a battery.
public enum BatteryAction: Equatable, Sendable {
    case none
    case beginGrace
    case cancelGrace
    case restoreNow
}

public enum BatteryGuard {
    public static func evaluate(
        _ power: PowerSnapshot,
        protect: Bool,
        graceEnabled: Bool,
        graceActive: Bool
    ) -> BatteryAction {
        guard protect else { return graceActive ? .cancelGrace : .none }
        let critical = !power.onAC && (power.percent ?? 100) <= 2
        guard critical else { return graceActive ? .cancelGrace : .none }
        if graceActive { return .none }
        return graceEnabled ? .beginGrace : .restoreNow
    }
}

/// One user-facing low-battery message. The title and body depend on which
/// protections are on, not on the percentage alone.
public struct BatteryNotice: Equatable, Sendable {
    public let title: String
    public let body: String
    public let critical: Bool

    public init(title: String, body: String, critical: Bool) {
        self.title = title
        self.body = body
        self.critical = critical
    }
}

public enum BatteryNoticeBuilder {
    public static func warning(percent: Int, protect: Bool) -> BatteryNotice {
        let body = protect
            ? "Plug in soon — the Mac will protect itself at 2%."
            : "Plug in soon — automatic sleep protection is off."
        return BatteryNotice(
            title: "Battery at \(percent)%",
            body: body,
            critical: false
        )
    }

    public static func critical(
        percent: Int,
        protect: Bool,
        forceSleep: Bool,
        grace: Bool
    ) -> BatteryNotice {
        let title = "Battery critical — \(percent)%"
        if !protect {
            return BatteryNotice(
                title: title,
                body: "Automatic sleep protection is off. Plug in now.",
                critical: true
            )
        }
        if grace {
            return BatteryNotice(
                title: "Battery critical — 60 seconds",
                body: "Plug in within 60 seconds or the Mac will sleep to protect its data.",
                critical: true
            )
        }
        if forceSleep {
            return BatteryNotice(
                title: "Battery critical — sleeping now",
                body: "The Mac is going to sleep to protect its data.",
                critical: true
            )
        }
        return BatteryNotice(
            title: "Battery critical — restoring sleep",
            body: "Sleep is being restored so macOS can shut down cleanly. Plug in now.",
            critical: true
        )
    }

    public static func powerRestored(inTime: Bool) -> BatteryNotice {
        BatteryNotice(
            title: "Power restored",
            body: inTime
                ? "Charger detected in time — staying awake."
                : "Charger detected — sleep keep-awake continues.",
            critical: false
        )
    }

    public static func graceEnded(forceSleep: Bool) -> BatteryNotice {
        forceSleep
            ? BatteryNotice(
                title: "Battery critical — sleeping now",
                body: "No charger in 60 seconds. The Mac is sleeping to protect its data.",
                critical: true
            )
            : BatteryNotice(
                title: "Battery critical — restoring sleep",
                body: "No charger in 60 seconds. Sleep is being restored.",
                critical: true
            )
    }
}

public protocol SessionNotifying: Sendable {
    func notify(title: String, body: String) async
}

public struct NoopNotifier: SessionNotifying {
    public init() {}
    public func notify(title: String, body: String) async {}
}

@MainActor
public protocol DisplayAsserting: AnyObject {
    func setDisplayAwake(_ awake: Bool, reason: String)
    var isDisplayAwake: Bool { get }
}

/// Replaces the Electron app's `caffeinate -d` child. The assertion belongs to
/// this process and is released explicitly on toggle-off and on quit.
@MainActor
public final class DisplayAssertion: DisplayAsserting {
    private var assertionID: IOPMAssertionID = 0
    private let lock = NSLock()

    public nonisolated init() {}

    public var isDisplayAwake: Bool {
        lock.lock()
        defer { lock.unlock() }
        return assertionID != 0
    }

    public func setDisplayAwake(_ awake: Bool, reason: String) {
        lock.lock()
        defer { lock.unlock() }
        if awake {
            guard assertionID == 0 else { return }
            var id: IOPMAssertionID = 0
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason as CFString,
                &id
            )
            if status == kIOReturnSuccess { assertionID = id }
        } else if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
        }
    }

    deinit {
        if assertionID != 0 { IOPMAssertionRelease(assertionID) }
    }
}
