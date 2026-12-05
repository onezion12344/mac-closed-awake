import CoreGraphics
import Foundation

/// One window of a frozen app, in CG screen coordinates.
public struct FrostTargetWindow: Equatable, Sendable {
    public let ownerPID: Int32
    public let frame: CGRect
    /// The CGWindowID, used to find the window's place in the on-screen
    /// z-order so the ice can be clipped to the part that is actually visible.
    public let windowID: Int

    public init(ownerPID: Int32, frame: CGRect, windowID: Int = 0) {
        self.ownerPID = ownerPID
        self.frame = frame
        self.windowID = windowID
    }
}

/// Pure geometry for the frost overlay: which windows to cover, which parts
/// are visible, and where the AppKit window and the Unfreeze pill go. Kept out
/// of the AppKit file so it can be tested without a window server connection.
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
            let windowID = (info[kCGWindowNumber as String] as? NSNumber)?.intValue ?? 0
            result.append(FrostTargetWindow(
                ownerPID: pidNumber.int32Value,
                frame: frame,
                windowID: windowID
            ))
        }
        return result
    }

    /// The part of a target window that is not covered by a layer-0 window in
    /// front of it. `windows` must be the front-to-back list from
    /// `CGWindowListCopyWindowInfo`. A target that is not in the list at all —
    /// another Space, minimised, closed — has no visible part.
    public static func visibleRegions(
        target: FrostTargetWindow,
        in windows: [[String: Any]]
    ) -> [CGRect] {
        guard let index = index(of: target, in: windows) else { return [] }
        var regions = [target.frame]
        for info in windows[..<index] where isCover(info) {
            guard let cover = frame(of: info) else { continue }
            regions = subtracting(cover, from: regions)
            if regions.isEmpty { break }
        }
        return regions
    }

    /// CGWindowList uses a top-left origin with y growing down; AppKit window
    /// frames use a bottom-left origin with y growing up. Both share the
    /// primary display's origin, so one flip by the primary height is enough
    /// on every display.
    public static func appKitFrame(_ cg: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: cg.minX, y: primaryHeight - cg.maxY, width: cg.width, height: cg.height)
    }

    /// Bottom-centre of the visible region, clamped into the screen so the
    /// only way out never lands off-screen.
    public static func pillFrame(for target: CGRect, size: CGSize, visibleFrame: CGRect?) -> CGRect {
        var x = target.midX - size.width / 2
        var y = target.minY + 14
        if let visibleFrame {
            x = min(max(x, visibleFrame.minX + 8), visibleFrame.maxX - size.width - 8)
            y = min(max(y, visibleFrame.minY + 8), visibleFrame.maxY - size.height - 8)
        }
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    // MARK: - Z-order helpers

    private static func index(of target: FrostTargetWindow, in windows: [[String: Any]]) -> Int? {
        if target.windowID != 0 {
            return windows.firstIndex {
                ($0[kCGWindowNumber as String] as? NSNumber)?.intValue == target.windowID
            }
        }
        // Tests and old records may not carry a window id; owner + frame is
        // unambiguous enough for a fallback.
        return windows.firstIndex { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? NSNumber,
                  pid.int32Value == target.ownerPID,
                  let candidate = frame(of: info)
            else { return false }
            return candidate == target.frame
        }
    }

    private static func isCover(_ info: [String: Any]) -> Bool {
        guard let layer = info[kCGWindowLayer as String] as? NSNumber,
              layer.intValue == 0,
              let alpha = info[kCGWindowAlpha as String] as? NSNumber,
              alpha.doubleValue > 0.01
        else { return false }
        return true
    }

    private static func frame(of info: [String: Any]) -> CGRect? {
        guard let bounds = info[kCGWindowBounds as String] as? [String: Any] else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }

    /// Subtract one rectangle from a list of regions, returning the pieces
    /// left. The four strips are disjoint: left and right use the full height,
    /// top and bottom only the cover's x-range.
    private static func subtracting(_ cover: CGRect, from regions: [CGRect]) -> [CGRect] {
        var result: [CGRect] = []
        for region in regions {
            let hit = region.intersection(cover)
            if hit.isNull || hit.isEmpty {
                result.append(region)
                continue
            }
            if hit.minX > region.minX {
                result.append(CGRect(
                    x: region.minX,
                    y: region.minY,
                    width: hit.minX - region.minX,
                    height: region.height
                ))
            }
            if hit.maxX < region.maxX {
                result.append(CGRect(
                    x: hit.maxX,
                    y: region.minY,
                    width: region.maxX - hit.maxX,
                    height: region.height
                ))
            }
            if hit.minY > region.minY {
                result.append(CGRect(
                    x: hit.minX,
                    y: region.minY,
                    width: hit.width,
                    height: hit.minY - region.minY
                ))
            }
            if hit.maxY < region.maxY {
                result.append(CGRect(
                    x: hit.minX,
                    y: hit.maxY,
                    width: hit.width,
                    height: region.maxY - hit.maxY
                ))
            }
        }
        return result.filter { $0.width > 0.5 && $0.height > 0.5 }
    }
}
