import FramePlanning
import NucleusGraphics
import RenderModel
import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import FrameExecution
@testable import Renderer

/// The images Graphite draws for `PaintedImages`, whose own tests say which
/// are drawn and how long each is kept.
@Suite struct PaintProducerTests {
    private static let shadow = ShadowMaterial(
        layerId: 10, rasterWidth: 64, rasterHeight: 48,
        shapeRect: PlanRect(x: 12, y: 12, w: 40, h: 24), cornerRadii: (8, 7, 6, 5), blurSigma: 4,
        color: (0, 0, 0, 0.6))

    private static func bytes(
        of image: SampledImage, recorder: nucleus.skia.Recorder,
        context: nucleus.skia.GraphiteContext, serial: UInt64
    ) throws -> [UInt8] {
        let width = unsafe image.image.width()
        let height = unsafe image.image.height()
        let read = unsafe recorder.makeOffscreenSurface(width, height, .standard)
        unsafe read.getCanvas().clear(nucleus.skia.Color(r: 0, g: 0, b: 0, a: 0))
        unsafe read.getCanvas().drawImage(
            image.image,
            nucleus.skia.RectF(x: 0, y: 0, width: Float(width), height: Float(height)), 1)
        try requireTrue(
            unsafe submitGraphiteAndWait(
                context: context, recording: recorder.snapRecording(), serial: serial),
            "submission \(serial) failed")
        return try requireValue(
            unsafe readGraphiteSurfaceRGBA(context: context, surface: read), "no readback")
    }

    @Test func gpuHeadless_aShadowFadesOutwardFromItsShape() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "PaintProducerTests shadow"
        ) { _, context, recorder in
            let producer = unsafe PaintProducer(recorder: recorder)
            let image = try requireValue(
                producer.image(of: ShadowKey(Self.shadow)).image, "no shadow was drawn")
            let pixels = try unsafe Self.bytes(
                of: image, recorder: recorder, context: context, serial: 1)
            func alpha(_ x: Int, _ y: Int) -> Int { Int(pixels[(y * 64 + x) * 4 + 3]) }
            #expect(abs(alpha(32, 24) - 153) <= 3)
            #expect(alpha(12, 24) > alpha(6, 24))
            #expect(alpha(0, 0) == 0)
        }
    }

    /// Every kind of command a painting can hold, drawn whole and then
    /// changed in a corner. Only the corner's pixels follow the change.
    @Test func gpuHeadless_aChangedCornerKeepsTheRestOfThePainting() throws {
        let checker: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255]
        var payload: [UInt8] = []
        let line = try requireValue(
            PaintPayload.append(to: &payload, verbs: [.move, .line], points: [0, 17, 24, 17]),
            "line payload encoding failed")
        func commands(_ background: Color) -> [PaintCommand] {
            [
                PaintCommand(kind: .rect, x: 0, y: 0, w: 24, h: 18, color: background),
                PaintCommand(
                    kind: .roundedRect, x: 8, y: 6, w: 12, h: 8, radius: 3,
                    color: Color(r: 0, g: 1, b: 0, a: 0.8)),
                PaintCommand(
                    kind: .path, x: 0, y: 17, w: 24, h: 0, strokeWidth: 2,
                    color: Color(r: 0, g: 0, b: 1, a: 1),
                    payloadOffset: line.offset, payloadLength: line.length, stroke: true),
                PaintCommand(kind: .image, x: 14, y: 8, w: 8, h: 8, imageHandle: 77),
                PaintCommand(
                    kind: .textLayout, x: 1, y: 1, w: 20, h: 10,
                    color: Color(r: 1, g: 1, b: 1, a: 1), textLayoutHandle: 123),
            ]
        }
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "PaintProducerTests painting"
        ) { _, context, recorder in
            let picture = unsafe recorder.makeTextureImage(
                nucleus.skia.makeRasterImageRGBA(2, 2, checker.span))
            var sources = PaintSources()
            sources.show(unsafe SampledImage(picture), for: 77)
            let producer = unsafe PaintProducer(recorder: recorder, sources: sources)
            let images = PaintedImages<SampledImage>(
                storage: ImageStorage(limits: .init(deviceBytes: 0)))
            func paint(
                _ revision: UInt64, _ background: Color, changed: PaintDamage? = nil
            ) throws -> SampledImage {
                let production = PaintProduction(
                    layerID: 12, revision: revision,
                    content: .init(
                        commands: commands(background), payload: payload, width: 24, height: 18),
                    scale: 2, localDamage: changed)
                let outcome = images.paint(production, range: .standard, outputID: 1) {
                    producer.image(of: production, as: $0)
                }
                guard case .drawn(let parts) = outcome else {
                    throw VulkanLaneTestFailure.requirement("painting \(revision) was refused")
                }
                return try requireValue(parts.first, "painting \(revision) drew nothing").image
            }

            let red = try paint(1, Color(r: 1, g: 0, b: 0, a: 1))
            let before = try unsafe Self.bytes(
                of: red, recorder: recorder, context: context, serial: 1)
            let blue = try paint(
                2, Color(r: 0, g: 0, b: 1, a: 1),
                changed: PaintDamage(
                    rect: RenderRect(x: 0, y: 0, w: 4, h: 4),
                    paintings: [PaintContentHandle(raw: 1)]))
            let after = try unsafe Self.bytes(
                of: blue, recorder: recorder, context: context, serial: 2)
            #expect(images.takeWork() == PaintWork(whole: 1, partial: 1))
            for y in 0..<36 {
                for x in 0..<48 {
                    let at = (y * 48 + x) * 4
                    let shown = Array(after[at..<at + 4])
                    // The damage's 8 pixels, and the next, which antialiasing
                    // can reach.
                    if x < 9, y < 9 {
                        #expect(shown == [0, 0, 255, 255], "at \(x), \(y)")
                    } else {
                        #expect(shown == Array(before[at..<at + 4]), "at \(x), \(y)")
                    }
                }
            }
            images.removeAll()
        }
    }
}
