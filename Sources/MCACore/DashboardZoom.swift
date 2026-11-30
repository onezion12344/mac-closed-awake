import Foundation

public struct ViewportSize: Equatable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public enum DashboardZoomCommand: Equatable, Sendable {
    case shrink
    case grow
}

public enum DashboardZoom {
    public static let out = 0.9
    public static let `in` = 1 / 0.9

    public static func command(
        keyCode: UInt16,
        control: Bool,
        option: Bool
    ) -> DashboardZoomCommand? {
        guard control, !option else { return nil }
        switch keyCode {
        case 27, 78: return .shrink
        case 24, 69: return .grow
        default: return nil
        }
    }

    public static func scaled(
        _ size: ViewportSize,
        by factor: Double,
        minimum: ViewportSize,
        maximum: ViewportSize
    ) -> ViewportSize {
        ViewportSize(
            width: min(max((size.width * factor).rounded(), minimum.width), maximum.width),
            height: min(max((size.height * factor).rounded(), minimum.height), maximum.height)
        )
    }
}
