import Glibc
import NucleusCompositorWindowScene
import NucleusLayers
import NucleusRenderHost
import NucleusRenderModel
import Testing

// A window motion is layer animation: the scene author authors the model layout
// once with springs, and the retained store evaluates them at whatever target a
// frame names. These run the author against the real store behind
// `RenderCommitSink`, the path the compositor's renderer reads.

@MainActor
@Suite struct WindowSceneMotionTests {
    private static let spring = WindowSpring(mass: 1, stiffness: 676, damping: 52)
    private static let surfaceID: UInt64 = 70

    private struct Fixture {
        let store: RetainedTreeStore
        let author: WindowSceneAuthor
        let root: UInt64
        let content: UInt64
    }

    private func fixture(frame: GeometryRect) throws -> Fixture {
        let resourceHost = SwiftResourceHost()
        let store = RetainedTreeStore(resourceHost: resourceHost)
        let runtimeHost = LayerRuntimeHost.inMemory()
        let author = WindowSceneAuthor(commitSinkFactory: {
            RenderCommitSink(store: store, resourceHost: resourceHost, runtimeHost: runtimeHost)
        })
        _ = try author.surfaceAttached(surfaceID: Self.surfaceID, frame: frame)
        try author.setWindowOrder([Self.surfaceID])
        try layout(author, frame, transition: .immediate)
        store.markPresented()
        let scene = try #require(author.scene(for: Self.surfaceID))
        return Fixture(
            store: store, author: author, root: scene.rootLayer.rawValue,
            content: scene.contentLayer.rawValue)
    }

    private func layout(
        _ author: WindowSceneAuthor, _ frame: GeometryRect,
        transition: WindowLayoutTransition
    ) throws {
        try author.applyLayout(
            surfaceID: Self.surfaceID, frame: frame,
            backingFrame: GeometryRect(x: 0, y: 0, width: frame.width, height: frame.height),
            transition: transition)
    }

    private func presented(
        _ store: RetainedTreeStore, _ layer: UInt64, _ keyPath: RenderAnimationKeyPath
    ) -> Float {
        scalar(store.presentationValue(layerID: layer, keyPath: keyPath))
    }

    private func scalar(_ value: AnimationValue?) -> Float {
        guard case .scalar(let scalar) = value else { return .nan }
        return scalar
    }

    /// The critically damped tiling spring from rest, in closed form.
    private func expected(from: Double, to: Double, elapsed: Double) -> Double {
        let omega = 26.0
        return to + (from - to) * (1 + omega * elapsed) * exp(-omega * elapsed)
    }

    private func ns(_ seconds: Double) -> UInt64 { UInt64(seconds * 1_000_000_000) }

    @Test func twoOutputsShowTheWindowSpringAtTheirOwnTargets() throws {
        let start = GeometryRect(x: 0, y: 0, width: 400, height: 300)
        let target = GeometryRect(x: 1000, y: 100, width: 800, height: 600)
        let fixture = try fixture(frame: start)
        try layout(fixture.author, target, transition: .spring(Self.spring, onRest: { _ in }))

        // The model is the target at once; only the presentation eases.
        #expect(
            scalar(fixture.store.modelValue(layerID: fixture.root, keyPath: .positionX)) == 1000)

