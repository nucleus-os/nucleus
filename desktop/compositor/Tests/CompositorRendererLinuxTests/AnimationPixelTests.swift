@testable import FramePlanning
import Glibc
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

// An animated frame renders exactly what a static scene authored at the
// animation's evaluated values renders. The scene is the shape of a window
// motion: a container whose position and bounds spring while its rounded clip
// follows the presented bounds with its radius in points, clipping a client
// surface. Both frames go through the Vulkan Graphite frame driver and are read
// back.
@Suite struct AnimationPixelTests {
    private static let clipRadius: Float = 12
    private static let height: Float = 120
    private static let surface: UInt32 = 5

    private static func clip(width: Float) -> RenderClip {
        RenderClip(
            rect: (0, 0, width, height),
            radii: (clipRadius, clipRadius, clipRadius, clipRadius),
            antiAlias: true, transform: .identity)
    }

    /// A container at (`x`, 40) sized `width` × 120 with a rounded clip, over a
    /// client surface larger than any frame it takes — a window's content
    /// viewport over its backing.
    private static func scene(x: Float, width: Float) -> Transaction {
        var container = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: x, y: 40),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: width, h: height))
        container.clip = clip(width: width)
        var content = LayerCreated(
            nodeId: 2, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 400, h: 400))
        content.initialContent = .external(ClientSurfaceID(raw: surface))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [container, content]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
        ]
        // The surface's committed buffer, as the scene author publishes it.
        var sample = LayerPropertyUpdate(nodeId: 2)
        sample.contentSample = ContentSample(
            sourceSurfaceId: UInt64(surface), srcSize: (16, 16),
            logicalSize: Bounds(w: 400, h: 400), opaqueFullSurface: true)
        transaction.propertyUpdates = [sample]
        return transaction
    }

    /// The critically damped spring the compositor's window motion uses
    /// (mass 1, stiffness 676, damping 52), from rest, in closed form.
    private static func spring(from: Float, to: Float, elapsed: Double) -> Float {
        let omega = 26.0
        let remaining = (1 + omega * elapsed) * exp(-omega * elapsed)
        return to + (from - to) * Float(remaining)
    }

    /// Mark a layer of a still tree as moving, so the renderer draws its
    /// exact geometry as it draws an animated frame's, without aligning it to
    /// the output's pixels.
    private static func markInMotion(_ tree: inout LayerTree, layerID: UInt64) {
        tree.layers[layerID]?.animations = [
            springRecord(99, .positionX, from: 0, to: 0)
        ]
    }

    private static func springRecord(
        _ id: UInt64, _ keyPath: RenderAnimationKeyPath, from: Float, to: Float
    ) -> AnimationRecord {
        AnimationRecord(
            id: AnimationID(raw: id), layerId: 1,
            animation: .spring(
                SpringAnimation(
                    keyPath: keyPath, fromValue: from, toValue: to,
                    mass: 1, stiffness: 676, damping: 52)),
            beginTimePending: true)
    }

    @Test @MainActor
    func gpuHeadless_anAnimatedFrameRendersItsEvaluatedValues() throws {
        // The animated scene: the model is the motion's end, and springs ease
        // position and width there from (0, 80).
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        guard case .success = store.ingest(Self.scene(x: 140, width: 200)) else {
            Issue.record("animated scene setup was rejected")
            return
        }
        store.addAnimation(layerId: 1, Self.springRecord(1, .positionX, from: 0, to: 140))
        store.addAnimation(layerId: 1, Self.springRecord(2, .boundsWidth, from: 80, to: 200))
        let elapsed = 0.06
        store.evaluateAnimations(atPresentationNs: 10_000_000_000)
        store.evaluateAnimations(atPresentationNs: 10_000_000_000 + UInt64(elapsed * 1e9))
        let animated = store.snapshot()

        // The static scene authored at the spring's value for that target.
        let x = Self.spring(from: 0, to: 140, elapsed: elapsed)
        let width = Self.spring(from: 80, to: 200, elapsed: elapsed)
        var still = LayerTree()
        guard case .success = TransactionApplier.apply(Self.scene(x: x, width: width), to: &still)
        else {
            Issue.record("static scene setup was rejected")
            return
        }
        // The motion is mid-flight: it has left the start and not reached the end.
        #expect(x > 10 && x < 130 && width > 90 && width < 190)
        // The still scene's layer is in motion too, so neither frame aligns
        // to the output's pixels: a moving layer draws its exact values.
        Self.markInMotion(&still, layerID: 1)

        let target = RenderTarget(
            outputId: 1,
            logicalRect: LogicalRect(x: 0, y: 0, width: 400, height: 200),
            pixelSize: PixelSize(width: 400, height: 200),
            scale: 1, fractionalScale: 1, overlayUsableArea: UsableArea())

        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "AnimationPixelTests"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context,
                    resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }
            // A solid client surface.
            var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
            for i in 0..<(16 * 16) {
                pixels[i * 4] = 230
                pixels[i * 4 + 1] = 50
                pixels[i * 4 + 3] = 255
            }
            let decoded = nucleus.skia.makeRasterImageRGBA(16, 16, pixels.span)
            let image = unsafe driver.recorder.makeTextureImage(decoded)
            let resolver = TestFrameResourceResolver()
            unsafe resolver.textures[
                PlanTextureReference(
                    role: .content, handle: PlanTextureHandle(raw: UInt64(Self.surface)))] = image

            @MainActor func render(_ tree: LayerTree, serial: UInt64) throws -> [UInt8] {
                let surface = unsafe driver.recorder.makeOffscreenSurface(400, 200, .standard)
                var input = tree
                var publication = RenderPublication()
                let snapshot = publication.publish(&input, revision: serial)
                let request = FrameDriver.FramePlanRequest(
                    snapshot: snapshot, damage: snapshot.damage, target: target,
                    frame: FrameInfo(outputId: 1, frameSerial: serial))
                let result = try unsafe requireValue(
                    driver.renderFrame(
                        driver.planFrame(request, resolver: resolver), scanout: surface,
                        resolver: resolver
                    ) { recording, _ in
                        unsafe context.submitAsync(recording, serial)
                    },
                    "frame \(serial) failed")
                #expect(result.submitted)
                let completed = unsafe waitForGraphiteSerial(context: context, serial: serial)
                try requireTrue(completed, "frame \(serial) did not complete")
                return try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "frame \(serial) readback failed")
            }

            let animatedPixels = try render(animated, serial: 1)
            let stillPixels = try render(still, serial: 2)
            #expect(animatedPixels.count == stillPixels.count)
            let differing = zip(animatedPixels, stillPixels).filter { abs(Int($0) - Int($1)) > 1 }
            #expect(differing.isEmpty, "\(differing.count) channels differ")
            // The frame drew the clipped surface, not an empty target.
            let row = 100 * 400 * 4
            let inside = Int(x + width / 2) * 4
            #expect(animatedPixels[row + inside] > 200)
            // The rounded clip cuts the corner; a 12 px radius leaves (2, 2)
            // inside the corner outside the clip.
            let corner = ((40 + 2) * 400 + Int(x.rounded(.up)) + 2) * 4
            let edge = ((40 + 60) * 400 + Int(x.rounded(.up)) + 2) * 4
            #expect(
                animatedPixels[corner] < 40 && animatedPixels[edge] > 200,
                "corner \(animatedPixels[corner]) edge \(animatedPixels[edge])")
        }
    }

    /// A window whose root alone springs: a content viewport that autoresizes
    /// inside chrome insets and clips with rounded corners, a client buffer
    /// of another size that scales to the viewport, and a titlebar that
    /// autoresizes along the top. Every child is authored against the root's
    /// model frame.
    private static func window(_ frame: (x: Float, w: Float), resolved: Bool) -> Transaction {
        let rootHeight: Float = 160
        let viewport = (w: frame.w - 8, h: rootHeight - 28)
        var root = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: frame.x, y: 20),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: frame.w, h: rootHeight))
        root.clip = nil
        var content = LayerCreated(
            nodeId: 2, kind: .container, position: Point2D(x: 4, y: 24),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: viewport.w, h: viewport.h))
        content.clip = RenderClip(
            rect: (0, 0, viewport.w, viewport.h),
            radii: (clipRadius, clipRadius, clipRadius, clipRadius),
            antiAlias: true, transform: .identity)
        // The still scene draws the buffer at the viewport's size; the
        // animated one keeps the client's 300 × 200 and scales it.
        let buffer = resolved ? Bounds(w: viewport.w, h: viewport.h) : Bounds(w: 300, h: 200)
        var backing = LayerCreated(
            nodeId: 3, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: buffer)
        backing.initialContent = .external(ClientSurfaceID(raw: surface))
        var titlebar = LayerCreated(
            nodeId: 4, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: frame.w, h: 24))
        titlebar.initialContent = .external(ClientSurfaceID(raw: titlebarSurface))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [root, content, backing, titlebar]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
            LayerInserted(nodeId: 3, parentId: 2, index: 0),
            LayerInserted(nodeId: 4, parentId: 1, index: 1),
        ]
        var sample = LayerPropertyUpdate(nodeId: 3)
        sample.contentSample = ContentSample(
            sourceSurfaceId: UInt64(surface), srcSize: (16, 16), logicalSize: buffer,
            opaqueFullSurface: true)
        var titlebarSample = LayerPropertyUpdate(nodeId: 4)
        titlebarSample.contentSample = ContentSample(
            sourceSurfaceId: UInt64(titlebarSurface), srcSize: (16, 16),
            logicalSize: Bounds(w: frame.w, h: 24), opaqueFullSurface: true)
        transaction.propertyUpdates = [sample, titlebarSample]
        if !resolved {
            var viewportResizing = LayerPropertyUpdate(nodeId: 2)
            viewportResizing.resizing = .autoresizing([.flexibleWidth, .flexibleHeight])
            var bufferResizing = LayerPropertyUpdate(nodeId: 3)
            bufferResizing.resizing = .scalesToFill
            var titlebarResizing = LayerPropertyUpdate(nodeId: 4)
            titlebarResizing.resizing = .autoresizing(.flexibleWidth)
            transaction.propertyUpdates += [viewportResizing, bufferResizing, titlebarResizing]
        }
        return transaction
    }

    private static let titlebarSurface: UInt32 = 6

    @Test @MainActor
    func gpuHeadless_aWindowWhoseRootAloneSpringsMatchesItsResolvedStillScene() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        guard case .success = store.ingest(Self.window((x: 140, w: 240), resolved: false)) else {
            Issue.record("animated window setup was rejected")
            return
        }
        store.addAnimation(
            layerId: 1,
            AnimationRecord(
                id: AnimationID(raw: 1), layerId: 1,
                animation: .springFrame(
                    SpringFrameAnimation(
                        keyPath: .frame,
                        fromValue: Frame(left: 0, top: 20, right: 120, bottom: 180),
                        toValue: Frame(left: 140, top: 20, right: 380, bottom: 180),
                        mass: 1, stiffness: 676, damping: 52)),
                beginTimePending: true))
        store.evaluateAnimations(atPresentationNs: 10_000_000_000)
        store.evaluateAnimations(atPresentationNs: 10_060_000_000)
        let animated = store.snapshot()
        guard case .frame(let presented) = store.presentationValue(layerID: 1, keyPath: .frame)
        else {
            Issue.record("the root presents no frame")
            return
        }
        let frame = (x: presented.left, w: presented.right - presented.left)
        #expect(frame.x > 10 && frame.x < 130 && frame.w > 130 && frame.w < 230, "\(frame)")
        var still = LayerTree()
        guard
            case .success = TransactionApplier.apply(Self.window(frame, resolved: true), to: &still)
        else {
            Issue.record("still window setup was rejected")
            return
        }
        Self.markInMotion(&still, layerID: 1)

        let target = RenderTarget(
            outputId: 1,
            logicalRect: LogicalRect(x: 0, y: 0, width: 400, height: 200),
            pixelSize: PixelSize(width: 400, height: 200),
            scale: 1, fractionalScale: 1, overlayUsableArea: UsableArea())

        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "AnimationPixelTests"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context,
                    resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }
            // The buffer is red on its left half and green on its right, so a
            // buffer drawn unscaled, offset, or cropped differs from one that
            // fills the viewport. The titlebar is blue.
            var buffer = [UInt8](repeating: 0, count: 16 * 16 * 4)
            var titlebar = [UInt8](repeating: 0, count: 16 * 16 * 4)
            for i in 0..<(16 * 16) {
                buffer[i * 4 + (i % 16 < 8 ? 0 : 1)] = 230
                buffer[i * 4 + 3] = 255
                titlebar[i * 4 + 2] = 230
                titlebar[i * 4 + 3] = 255
            }
            let resolver = TestFrameResourceResolver()
            for (id, pixels) in [(Self.surface, buffer), (Self.titlebarSurface, titlebar)] {
                let decoded = nucleus.skia.makeRasterImageRGBA(16, 16, pixels.span)
                unsafe resolver.textures[
                    PlanTextureReference(role: .content, handle: PlanTextureHandle(raw: UInt64(id)))
                ] =
                    unsafe driver.recorder.makeTextureImage(decoded)
            }

            @MainActor func render(_ tree: LayerTree, serial: UInt64) throws -> [UInt8] {
                let surface = unsafe driver.recorder.makeOffscreenSurface(400, 200, .standard)
                var input = tree
                var publication = RenderPublication()
                let snapshot = publication.publish(&input, revision: serial)
                let request = FrameDriver.FramePlanRequest(
                    snapshot: snapshot, damage: snapshot.damage, target: target,
                    frame: FrameInfo(outputId: 1, frameSerial: serial))
                let result = try unsafe requireValue(
                    driver.renderFrame(
                        driver.planFrame(request, resolver: resolver), scanout: surface,
                        resolver: resolver
                    ) { recording, _ in
                        unsafe context.submitAsync(recording, serial)
                    },
                    "frame \(serial) failed")
                #expect(result.submitted)
                let completed = unsafe waitForGraphiteSerial(context: context, serial: serial)
                try requireTrue(completed, "frame \(serial) did not complete")
                return try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "frame \(serial) readback failed")
            }

            let animatedPixels = try render(animated, serial: 1)
            let stillPixels = try render(still, serial: 2)
            #expect(animatedPixels.count == stillPixels.count)
            let differing = zip(animatedPixels, stillPixels).filter { abs(Int($0) - Int($1)) > 1 }
            #expect(differing.isEmpty, "\(differing.count) channels differ")
            // The buffer's halves meet at the viewport's middle, and the
            // titlebar spans the root's width.
            let row = 100 * 400
            let middle = Int(frame.x + 4 + (frame.w - 8) / 2)
            let left = Array(
                animatedPixels[((row + middle - 25) * 4)..<((row + middle - 25) * 4 + 4)])
            let right = Array(
                animatedPixels[((row + middle + 25) * 4)..<((row + middle + 25) * 4 + 4)])
            #expect(left[0] > 200 && left[1] < 40, "red left of the middle: \(left)")
            #expect(right[1] > 200 && right[0] < 40, "green right of it: \(right)")
            let titlebarRow = 30 * 400
            #expect(animatedPixels[(titlebarRow + Int(frame.x + frame.w) - 3) * 4 + 2] > 200)
        }
    }
}
