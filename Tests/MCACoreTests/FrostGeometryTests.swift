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

    @Test("The unlock pill stays inside the visible frame")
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
    }
}
