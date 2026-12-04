import CoreGraphics
import Foundation

/// One on-screen window of a frozen app, in CG screen coordinates.
public struct FrostTargetWindow: Equatable, Sendable {
    public let ownerPID: Int32
    public let frame: CGRect

    public init(ownerPID: Int32, frame: CGRect) {
        self.ownerPID = ownerPID
        self.frame = frame
    }
}

/// Pure geometry for the frost overlay: which windows to cover and where the
/// AppKit window and unlock pill go. Kept out of the AppKit file so it can be
/// tested without creating a window server connection.
public enum FrostGeometry {
    /// Layer 0 is a normal app window; the menu bar, Dock, panels and tooltips
    /// live at other layers. The size floor drops zero-alpha shadows and tiny
    /// utility windows that would look like ice specks.
    public static func targets(
        from windows: [[String: Any]],
        pids: Set<Int32>,
        minWidth: CGFloat = 120,
        minHeight: CGFloat = 80
    ) -> [FrostTargetWindow] {
        var result: [FrostTargetWindow] = []
        for info in windows {
            guard let pidNumber = info[kCGWindowOwnerPID as String] as? NSNumber,
                  pids.contains(pidNumber.int32Value),
                  let layerNumber = info[kCGWindowLayer as String] as? NSNumber,
                  layerNumber.intValue == 0,
                  let alphaNumber = info[kCGWindowAlpha as String] as? NSNumber,
                  alphaNumber.doubleValue > 0.01,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width >= minWidth,
                  frame.height >= minHeight
            else { continue }
            result.append(FrostTargetWindow(ownerPID: pidNumber.int32Value, frame: frame))
        }
        return result
    }

    /// CGWindowList uses a top-left origin with y growing down; AppKit window
    /// frames use a bottom-left origin with y growing up. Both share the
    /// primary display's origin, so one flip by the primary height is enough
    /// on every display.
    public static func appKitFrame(_ cg: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: cg.minX, y: primaryHeight - cg.maxY, width: cg.width, height: cg.height)
    }

    /// Top-centre of the frozen window, clamped into the visible frame so the
    /// only way out never lands off-screen.
    public static func pillFrame(for target: CGRect, size: CGSize, visibleFrame: CGRect?) -> CGRect {
        var x = target.midX - size.width / 2
        var y = target.maxY - size.height - 14
        if let visibleFrame {
            x = min(max(x, visibleFrame.minX + 8), visibleFrame.maxX - size.width - 8)
            y = min(max(y, visibleFrame.minY + 8), visibleFrame.maxY - size.height - 8)
        }
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}