        // The motion begins at the first frame that evaluates it.
        fixture.store.evaluateAnimations(atPresentationNs: ns(10))
        // A 144 Hz output and a 60 Hz output each evaluate at their own next
        // presentation, earliest first, as the compositor renders them.
        for target in [10 + 1 / 144.0, 10 + 1 / 60.0] {
            fixture.store.evaluateAnimations(atPresentationNs: ns(target))
            let elapsed = Double(ns(target) - ns(10)) / 1_000_000_000
            let x = presented(fixture.store, fixture.root, .positionX)
            let width = presented(fixture.store, fixture.root, .boundsWidth)
            let contentWidth = presented(fixture.store, fixture.content, .boundsWidth)
            #expect(abs(Double(x) - expected(from: 0, to: 1000, elapsed: elapsed)) < 0.01)
            #expect(abs(Double(width) - expected(from: 400, to: 800, elapsed: elapsed)) < 0.01)
            // Every window layer is an affine image of the outer frame, so one
            // spring keeps them consistent at every target.
            #expect(abs(contentWidth - width) < 0.01)
        }
        #expect(
            presented(fixture.store, fixture.root, .positionX)
                > Float(expected(from: 0, to: 1000, elapsed: 1 / 144.0)))
    }

    @Test func motionReportsRestOnceItsLastFramePresents() throws {
        let fixture = try fixture(frame: GeometryRect(x: 0, y: 0, width: 400, height: 300))
        var results: [PresentationCompletionResult] = []
        try layout(
            fixture.author, GeometryRect(x: 500, y: 0, width: 400, height: 300),
            transition: .spring(Self.spring, onRest: { results.append($0) }))

        fixture.store.evaluateAnimations(atPresentationNs: ns(10))
        fixture.store.markPresented()
        #expect(results.isEmpty)
        fixture.store.evaluateAnimations(atPresentationNs: ns(12))
        #expect(results.isEmpty)
        fixture.store.markPresented()
        #expect(results == [.completed])
        #expect(presented(fixture.store, fixture.root, .positionX) == 500)
    }

    @Test func aRetargetContinuesFromThePresentedFrameAndSupersedesTheFirst() throws {
        let fixture = try fixture(frame: GeometryRect(x: 0, y: 0, width: 400, height: 300))
        var first: [PresentationCompletionResult] = []
        var second: [PresentationCompletionResult] = []
        try layout(
            fixture.author, GeometryRect(x: 1000, y: 0, width: 400, height: 300),
            transition: .spring(Self.spring, onRest: { first.append($0) }))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10.05))
        let before = presented(fixture.store, fixture.root, .positionX)

        try layout(
            fixture.author, GeometryRect(x: 0, y: 0, width: 400, height: 300),
            transition: .spring(Self.spring, onRest: { second.append($0) }))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10.05))
        let after = presented(fixture.store, fixture.root, .positionX)
        #expect(abs(after - before) < 0.01, "before \(before) after \(after)")
        fixture.store.markPresented()
        #expect(first == [.superseded])
        #expect(second.isEmpty)
    }

    @Test func anImmediateLayoutEndsTheMotionInFlight() throws {
        let fixture = try fixture(frame: GeometryRect(x: 0, y: 0, width: 400, height: 300))
        var results: [PresentationCompletionResult] = []
        try layout(
            fixture.author, GeometryRect(x: 1000, y: 0, width: 400, height: 300),
            transition: .spring(Self.spring, onRest: { results.append($0) }))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10.05))

        // A direct manipulation snaps the window: the layers show the model now.
        try layout(
            fixture.author, GeometryRect(x: 200, y: 0, width: 400, height: 300),
            transition: .immediate)
        fixture.store.evaluateAnimations(atPresentationNs: ns(10.06))
        #expect(presented(fixture.store, fixture.root, .positionX) == 200)
        fixture.store.markPresented()
        #expect(results == [.cancelled])
        #expect(!fixture.store.hasActiveAnimations)
    }

    @Test func aCloseFadesWithSmoothstepAndReportsItsEnd() throws {
        let fixture = try fixture(frame: GeometryRect(x: 0, y: 0, width: 400, height: 300))
        var results: [PresentationCompletionResult] = []
        try fixture.author.fadeOut(
            surfaceID: Self.surfaceID, duration: 0.18, onFinish: { results.append($0) })
        #expect(
            scalar(fixture.store.modelValue(layerID: fixture.root, keyPath: .opacity)) == 0)

        fixture.store.evaluateAnimations(atPresentationNs: ns(10))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10.09))
        // Smoothstep crosses one half at the midpoint.
        #expect(abs(presented(fixture.store, fixture.root, .opacity) - 0.5) < 0.01)
        fixture.store.evaluateAnimations(atPresentationNs: ns(10.2))
        fixture.store.markPresented()
        #expect(results == [.completed])
        #expect(presented(fixture.store, fixture.root, .opacity) == 0)
    }

    /// The x and y scale of a layer's presented transform.
    private func presentedScale(_ store: RetainedTreeStore, _ layer: UInt64) -> (Float, Float) {
        guard case .transform(let m) = store.presentationValue(layerID: layer, keyPath: .transform)
        else { return (.nan, .nan) }
        return (m.m[0], m.m[5])
    }

    @Test func aTileScalesTheNewBufferIntoTheFrameAndTheSnapshotFromItsCapture() throws {
        let fixture = try fixture(frame: GeometryRect(x: 0, y: 0, width: 400, height: 300))
        try fixture.author.beginContentCrossfade(surfaceID: Self.surfaceID, snapshotHandle: 1)
        let scene = try #require(fixture.author.scene(for: Self.surfaceID))
        let backing = try #require(scene.backingLayer).rawValue
        let overlay = try #require(scene.overlaySnapshotLayer).rawValue

        // The client's buffer for the new size has landed, with a 10-point
        // margin around its window geometry; the motion starts.
        try fixture.author.applyLayout(
            surfaceID: Self.surfaceID, frame: GeometryRect(x: 0, y: 0, width: 800, height: 600),
            backingFrame: GeometryRect(x: -10, y: -10, width: 820, height: 620),
            transition: .spring(Self.spring, onRest: { _ in }))

        let begin = 10.0
        for elapsed in [0.0, 0.05, 2.0] {
            fixture.store.evaluateAnimations(atPresentationNs: ns(begin + elapsed))
            let width = expected(from: 400, to: 800, elapsed: elapsed)
            let height = expected(from: 300, to: 600, elapsed: elapsed)
            // The new buffer fills the eased frame, pinned at its corner, and
            // reaches identity at rest.
            let (bx, by) = presentedScale(fixture.store, backing)
            #expect(abs(Double(bx) - width / 800) < 0.001)
            #expect(abs(Double(by) - height / 600) < 0.001)
            #expect(
                abs(Double(presented(fixture.store, backing, .positionX)) + 10 * width / 800)
                    < 0.01)
            // The snapshot starts on exactly the pixels it was taken from.
            let (ox, oy) = presentedScale(fixture.store, overlay)
            #expect(abs(Double(ox) - width / 400) < 0.001)
            #expect(abs(Double(oy) - height / 300) < 0.001)
            #expect(presented(fixture.store, overlay, .boundsWidth) == 400)
        }
    }
}
