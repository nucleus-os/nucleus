import CxxStdlib
import FrameExecution
import FramePlanning
import NucleusGraphics
internal import NucleusRendering
import NucleusTypography
import RenderModel
import SkiaGraphiteBridge
import Testing
import TextBackend

@testable import Renderer

/// Paintings drawn where they are shown hold what drawing each through a
/// texture gives: their order, seams, glyphs, fades and rounded clips.
@MainActor
@Suite struct DirectPaintingPixelTests {
    private nonisolated static let side: UInt32 = 320

    private nonisolated static func fill(
        _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ color: Color,
        kind: PaintCommandKind = .rect
    ) -> PaintCommand {
        PaintCommand(kind: kind, x: x, y: y, w: w, h: h, radius: 5, color: color)
    }

    /// A launcher's tiles in a rounded window, some of them faded.
    private static func scene() -> Transaction {
        var transaction = Transaction(contextId: compositorContextId)
        func add(_ layer: LayerCreated, to parent: UInt64) {
            transaction.created.append(layer)
            transaction.inserted.append(
                LayerInserted(nodeId: layer.nodeId, parentId: parent, index: .max))
        }
        var background = FrameDriverTests.layer(1, x: 0, y: 0, w: 256, h: 256)
        background.initialContent = .paint(PaintContentHandle(raw: 1))
        add(background, to: 0)
        add(FrameDriverTests.layer(2, x: 8, y: 8, w: 240, h: 240), to: 0)
        var window = LayerPropertyUpdate(nodeId: 2)
        window.clip = .some(
            RenderClip(
                rect: (0, 0, 240, 240), radii: (20, 20, 20, 20), antiAlias: true,
                transform: .identity))
        transaction.propertyUpdates = [window]
        for index in 0..<25 {
            let id = UInt64(10 + index)
            var tile = FrameDriverTests.layer(
                id, x: Float(index % 5 * 48), y: Float(index / 5 * 48), w: 48, h: 48)
            tile.initialContent = .paint(PaintContentHandle(raw: UInt64(10 + index % 5)))
            add(tile, to: 2)
            if index % 7 == 3 {
                var faded = LayerPropertyUpdate(nodeId: id)
                faded.opacity = 0.6
                transaction.propertyUpdates.append(faded)
            }
        }
        return transaction
    }

    /// The tiles' drawings: neighbors, overlaps, an image and text.
    private nonisolated static func paintings(text: UInt64) -> [UInt64: [PaintCommand]] {
        var label = PaintCommand(kind: .textLayout, x: 4, y: 28, w: 40, h: 16)
        label.color = Color(r: 0.9, g: 0.8, b: 0.4, a: 1)
        label.textLayoutHandle = text
        label.overridesForeground = true
        var ring = fill(5.5, 5.5, 20, 17, Color(r: 1, g: 1, b: 1, a: 0.8), kind: .roundedRect)
        ring.flags.insert(.stroke)
        ring.strokeWidth = 1.5
        var turned = fill(-8, -8, 16, 16, Color(r: 0.2, g: 0.9, b: 0.5, a: 1))
        turned.transform = PaintTransform(a: 0.8, b: 0.6, c: -0.6, d: 0.8, tx: 24, ty: 24)
        return [
            1: [fill(0, 0, 256, 256, Color(r: 0.1, g: 0.15, b: 0.3, a: 1))],
            10: [
                fill(0, 0, 24, 48, Color(r: 0.8, g: 0.2, b: 0.2, a: 1)),
                fill(24, 0, 24, 48, Color(r: 0.2, g: 0.2, b: 0.8, a: 1)),
            ],
            11: [
                fill(
                    2.4, 3.3, 40.2, 38.7, Color(r: 0.3, g: 0.5, b: 0.4, a: 0.9), kind: .roundedRect),
                label,
            ],
            12: [
                fill(0, 0, 48, 48, Color(r: 0.5, g: 0.4, b: 0.2, a: 1)),
                PaintCommand(kind: .image, x: 8, y: 6, w: 32, h: 32, imageHandle: 77), ring,
            ],
            13: [turned],
            14: [
                fill(4, 4, 12, 40, Color(r: 0.7, g: 0.3, b: 0.8, a: 0.8)),
                fill(28, 4, 12, 40, Color(r: 0.3, g: 0.7, b: 0.8, a: 0.8), kind: .roundedRect),
            ],
        ]
    }

