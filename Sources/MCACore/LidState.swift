import Foundation
import IOKit

/// The lid (Hall-effect) state from `IOPMrootDomain`. This is the difference
/// between "the Mac is in a bag" and "the Mac is on a desk": Backpack Mode
/// should not pause apps just because the room is warm.
public protocol LidStateReading: Sendable {
    /// True when the lid is closed, nil when the property is unavailable.
    func isClosed() -> Bool?
}

public struct IOPMLidState: LidStateReading {
    public init() {}

    public func isClosed() -> Bool? {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("IOPMrootDomain")
        )
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        guard let property = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else { return nil }

        if let number = property as? NSNumber { return number.boolValue }
        return property as? Bool
    }
}

/// A deterministic lid for tests and for a Mac where the property is missing.
public struct FixedLidState: LidStateReading {
    public let value: Bool?
    public init(_ value: Bool?) { self.value = value }
    public func isClosed() -> Bool? { value }
}
