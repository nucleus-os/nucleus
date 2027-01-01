import BitmeadowAnimation
import BitmeadowGeometry
@testable import RenderModel
import Testing

@testable import BitmeadowUI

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
                following: [.view(scroll.clipView, .scrollOffsetY)])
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

    // MARK: Indeterminate progress

    private func loadingBar() throws -> (ScrollStage, ScrollView, ProgressIndicator) {
        var parts: (ScrollView, ProgressIndicator)!
        let stage = try ScrollStage {
            let scroll = ScrollView()
            scroll.frame = Rect(x: 0, y: 0, width: 200, height: 200)
            let document = View()
            document.frame = Rect(x: 0, y: 0, width: 200, height: 4_000)
            let bar = ProgressIndicator()
            bar.frame = Rect(x: 0, y: 20, width: 100, height: 4)
            bar.isIndeterminate = true
            document.addSubview(bar)
            scroll.documentView = document
            parts = (scroll, bar)
            return scroll
        }
        return (stage, parts.0, parts.1)
    }

    /// Where the bar's segment lies in it, or nil when nothing travels.
    private func segment(_ scene: RenderSnapshot, at time: UInt64) -> Float? {
        let sample = scene.samplingAnimations(at: time) ?? scene
        return sample.tree.layers.values.compactMap {
            $0.presentation.linked[.translationX]
        }.first
    }

    @Test func aLoadingBarMovesWhileTheUIIsBusyAndLetsItSleep() async throws {
        let (stage, _, bar) = try loadingBar()
        let scene = try stage.frame(at: ScrollStage.ms(0))
        // Five seconds without the UI: several rounds, each from out of sight
        // on one side to out of sight on the other.
        var rounds = 0
        var last = try #require(segment(scene, at: ScrollStage.ms(0)))
        for step in 1...312 as ClosedRange<UInt64> {
            let now = try #require(segment(scene, at: ScrollStage.ms(step * 16)))
            #expect(now >= -40 && now <= 100)
            if now < last { rounds += 1 } else { #expect(now - last < 2) }
            last = now
        }
        #expect(rounds == 3 || rounds == 4)
        #expect(try await stage.run(from: 0, to: 1_000) == 0)

        bar.progress = 0.5
        bar.isIndeterminate = false
        let done = try stage.frame(at: ScrollStage.ms(1_016))
        #expect(!done.isAnimating)
        #expect(segment(done, at: ScrollStage.ms(1_100)) == nil)
    }

    @Test func aLoadingBarOutOfViewAsksForNoFrames() throws {
        let (stage, scroll, bar) = try loadingBar()
        #expect(try stage.frame(at: ScrollStage.ms(0)).isAnimating)
        scroll.contentOffset = Point(x: 0, y: 100)
        #expect(try !stage.frame(at: ScrollStage.ms(16)).isAnimating)
        scroll.contentOffset = .zero
        #expect(try stage.frame(at: ScrollStage.ms(32)).isAnimating)
        bar.isHidden = true
        #expect(try !stage.frame(at: ScrollStage.ms(48)).isAnimating)
    }

    @Test func reducedMotionPulsesInsteadOfTravelling() throws {
        let (stage, _, _) = try loadingBar()
        _ = try stage.frame(at: ScrollStage.ms(0))
        stage.uiContext.updateEnvironment(
            stage.uiContext.environment.replacing(reducesMotion: true))
        let scene = try stage.frame(at: ScrollStage.ms(16))
        #expect(segment(scene, at: ScrollStage.ms(100)) == nil)
        let shades = try (0..<150).map {
            try opacity(scene, at: ScrollStage.ms(16 + $0 * 16))
        }
        #expect(shades.min()! >= 0.4 && shades.min()! < 0.45)
        #expect(shades.max()! > 0.95)
        #expect(zip(shades, shades.dropFirst()).allSatisfy { abs($0 - $1) < 0.02 })
    }
}
