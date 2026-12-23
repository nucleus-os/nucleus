import NucleusAnimation
import NucleusGeometry
@testable import RenderModel
import Testing

@testable import NucleusUI

/// Views whose properties follow other views in the renderer.
@MainActor
@Suite struct ViewPropertyLinkTests {
    /// A scrolled document with a title above it that fades as it scrolls.
    private func fadingTitle() throws -> (ScrollStage, View, ScrollView, View) {
        var parts: (View, ScrollView, View)!
        let stage = try ScrollStage {
            let root = View()
            root.frame = Rect(x: 0, y: 0, width: 200, height: 240)
            let scroll = ScrollView()
            scroll.frame = Rect(x: 0, y: 40, width: 200, height: 200)
            let document = View()
            document.frame = Rect(x: 0, y: 0, width: 200, height: 4_000)
            scroll.documentView = document
            let title = View()
            title.frame = Rect(x: 0, y: 0, width: 200, height: 40)
            title.link(
                .opacity, to: .input().interpolated([.init(0, 1), .init(400, 0)]),
                following: [(scroll.clipView, .scrollOffsetY)])
            // The title comes first, and names a layer that is yet to be made.
            root.addSubview(title)
            root.addSubview(scroll)
            parts = (root, scroll, title)
            return root
        }
        return (stage, parts.0, parts.1, parts.2)
    }

    private func opacity(_ scene: RenderSnapshot, at time: UInt64) throws -> Float {
        let sample = scene.samplingAnimations(at: time) ?? scene
        return try #require(
            sample.tree.layers.values.first { $0.presentation.linked[.opacity] != nil }
        ).effectiveOpacity()
    }

    @Test func aTitleFadesWithAScrollWhileTheUIIsBusy() throws {
        let (stage, _, scroll, title) = try fadingTitle()
        let resting = try stage.frame(at: ScrollStage.ms(0))
        #expect(try opacity(resting, at: ScrollStage.ms(0)) == 1)
        scroll.setContentOffset(Point(x: 0, y: 400), animated: true)
        let begun = try stage.frame(at: ScrollStage.ms(16))
        for step in 2...45 as ClosedRange<UInt64> {
            let time = ScrollStage.ms(step * 16)
            let expected = 1 - (try stage.offset(begun, at: time)) / 400
            #expect(abs(try opacity(begun, at: time) - expected) < 0.001)
        }
        #expect(try opacity(begun, at: ScrollStage.ms(720)) == 0)
        #expect(title.alphaValue == 1)
    }

    @Test func aLinkOutlastsTheFollowersAnimations() async throws {
        let (stage, _, scroll, title) = try fadingTitle()
        _ = try stage.frame(at: ScrollStage.ms(0))
        title.animate(
            .cornerRadius, from: 0, to: 4, timing: AnimationTiming(duration: 0.05))
        _ = try await stage.run(from: 0, to: 200)
        scroll.contentOffset = Point(x: 0, y: 100)
        let scene = try stage.frame(at: ScrollStage.ms(216))
        #expect(try opacity(scene, at: ScrollStage.ms(216)) == 0.75)
    }

    @Test func aFollowerFindsAViewThatComesBack() throws {
        let (stage, root, scroll, title) = try fadingTitle()
        _ = try stage.frame(at: ScrollStage.ms(0))
        scroll.contentOffset = Point(x: 0, y: 200)
        scroll.removeFromSuperview()
        let without = try stage.frame(at: ScrollStage.ms(16))
        #expect(
            without.tree.layers.values.allSatisfy { $0.presentation.linked[.opacity] == nil })
        root.addSubview(scroll)
        let back = try stage.frame(at: ScrollStage.ms(32))
        #expect(try opacity(back, at: ScrollStage.ms(32)) == 0.5)
        title.unlink(.opacity)
        let unlinked = try stage.frame(at: ScrollStage.ms(48))
        #expect(
            unlinked.tree.layers.values.allSatisfy { $0.presentation.linked[.opacity] == nil })
    }
}
