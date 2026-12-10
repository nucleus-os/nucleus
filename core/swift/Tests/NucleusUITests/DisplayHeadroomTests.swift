import NucleusUI
import NucleusUITestSupport
import Testing

/// A scene's display headroom: what the host reports, held in range, and
/// announced once per change.
@MainActor
@Suite(.uiContext) struct DisplayHeadroomTests {
    @Test func headroomIsNeverBelowStandardWhite() {
        let dim = DisplayHeadroom(current: 0.5, potential: 0.25)
        #expect(dim == .standard)
        let inverted = DisplayHeadroom(current: 3, potential: 2)
        #expect(inverted.current == 3 && inverted.potential == 3)
        let invalid = DisplayHeadroom(current: .nan, potential: .infinity)
        #expect(invalid == .standard)
    }

    @Test func aSceneAnnouncesEachHeadroomChangeOnce() {
        let scene = WindowScene(inMemoryWindows: [])
        #expect(scene.displayHeadroom == .standard)
        var announced: [DisplayHeadroom] = []
        scene.onDisplayHeadroomChange = { announced.append($0) }

        let bright = DisplayHeadroom(current: 2, potential: 8)
        scene.displayHeadroom = bright
        scene.displayHeadroom = bright
        scene.displayHeadroom = .standard
        #expect(announced == [bright, .standard])
    }
}
