import Testing
@testable import MCACore

@Suite("Dashboard zoom")
struct DashboardZoomTests {
    private let minimum = ViewportSize(width: 640, height: 600)
    private let maximum = ViewportSize(width: 1600, height: 1200)

    @Test("Zoom out removes ten percent")
    func zoomsOut() {
        let result = DashboardZoom.scaled(
            ViewportSize(width: 1000, height: 800),
            by: DashboardZoom.out,
            minimum: minimum,
            maximum: maximum
        )
        #expect(result == ViewportSize(width: 900, height: 720))
    }

    @Test("Zoom in restores the previous size")
    func zoomRoundTrip() {
        let result = DashboardZoom.scaled(
            ViewportSize(width: 900, height: 720),
            by: DashboardZoom.in,
            minimum: minimum,
            maximum: maximum
        )
        #expect(result == ViewportSize(width: 1000, height: 800))
    }

    @Test("Zoom out never goes below the window minimum")
    func clampsToMinimum() {
        let result = DashboardZoom.scaled(
            ViewportSize(width: 700, height: 640),
            by: DashboardZoom.out,
            minimum: minimum,
            maximum: maximum
        )
        #expect(result == minimum)
    }

    @Test("Ctrl and the minus key request zoom out")
    func minusShortcut() {
        #expect(
            DashboardZoom.command(keyCode: 27, control: true, option: false) == .shrink
        )
        #expect(
            DashboardZoom.command(keyCode: 78, control: true, option: false) == .shrink
        )
    }

    @Test("Ctrl and the equal key request zoom in")
    func equalShortcut() {
        #expect(
            DashboardZoom.command(keyCode: 24, control: true, option: false) == .grow
        )
        #expect(
            DashboardZoom.command(keyCode: 69, control: true, option: false) == .grow
        )
    }

    @Test("Another modifier or an unrelated key is left to the app")
    func ignoresOtherInput() {
        #expect(DashboardZoom.command(keyCode: 27, control: false, option: false) == nil)
        #expect(DashboardZoom.command(keyCode: 27, control: true, option: true) == nil)
        #expect(DashboardZoom.command(keyCode: 12, control: true, option: false) == nil)
    }

    @Test("Zoom in never exceeds the visible screen")
    func clampsToMaximum() {
        let result = DashboardZoom.scaled(
            ViewportSize(width: 1500, height: 1150),
            by: DashboardZoom.in,
            minimum: minimum,
            maximum: maximum
        )
        #expect(result == maximum)
    }
}
