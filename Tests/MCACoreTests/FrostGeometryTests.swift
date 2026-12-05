import CoreGraphics
import Foundation
import Testing
@testable import MCACore

struct FrostGeometryTests {
    @Test("Only layer-0 windows of the target pids survive")
    func targetFilter() {
        let windows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: 42,
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: ["X": 10, "Y": 20, "Width": 800, "Height": 600],
            ],
            [
                kCGWindowOwnerPID as String: 42,
                kCGWindowLayer as String: 25,
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 800, "Height": 600],
            ],
            [
                kCGWindowOwnerPID as String: 99,
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 800, "Height": 600],
            ],
            [
                kCGWindowOwnerPID as String: 42,
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 20, "Height": 20],
            ],
        ]

        let targets = FrostGeometry.targets(from: windows, pids: [42])

        #expect(targets.count == 1)
        #expect(targets.first?.ownerPID == 42)
        #expect(targets.first?.frame == CGRect(x: 10, y: 20, width: 800, height: 600))
    }

    @Test("CG top-left coordinates flip to AppKit bottom-left")
    func coordinateFlip() {
        let cg = CGRect(x: 100, y: 37, width: 800, height: 600)
        let appKit = FrostGeometry.appKitFrame(cg, primaryHeight: 1000)
        #expect(appKit == CGRect(x: 100, y: 363, width: 800, height: 600))
    }

    @Test("The pill sits at the bottom of the visible region")
    func pillClamp() {
        let target = CGRect(x: 0, y: 900, width: 300, height: 100)
        let pill = FrostGeometry.pillFrame(
            for: target,
            size: CGSize(width: 138, height: 34),
            visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 1000)
        )

        #expect(pill.minX >= 8)
        #expect(pill.maxX <= 992)
        #expect(pill.maxY <= 992)
        #expect(pill.minY == 914)
    }

    @Test("A background window is clipped to the part not covered by the front app")
    func visibleRegionsClip() {
        let targetFrame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = FrostTargetWindow(ownerPID: 42, frame: targetFrame, windowID: 7)
        let front: [String: Any] = [
            kCGWindowNumber as String: 1,
            kCGWindowOwnerPID as String: 99,
            kCGWindowLayer as String: 0,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 400, "Height": 600],
        ]
        let targetInfo: [String: Any] = [
            kCGWindowNumber as String: 7,
            kCGWindowOwnerPID as String: 42,
            kCGWindowLayer as String: 0,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 800, "Height": 600],
        ]

        let regions = FrostGeometry.visibleRegions(target: target, in: [front, targetInfo])
        #expect(regions == [CGRect(x: 400, y: 0, width: 400, height: 600)])
    }

    @Test("A fully covered window has no visible region")
    func visibleRegionsCovered() {
        let target = FrostTargetWindow(
            ownerPID: 42,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            windowID: 7
        )
        let front: [String: Any] = [
            kCGWindowNumber as String: 1,
            kCGWindowOwnerPID as String: 99,
            kCGWindowLayer as String: 0,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 900, "Height": 700],
        ]
        let targetInfo: [String: Any] = [
            kCGWindowNumber as String: 7,
            kCGWindowOwnerPID as String: 42,
            kCGWindowLayer as String: 0,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 800, "Height": 600],
        ]

        #expect(FrostGeometry.visibleRegions(target: target, in: [front, targetInfo]).isEmpty)
    }

    @Test("A panel above the target does not clip it, and a missing target has no region")
    func visibleRegionsIgnoresPanelsAndMissingTargets() {
        let target = FrostTargetWindow(
            ownerPID: 42,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            windowID: 7
        )
        let panel: [String: Any] = [
            kCGWindowNumber as String: 1,
            kCGWindowOwnerPID as String: 99,
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 400, "Height": 600],
        ]
        let targetInfo: [String: Any] = [
            kCGWindowNumber as String: 7,
            kCGWindowOwnerPID as String: 42,
            kCGWindowLayer as String: 0,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 800, "Height": 600],
        ]

        #expect(FrostGeometry.visibleRegions(target: target, in: [panel, targetInfo])
            == [target.frame])
        #expect(FrostGeometry.visibleRegions(target: target, in: [panel]).isEmpty)
    }
}
