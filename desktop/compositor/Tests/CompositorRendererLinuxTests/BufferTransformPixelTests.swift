import FrameExecution
@testable import FramePlanning
import NucleusGraphics
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

/// A picture shows the same whichever way its client stored it.
@Suite struct BufferTransformPixelTests {
    private static let surface: UInt32 = 5
    private static let picture = (width: 48, height: 32)
    private static let output = (width: 80, height: 60)

    /// The picture's color at a pixel: every 8 × 8 block has its own.
    private static func color(_ x: Int, _ y: Int) -> [UInt8] {
        [UInt8(40 + x / 8 * 30), UInt8(40 + y / 8 * 50), 90, 255]
    }

    private static func stored(
        _ transform: BufferTransform
    ) -> (pixels: [UInt8], width: Int, height: Int) {
        let (width, height) = picture
        let size = transform.swapsAxes ? (height, width) : (width, height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let to = transform.apply(
                    x: Double(x) + 0.5, y: Double(y) + 0.5, width: Double(width),
                    height: Double(height))
                let offset = (Int(to.y) * size.0 + Int(to.x)) * 4
                pixels.replaceSubrange(offset..<offset + 4, with: color(x, y))
            }
        }
        return (pixels, size.0, size.1)
    }

    /// The picture's `crop` at (10, 7), `zoom` times its size, inside a
    /// parent that cuts its left and lower edges.
    private static func scene(
        _ transform: BufferTransform, crop: BufferPixelRect, zoom: Float
    ) -> Transaction {
        var parent = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: 13, y: 7),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 60, h: 21))
        parent.clip = RenderClip(
            rect: (0, 0, 60, 21), radii: (0, 0, 0, 0), antiAlias: false, transform: .identity)
        let size = Bounds(w: Float(crop.width) * zoom, h: Float(crop.height) * zoom)
        var content = LayerCreated(
            nodeId: 2, kind: .container, position: Point2D(x: -3, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: size)
        content.initialContent = .external(ClientSurfaceID(raw: surface))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [parent, content]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
        ]
        let source = transform.apply(
            to: crop, width: Double(picture.width), height: Double(picture.height))
        var sample = LayerPropertyUpdate(nodeId: 2)
        sample.contentSample = ContentSample(
            sourceSurfaceId: UInt64(surface), srcOrigin: (Float(source.x), Float(source.y)),
            srcSize: (Float(source.width), Float(source.height)), transform: transform,
            logicalSize: size, opaqueFullSurface: true)
        transaction.propertyUpdates = [sample]
        return transaction
    }

    /// Compare the planned scissors with drawing every layer over a clear.
    /// A rounded window exposes both the picture and the fill at its corners.
    @Test @MainActor
    func gpuHeadless_opaqueInteriorPreservesThePictureAtRoundedEdges() throws {
        let output = RegionRect(x: 0, y: 0, width: 80, height: 60)
        let full = PlanRect(x: 0, y: 0, w: 80, h: 60)
        let rect = LogicalRect(x: 16, y: 14, width: 48, height: 32)
        let input = LayerInput(
            layerId: 2, layer: Layer(id: 2, kind: .container), bounds: Bounds(w: 48, h: 32),
            parentMatrix: M44.identity, worldMatrix: M44.identity,
            clip: .rect(RoundedClip(rect: rect, radii: (8, 5, 6, 9))),
            layerRect: rect, visibleRect: rect, combinedOpacity: 1)
        let target = RenderTarget(
            outputId: 1, logicalRect: LogicalRect(x: 0, y: 0, width: 80, height: 60),
            pixelSize: PixelSize(width: 80, height: 60), scale: 1, fractionalScale: 1,
            overlayUsableArea: UsableArea())
        let handle = PlanTextureHandle(raw: 7)
        let client = try #require(
            lowerTextureQuad(
                target, input,
                TextureContent(
                    texture: handle, kind: .waylandExternal, role: .content,
                    srcWidth: 48, srcHeight: 32, logicalSize: input.bounds, opaqueFullSurface: true)
            )
        )
        var plan = FramePlan(FrameInfo(width: 80, height: 60))
        plan.appendFillQuad(FillQuad(dst: full, color: (0.8, 0.2, 0.1, 1)))
        plan.appendTextureQuad(
            TextureQuad(
                layerId: 1, role: .content, texture: handle, dst: full, src: client.src,
                alpha: 0.5))
        plan.appendTextureQuad(client)
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "Coverage"
        ) { _, context, recorder in
            let pixels = Self.stored(.none).pixels
            let image = nucleus.skia.makeRasterImageRGBA(48, 32, pixels.span)
            var resources = FrameResources()
            unsafe resources.textures[.init(role: .content, handle: handle)] =
                recorder.makeTextureImage(image)
            var serial: UInt64 = 0
            func rendered(_ draw: (nucleus.skia.Surface) -> Void) throws -> [UInt8] {
                let surface = unsafe recorder.makeOffscreenSurface(80, 60, .standard)
                var green = nucleus.skia.Color()
                green.g = 1
                green.a = 1
                unsafe surface.getCanvas().clear(green)
                unsafe draw(surface)
                serial += 1
                try requireTrue(
                    unsafe submitGraphiteAndWait(
                        context: context, recording: recorder.snapRecording(), serial: serial),
                    "coverage submission failed")
                return try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "coverage readback failed")
            }
            for repair: Region? in [nil, Region(RegionRect(x: 7, y: 8, width: 62, height: 45))] {
                let composition = FrameComposition(plan, output: output, repair: repair)
                guard case .draw(let pieces) = composition.passes.first else {
                    Issue.record("the solid first draw did not initialize the repair")
                    return
                }
                try #require(pieces.map(\.operation) == [0, 1, 1, 1, 1, 2])
                #expect(composition.coverage.clear == 0)
                #expect(Region(pieces[0].area) == composition.area)
                let actual = try unsafe rendered { surface in
                    _ = unsafe FramePlanRenderer.draw(
                        composition, of: plan, onto: surface, background: .init(),
                        resources: resources)
                }
                // Every operation whole, under the repair's clip and nothing
                // the planner decided.
                let expected = try unsafe rendered { surface in
                    let canvas = unsafe surface.getCanvas()
                    for rect in (repair ?? Region(output)).rectangles {
                        unsafe FramePlanRenderer.clipped(canvas, to: rect) {
                            unsafe canvas.clear(.init())
                            let drawn = unsafe FramePlanRenderer.composite(
                                plan: plan, onto: canvas,
                                resolveTexture: { unsafe resources.textures[$0] })
                            #expect(drawn == 3)
                        }
                    }
                }
                try requireTrue(actual == expected, "clipped draws changed the picture")
            }
        }
    }

    @Test @MainActor
    func gpuHeadless_aTurnedBufferShowsTheUprightPicture() throws {
        let (width, height) = Self.output
        let target = RenderTarget(
            outputId: 1,
            logicalRect: LogicalRect(x: 0, y: 0, width: Double(width), height: Double(height)),
            pixelSize: PixelSize(width: UInt32(width), height: UInt32(height)),
            scale: 1, fractionalScale: 1, overlayUsableArea: UsableArea())
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "BufferTransformPixelTests"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context, resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }
            var serial: UInt64 = 0
            @MainActor func render(
                _ transform: BufferTransform, crop: BufferPixelRect, zoom: Float
            ) throws -> [UInt8] {
                serial += 1
                let stored = Self.stored(transform)
                let decoded = nucleus.skia.makeRasterImageRGBA(
                    Int32(stored.width), Int32(stored.height), stored.pixels.span)
                let image = unsafe driver.recorder.makeTextureImage(decoded)
                let resolver = TestFrameResourceResolver()
                unsafe resolver.textures[
                    PlanTextureReference(
                        role: .content, handle: PlanTextureHandle(raw: UInt64(Self.surface)))] =
                    image
                var tree = LayerTree()
                guard
                    case .success = TransactionApplier.apply(
                        Self.scene(transform, crop: crop, zoom: zoom), to: &tree)
                else {
                    Issue.record("scene setup was rejected")
                    return []
                }
                let surface = unsafe driver.recorder.makeOffscreenSurface(
                    Int32(width), Int32(height), .standard)
                var publication = RenderPublication()
                let snapshot = publication.publish(&tree, revision: serial)
                let request = FramePlanRequest(
                    snapshot: snapshot, damage: snapshot.damage, target: target,
                    frame: FrameInfo(outputId: 1, frameSerial: serial))
                let frame = serial
                let result = try unsafe requireValue(
                    driver.render(
                        driver.prepare(request, content: resolver), into: surface,
                        resolver: resolver
                    ) { recording, _ in
                        unsafe context.submitAsync(recording, frame)
                    },
                    "frame \(frame) failed")
                #expect(result.submitted)
                let completed = unsafe waitForGraphiteSerial(context: context, serial: frame)
                try requireTrue(completed, "frame \(frame) did not complete")
                return try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "frame \(frame) readback failed")
            }

            let whole = BufferPixelRect(
                width: Double(Self.picture.width), height: Double(Self.picture.height))
            let crop = BufferPixelRect(x: 8, y: 8, width: 24, height: 16)
            for (crop, zoom) in [(whole, Float(1)), (crop, 1), (crop, 2)] {
                let upright = try render(.none, crop: crop, zoom: zoom)
                // The picture itself, from the first column its parent shows.
                let at = (9 * width + 14) * 4
                let from = (
                    Int(crop.x + 4.5 / Double(zoom)), Int(crop.y + 2.5 / Double(zoom))
                )
                #expect(
                    zip(upright[at..<at + 4], Self.color(from.0, from.1))
                        .allSatisfy { abs(Int($0) - Int($1)) <= 1 })
                for raw in UInt8(1)...7 {
                    let transform = try #require(BufferTransform(rawValue: raw))
                    let turned = try render(transform, crop: crop, zoom: zoom)
                    let differing = zip(turned, upright).filter { abs(Int($0) - Int($1)) > 1 }
                    #expect(
                        differing.isEmpty,
                        "\(transform) at \(zoom)x: \(differing.count) channels differ")
                }
            }
        }
    }
}
