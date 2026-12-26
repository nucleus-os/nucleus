@testable import FramePlanning
import Glibc
import CompositorWindowScene
import Layers
import RenderHost
import RenderModel
import NucleusPresentation
import NucleusWindowing
import Testing

// A window motion is one animation: the scene author springs the root's frame
// once, the retained store evaluates it at whatever target a frame names, and
// the presentation walk resolves every other layer from the root's presented
// bounds. These run the author against the real store behind
// `RenderCommitSink`, the path the compositor's renderer reads, and read what
// a frame draws.

@MainActor
@Suite struct WindowSceneMotionTests {
    private static let spring = WindowSpring(mass: 1, stiffness: 676, damping: 52)
    private static let surfaceID: UInt64 = 70

    private struct Fixture {
        let store: RetainedTreeStore
        let author: WindowSceneAuthor
        let root: UInt64
        let backing: UInt64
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
        try author.setContent(
            surfaceID: Self.surfaceID, content: .external(ClientSurfaceContent(handle: 42)))
        store.markPresented()
        let scene = try #require(author.scene(for: Self.surfaceID))
        return Fixture(
            store: store, author: author, root: scene.rootLayer.rawValue,
            backing: try #require(scene.backingLayer).rawValue)
    }

    private struct Rect: CustomStringConvertible {
        var x: Double, y: Double, w: Double, h: Double
        var description: String { "(\(x), \(y), \(w)×\(h))" }

        func isClose(to other: Rect, within tolerance: Double = 0.02) -> Bool {
            abs(x - other.x) <= tolerance && abs(y - other.y) <= tolerance
                && abs(w - other.w) <= tolerance && abs(h - other.h) <= tolerance
        }
    }

    /// One frame of `store`.
    private func plan(_ store: RetainedTreeStore) -> FramePlan {
        let target = RenderTargetAssembly.make(
            OutputTargetMetadata(
                outputId: 1, logicalRect: GlobalLogicalRect(x: 0, y: 0, width: 4000, height: 3000),
                pixelSize: OutputPixelSize(width: 4000, height: 3000), fractionalScale: 1))
        return PresentationWalk.buildFramePlan(
            tree: store.snapshot(), target: target,
            frame: FrameInfo(outputId: 1, width: 4000, height: 3000, scale: 1))
    }

    /// Where one frame of `store` draws each content layer.
    private func drawn(_ store: RetainedTreeStore) -> [UInt64: Rect] {
        var rects: [UInt64: Rect] = [:]
        for case .textureQuad(let quad) in plan(store).ops {
            rects[quad.layerId] = Rect(
                x: Double(quad.dst.x), y: Double(quad.dst.y), w: Double(quad.dst.w),
                h: Double(quad.dst.h))
        }
        return rects
    }

    /// The root's presented frame.
    private func presentedRoot(_ fixture: Fixture) -> Rect {
        Rect(
            x: Double(presented(fixture.store, fixture.root, .positionX)),
            y: Double(presented(fixture.store, fixture.root, .positionY)),
            w: Double(presented(fixture.store, fixture.root, .boundsWidth)),
            h: Double(presented(fixture.store, fixture.root, .boundsHeight)))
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

    /// What covers a fullscreen window must not give it a window's edges.
    @Test func aFullscreenWindowHasTheScreensEdges() throws {
        let frame = GeometryRect(x: 0, y: 0, width: 4000, height: 3000)
        let fixture = try fixture(frame: frame)
        let viewport = try #require(
            fixture.author.scene(for: Self.surfaceID)?.contentLayer.rawValue)
        /// Whether the window casts a shadow, and whether it rounds a corner.
        func edges() -> (shadow: Bool, rounds: Bool) {
            let radii = fixture.store.tree.layers[viewport]?.model.properties.clip?.radii
            return (
                plan(fixture.store).ops.contains {
                    if case .shadowQuad = $0 { true } else { false }
                }, radii.map { max($0.0, $0.1, $0.2, $0.3) > 0 } ?? false
            )
        }
        #expect(edges() == (true, true))
        for isFullscreen in [true, false] {
            try fixture.author.applyLayout(
                surfaceID: Self.surfaceID, frame: frame, backingFrame: frame,
                edges: isFullscreen ? .screen : .window)
            #expect(edges() == (!isFullscreen, !isFullscreen))
        }
    }

