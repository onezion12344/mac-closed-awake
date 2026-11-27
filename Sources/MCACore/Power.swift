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
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = ["-g", "batt"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return Self.parseBattery(String(decoding: data, as: UTF8.self))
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
