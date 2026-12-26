import Testing

@testable import WindowClientRender

@Suite struct OutputRevisionsTests {
    @Test func opaqueDestinationFollowsLogicalSizeAtFractionalScale() {
        var surface = SurfaceConfiguration(
            width: 2400, height: 1350, logicalWidth: 1920, logicalHeight: 1080,
            scale: 1.25, tranches: [])
        #expect(surface.logicalDestination?.width == 1920)
        #expect(surface.logicalDestination?.height == 1080)
        surface.logicalWidth = 1919.5
        #expect(surface.logicalDestination == nil)
    }

    @Test func windowsThatNeverRestDoNotHoldARevisionBack() {
        var revisions = OutputRevisions()
        revisions.submit(1, to: 10)
        revisions.submit(1, to: 20)
        #expect(revisions.finish(10, committed: true) == 1)
        #expect(revisions.awaits(1), "the other window has yet to show it")
        // The first moves on by itself before the second has landed.
        revisions.submit(1, to: 10)
        #expect(revisions.finish(20, committed: true) == 1)
        #expect(!revisions.awaits(1))
        #expect(revisions.awaits(2))
    }

    @Test func aFrameThatNeverLandedShowsNothing() {
        var revisions = OutputRevisions()
        revisions.submit(3, to: 10)
        #expect(revisions.finish(10, committed: false) == 3)
        revisions.submit(3, to: 10)
        #expect(revisions.awaits(3))
        revisions.remove(10)
        #expect(!revisions.awaits(3))
        #expect(revisions.finish(10, committed: true) == nil)
    }
}