    @Test(arguments: [1, 1.25])
    func gpuHeadless_paintingsInPlaceMatchThoseThroughTextures(scale: Double) throws {
        let texts = TextSystem()
        try requireTrue(SkiaTextLayoutBackend.install(in: texts), "no text backend")
        let layout = try requireValue(
            SkiaTextLayoutBackend().createLayout(
                AttributedText(runs: [TextRun(text: "Agfy", font: Font(pointSize: 12))]),
                containerWidth: 40, paragraphStyle: ParagraphStyle(), scale: 1), "no layout")
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try store.ingest(Self.scene()).get()
        let snapshot = try requireValue(store.publish(), "no room for the scene")
        let pixelSide = UInt32(256 * scale)
        let target = RenderTargetAssembly.make(
            .init(
                outputId: 1, logicalRect: .init(width: 256, height: 256),
                pixelSize: .init(width: pixelSide, height: pixelSide), fractionalScale: scale))
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "DirectPaintingPixelTests"
        ) { device, context, _ in
            let texels: [UInt8] = (0..<64).flatMap {
                [UInt8($0 * 4), 90, UInt8(255 - $0 * 4), 255]
            }
            let decoded = nucleus.skia.makeRasterImageRGBA(8, 8, texels.span)
            var serial: UInt64 = 0
            func draw(padding: Int) throws -> (pixels: [UInt8], work: ProducerWorkStats, kept: Int)
            {
                let driver = try requireValue(
                    unsafe FrameDriver(
                        context: context, resourceHost: SwiftResourceHost(),
                        wakeSink: RendererTestWakeSink()), "no frame driver")
                defer { driver.shutdown() }
                let resolver = TestFrameResourceResolver()
                unsafe resolver.paintImages[77] = unsafe driver.recorder.makeTextureImage(decoded)
                let unseen = Self.fill(0, 0, 1, 1, Color(r: 0, g: 0, b: 0, a: 0))
                for (id, commands) in Self.paintings(text: layout.handle.rawValue) {
                    let size: Float = id == 1 ? 256 : 48
                    resolver.paintContents[PaintContentHandle(raw: id)] = .init(
                        commands: commands + Array(repeating: unseen, count: padding),
                        width: size, height: size)
                }
                serial += 1
                let surface = unsafe driver.recorder.makeOffscreenSurface(
                    Int32(pixelSide), Int32(pixelSide), .standard)
                let frame = driver.prepare(
                    FramePlanRequest(
                        snapshot: snapshot, damage: snapshot.damage, target: target,
                        frame: FrameInfo(outputId: 1, frameSerial: serial, fullDamage: true)),
                    content: resolver)
                let variant = padding == 0 ? "direct" : "textured"
                let name = "paint-\(pixelSide)-\(variant)"
                return try VulkanFrameCapture.record(name, device: device) {
                    let result = try unsafe requireValue(
                        driver.render(frame, into: surface, resolver: resolver) { recording, _ in
                            unsafe context.submitAsync(recording, serial)
                        }, "frame \(serial) failed")
                    try requireTrue(result.submitted, "frame \(serial) was not submitted")
                    try requireTrue(
                        unsafe waitForGraphiteSerial(context: context, serial: serial),
                        "frame \(serial) did not complete")
                    let pixels = try requireValue(
                        unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                        "no readback")
                    try VulkanFrameCapture.save(
                        name, shown: pixels, repair: frame.damage.repair,
                        written: result.encoded.written)
                    return (
                        pixels, driver.producer.drainStats(), driver.producer.cachedTextureCount
                    )
                }
            }

            // The warm-up knows every draw these make.
            let warmup = try requireValue(
                unsafe PipelineWarmup(context: context), "could not start the warm-up")
            warmup.wait()
            #expect(unsafe context.warmedPipelineCount() <= 256)
            let compiledBefore = unsafe context.onDemandPipelineCount()
            let inPlace = try draw(padding: 0)
            let compiled = unsafe context.onDemandPipelineCount() - compiledBefore
            let labels = unsafe context.takeOnDemandPipelineLabels().map {
                String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self)
            }
            #expect(
                compiled == 0,
                "the frame compiled \(compiled):\n\(labels.joined(separator: "\n"))")
            let textured = try draw(padding: DirectPainting.maximumCommands)
            #expect(textured.work.paintInPlace == 0)
            #expect(textured.kept == 6)
            // Only drawings that cover themselves are composed on their own,
            // for the tiles that fade or cross a corner of the window.
            #expect(inPlace.work.paintInPlace >= 20)
            #expect(inPlace.kept == 2)

            var worst = 0
            var differing = 0
            for (a, b) in zip(inPlace.pixels, textured.pixels) {
                let difference = abs(Int(a) - Int(b))
                worst = max(worst, difference)
                if difference > 2 { differing += 1 }
            }
            #expect(differing == 0, "\(differing) channels differ, by up to \(worst)")
        }
        SkiaTextLayoutBackend().releaseLayout(layout.handle)
    }
}