    @Test func screenEdgesPreserveOnlyDeclaredOpaqueCoverage() throws {
        let frame = GeometryRect(x: 0, y: 0, width: 4000, height: 3000)
        let fixture = try fixture(frame: frame)
        try fixture.author.applyLayout(
            surfaceID: Self.surfaceID, frame: frame, backingFrame: frame, edges: .screen)
        for opaque in [true, false] {
            try fixture.author.setContent(
                surfaceID: Self.surfaceID, content: .external(ClientSurfaceContent(handle: 42)),
                contentSample: Layers.ContentSample(
                    srcWidth: 4000, srcHeight: 3000, logicalWidth: 4000, logicalHeight: 3000,
                    opaqueFullSurface: opaque))
            let ops = plan(fixture.store).ops
            try #require(ops.count == 1)
            guard case .textureQuad(let quad) = ops[0] else {
                Issue.record("Expected the background texture alone")
                return
            }
            #expect(quad.maskRRect == nil)
            #expect(quad.opaqueRect == (opaque ? quad.dst : nil))
        }
    }

    @Test func fullscreenStartsAtTheOldContentBelowTheTitlebar() throws {
        let start = GeometryRect(x: 300, y: 200, width: 400, height: 328)
        let fixture = try fixture(frame: start)
        try fixture.author.applyLayout(
            surfaceID: Self.surfaceID, frame: start,
            backingFrame: GeometryRect(x: 0, y: 0, width: 400, height: 300),
            chromeInsets: WindowEdgeInsets(top: 28))
        try layout(
            fixture.author, GeometryRect(x: 0, y: 0, width: 1000, height: 750),
            transition: .spring(Self.spring))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10))
        let content = try #require(drawn(fixture.store)[fixture.backing])
        #expect(content.isClose(to: Rect(x: 300, y: 228, w: 400, h: 300)))
    }

    @Test func twoOutputsShowTheWindowSpringAtTheirOwnTargets() throws {
        let start = GeometryRect(x: 0, y: 0, width: 400, height: 300)
        let target = GeometryRect(x: 1000, y: 100, width: 800, height: 600)
        let fixture = try fixture(frame: start)
        try layout(fixture.author, target, transition: .spring(Self.spring))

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
            let root = presentedRoot(fixture)
            #expect(abs(root.x - expected(from: 0, to: 1000, elapsed: elapsed)) < 0.01)
            #expect(abs(root.w - expected(from: 400, to: 800, elapsed: elapsed)) < 0.01)
            // The client's content follows the root's presented frame at every
            // target: the renderer resolves it from the one spring.
            let content = drawn(fixture.store)[fixture.backing]
            #expect(
                content?.isClose(to: root) == true, "drew \(String(describing: content)) in \(root)"
            )
        }
        #expect(
            presented(fixture.store, fixture.root, .positionX)
                > Float(expected(from: 0, to: 1000, elapsed: 1 / 144.0)))
    }

    @Test func aMotionEndsOnceItsLastFramePresents() throws {
        let fixture = try fixture(frame: GeometryRect(x: 0, y: 0, width: 400, height: 300))
        try layout(
            fixture.author, GeometryRect(x: 500, y: 0, width: 400, height: 300),
            transition: .spring(Self.spring))
        #expect(fixture.author.isAnimating(surfaceID: Self.surfaceID))
        #expect(
            fixture.author.motionExtent(surfaceID: Self.surfaceID)
                == GeometryRect(x: 0, y: 0, width: 900, height: 300))

        fixture.store.evaluateAnimations(atPresentationNs: ns(10))
        fixture.store.markPresented()
        #expect(fixture.author.isAnimating(surfaceID: Self.surfaceID))
        fixture.store.evaluateAnimations(atPresentationNs: ns(12))
        fixture.store.markPresented()
        #expect(!fixture.author.isAnimating(surfaceID: Self.surfaceID))
        #expect(fixture.author.motionExtent(surfaceID: Self.surfaceID) == nil)
        #expect(presented(fixture.store, fixture.root, .positionX) == 500)
    }

    @Test func aRetargetContinuesFromThePresentedFrameAndSweepsBothMotions() throws {
        let fixture = try fixture(frame: GeometryRect(x: 0, y: 0, width: 400, height: 300))
        try layout(
            fixture.author, GeometryRect(x: 1000, y: 0, width: 400, height: 300),
            transition: .spring(Self.spring))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10.05))
        let before = presented(fixture.store, fixture.root, .positionX)

        try layout(
            fixture.author, GeometryRect(x: 0, y: 500, width: 400, height: 300),
            transition: .spring(Self.spring))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10.05))
        let after = presented(fixture.store, fixture.root, .positionX)
        #expect(abs(after - before) < 0.01, "before \(before) after \(after)")
        // The first motion's completion is superseded; the window still moves.
        fixture.store.markPresented()
        #expect(fixture.author.isAnimating(surfaceID: Self.surfaceID))
        #expect(
            fixture.author.motionExtent(surfaceID: Self.surfaceID)
                == GeometryRect(x: 0, y: 0, width: 1400, height: 800))
    }

    @Test func anImmediateLayoutEndsTheMotionInFlight() throws {
        let fixture = try fixture(frame: GeometryRect(x: 0, y: 0, width: 400, height: 300))
        try layout(
            fixture.author, GeometryRect(x: 1000, y: 0, width: 400, height: 300),
            transition: .spring(Self.spring))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10.05))

        // A direct manipulation snaps the window: the layers show the model now.
        try layout(
            fixture.author, GeometryRect(x: 200, y: 0, width: 400, height: 300),
            transition: .immediate)
        fixture.store.evaluateAnimations(atPresentationNs: ns(10.06))
        #expect(presented(fixture.store, fixture.root, .positionX) == 200)
        fixture.store.markPresented()
        #expect(!fixture.author.isAnimating(surfaceID: Self.surfaceID))
        #expect(!fixture.store.hasActiveAnimations)
    }

    /// A client maximized as it opens has its new frame land while the window
    /// still fades in.
    @Test func aWindowMovedWhileItOpensEndsWhereItMoved() throws {
        let fixture = try fixture(frame: GeometryRect(x: 300, y: 200, width: 400, height: 300))
        try fixture.author.opened(surfaceID: Self.surfaceID, spring: Self.spring)
        fixture.store.evaluateAnimations(atPresentationNs: ns(10))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10.05))
        try layout(
            fixture.author, GeometryRect(x: 0, y: 28, width: 1000, height: 700),
            transition: .immediate)
        fixture.store.evaluateAnimations(atPresentationNs: ns(12))
        fixture.store.markPresented()
        #expect(!fixture.author.isAnimating(surfaceID: Self.surfaceID))
        let content = try #require(drawn(fixture.store)[fixture.backing])
        #expect(content.isClose(to: Rect(x: 0, y: 28, w: 1000, h: 700)), "it shows at \(content)")
    }

    @Test func aDepartingSceneFadesAndShrinksAboutItsCenterThenReportsItsEnd() throws {
        let fixture = try fixture(frame: GeometryRect(x: 0, y: 0, width: 400, height: 300))
        var finished: [UInt64] = []
        let key = try #require(
            try fixture.author.depart(
                surfaceID: Self.surfaceID, spring: Self.spring, onFinish: { finished.append($0) }))
        #expect(fixture.author.scene(for: Self.surfaceID) == nil)
        #expect(fixture.author.scene(for: key) != nil)
        #expect(
            scalar(fixture.store.modelValue(layerID: fixture.root, keyPath: .opacity)) == 0)

        fixture.store.evaluateAnimations(atPresentationNs: ns(10))
        fixture.store.evaluateAnimations(atPresentationNs: ns(10.05))
        let opacity = Double(presented(fixture.store, fixture.root, .opacity))
        #expect(abs(opacity - expected(from: 1, to: 0, elapsed: 0.05)) < 0.001)
        let (sx, _) = presentedScale(fixture.store, fixture.root)
        #expect(abs(Double(sx) - expected(from: 1, to: 0.95, elapsed: 0.05)) < 0.001)
        // Scaling about the center keeps the scaled frame centered.
        let content = try #require(drawn(fixture.store)[fixture.backing])
        #expect(abs(content.x - 200 * (1 - Double(sx))) < 0.01)

        fixture.store.evaluateAnimations(atPresentationNs: ns(12))
        fixture.store.markPresented()
        #expect(finished == [key])
        #expect(presented(fixture.store, fixture.root, .opacity) == 0)
    }

    /// The x and y scale of a layer's presented transform.
    private func presentedScale(_ store: RetainedTreeStore, _ layer: UInt64) -> (Float, Float) {
        guard case .transform(let m) = store.presentationValue(layerID: layer, keyPath: .transform)
        else { return (.nan, .nan) }
        return (m.c0.x, m.c1.y)
    }

    /// A snapshot copies the client's buffer as it stores it, so it needs the
    /// same crop and turn to show the same picture.
    @Test func aSnapshotShowsTheBufferAsTheWindowDid() throws {
        let fixture = try fixture(frame: GeometryRect(x: 0, y: 0, width: 400, height: 300))
        try fixture.author.setContent(
            surfaceID: Self.surfaceID, content: .external(ClientSurfaceContent(handle: 42)),
            contentSample: ContentSample(
                srcX: 10, srcY: 20, srcWidth: 300, srcHeight: 400, transform: .quarter,
                logicalWidth: 400, logicalHeight: 300))
        try fixture.author.beginContentCrossfade(surfaceID: Self.surfaceID, snapshotHandle: 1)
        let quads = plan(fixture.store).ops.compactMap { op -> TextureQuad? in
            if case .textureQuad(let quad) = op { quad } else { nil }
        }
        #expect(quads.map(\.role) == [.content, .snapshot])
        for quad in quads {
            #expect(quad.src == PlanRect(x: 10, y: 20, w: 300, h: 400))
            #expect(quad.transform == .quarter)
        }
    }

    @Test func aTileScalesTheNewBufferIntoTheFrameAndTheSnapshotFromItsCapture() throws {
        let fixture = try fixture(frame: GeometryRect(x: 0, y: 0, width: 400, height: 300))
        try fixture.author.beginContentCrossfade(surfaceID: Self.surfaceID, snapshotHandle: 1)
        let scene = try #require(fixture.author.scene(for: Self.surfaceID))
        let snapshot = try #require(scene.snapshotContentLayer).rawValue

        // The client's buffer for the new size has landed, smaller than the
        // frame and offset in it, as a client with size increments commits;
        // the motion starts.
        try fixture.author.applyLayout(
            surfaceID: Self.surfaceID, frame: GeometryRect(x: 0, y: 0, width: 800, height: 600),
            backingFrame: GeometryRect(x: 20, y: 10, width: 760, height: 580),
            transition: .spring(Self.spring))

        var frames = 0
        var t = 10.0
        while t <= 12 {
            fixture.store.evaluateAnimations(atPresentationNs: ns(t))
            let root = presentedRoot(fixture)
            let drawn = drawn(fixture.store)
            // The new buffer scales with the eased frame, its offset along,
            // and rests unscaled where the client placed it.
            let scale = (x: root.w / 800, y: root.h / 600)
            let buffer = Rect(
                x: root.x + 20 * scale.x, y: root.y + 10 * scale.y, w: 760 * scale.x,
                h: 580 * scale.y)
            #expect(
                drawn[fixture.backing]?.isClose(to: buffer) == true,
                "at \(t): buffer drew \(String(describing: drawn[fixture.backing])), expected \(buffer)"
            )
            // The snapshot, taken at 400×300, covers exactly the eased frame.
            #expect(
                drawn[snapshot]?.isClose(to: root) == true,
                "at \(t): snapshot drew \(String(describing: drawn[snapshot])) in \(root)")
            if fixture.store.hasActiveAnimations { frames += 1 }
            t += 1.0 / 120
        }
        #expect(frames > 20, "the frame sprang over \(frames) frames")
        #expect(!fixture.store.hasActiveAnimations)
    }
}
