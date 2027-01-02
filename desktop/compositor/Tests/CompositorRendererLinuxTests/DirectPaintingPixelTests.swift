import CxxStdlib
import FrameExecution
import BitmeadowGraphics
internal import BitmeadowRendering
import BitmeadowTypography
import RenderModel
import SkiaGraphiteBridge
import Testing
import TextBackend

@testable import Renderer

/// Paintings drawn where they are shown hold what drawing each through a
/// texture gives: their order, seams, fades and rounded clips.
@MainActor
@Suite struct DirectPaintingPixelTests {
    private static let picture: UInt64 = 77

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
    private static func paintings(text: UInt64) -> [UInt64: [PaintCommand]] {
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
                PaintCommand(kind: .image, x: 8, y: 6, w: 32, h: 32, imageHandle: picture), ring,
            ],
            13: [turned],
            14: [
                fill(4, 4, 12, 40, Color(r: 0.7, g: 0.3, b: 0.8, a: 0.8)),
                fill(28, 4, 12, 40, Color(r: 0.3, g: 0.7, b: 0.8, a: 0.8), kind: .roundedRect),
            ],
        ]
    }

    /// The scene's pixels at `scale`, how its paintings were drawn and how many
    /// were kept. Unseen commands make each painting too long to draw in place
    /// where `isTextured`. Graphite compiles nothing for them that its warm-up
    /// left out where `isWarm`.
    private func show(
        scale: Double, isTextured: Bool, isWarm: Bool = false
    ) throws -> (pixels: [UInt8], work: PaintWork, kept: Int) {
        let texts = TextSystem()
        try requireTrue(SkiaTextLayoutBackend.install(in: texts), "no text backend")
        let layout = try requireValue(
            SkiaTextLayoutBackend().createLayout(
                AttributedText(runs: [TextRun(text: "Agfy", font: Font(pointSize: 12))]),
                containerWidth: 40, paragraphStyle: ParagraphStyle(), scale: 1), "no layout")
        defer { SkiaTextLayoutBackend().releaseLayout(layout.handle) }
        var shown: (pixels: [UInt8], work: PaintWork, kept: Int)?
        try withNativeFrames(Self.scene(), side: UInt32(256 * scale), scale: scale) { frames in
            try frames.show(
                Self.picture, width: 8,
                (0..<64).flatMap { [UInt8($0 * 4), 90, UInt8(255 - $0 * 4), 255] })
            let unseen = Self.fill(0, 0, 1, 1, Color(r: 0, g: 0, b: 0, a: 0))
            let padding = Array(
                repeating: unseen, count: isTextured ? DirectPainting.maximumCommands : 0)
            for (id, commands) in Self.paintings(text: layout.handle.rawValue) {
                let size: Float = id == 1 ? 256 : 48
                frames.inputs.paints[PaintContentHandle(raw: id)] = .init(
                    commands: commands + padding, width: size, height: size)
            }
            if isWarm {
                let warmup = try requireValue(
                    unsafe PipelineWarmup(context: frames.context), "could not start the warm-up")
                warmup.wait()
                // Graphite's pipeline cache holds 512. The warm set leaves half
                // of it for whatever else a process draws, so nothing warmed is
                // evicted before a painting uses it.
                let warmed = unsafe frames.context.warmedPipelineCount()
                #expect(warmed > 0 && warmed <= 256, "the warm-up compiled \(warmed) pipelines")
            }
            let image = try frames.makeImage()
            let before = unsafe frames.context.onDemandPipelineCount()
            _ = try frames.render(frames.prepare(), into: image)
            frames.answer()
            if isWarm {
                let compiled = unsafe frames.context.onDemandPipelineCount() - before
                let labels = unsafe frames.context.takeOnDemandPipelineLabels().map {
                    String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self)
                }
                #expect(
                    compiled == 0,
                    "the paintings compiled \(compiled):\n\(labels.joined(separator: "\n"))")
            }
            let paintings = frames.renderer.stores.paintings
            shown = (try frames.pixels(of: image), paintings.takeWork(), paintings.count)
        }
        return try requireValue(shown, "nothing was shown")
    }

    @Test(arguments: [1, 1.25])
    func gpuHeadless_paintingsInPlaceMatchThoseThroughTextures(scale: Double) throws {
        let inPlace = try show(scale: scale, isTextured: false)
        let textured = try show(scale: scale, isTextured: true)
        #expect(textured.work.inPlace == 0)
        #expect(textured.kept == 6)
        // Those with text, and those that cover themselves where a tile fades
        // or crosses a corner of the window, are composed on their own.
        #expect(inPlace.work.inPlace >= 15)
        #expect(inPlace.kept == 3)

        // Graphite and the composer each smooth the pixel where two edges meet
        // in their own way, a few to a tile.
        var smoothed = 0
        var differing: [String] = []
        for at in stride(from: 0, to: inPlace.pixels.count, by: 4) {
            let one = Array(inPlace.pixels[at..<at + 4])
            let other = Array(textured.pixels[at..<at + 4])
            let difference = zip(one, other).map { abs(Int($0) - Int($1)) }.max() ?? 0
            if difference > 2 { smoothed += 1 }
            guard difference > 16 else { continue }
            let (x, y) = (at / 4 % Int(256 * scale), at / 4 / Int(256 * scale))
            differing.append("(\(x), \(y)): \(one), \(other) through a texture")
        }
        #expect(
            differing.isEmpty,
            "\(differing.count) pixels differ:\n\(differing.prefix(20).joined(separator: "\n"))")
        #expect(smoothed < 100)
    }

    /// An 8 by 8 picture over 48 by 48 pixels, drawn with its nearest pixels.
    private func enlarged(isTextured: Bool) throws -> [UInt8] {
        var scene = Transaction(contextId: compositorContextId)
        var tile = FrameDriverTests.layer(1, x: 0, y: 0, w: 64, h: 64)
        tile.initialContent = .paint(PaintContentHandle(raw: 1))
        scene.created.append(tile)
        scene.inserted.append(LayerInserted(nodeId: 1, parentId: 0, index: .max))
        var pixels: [UInt8] = []
        try withNativeFrames(scene, side: 64, scale: 1) { frames in
            try frames.show(
                Self.picture, width: 8,
                (0..<64).flatMap { [UInt8($0 * 4), 90, UInt8(255 - $0 * 4), 255] })
            let unseen = Self.fill(0, 0, 1, 1, Color(r: 0, g: 0, b: 0, a: 0))
            let padding = Array(
                repeating: unseen, count: isTextured ? DirectPainting.maximumCommands : 0)
            let commands = [
                Self.fill(0, 0, 64, 64, Color(r: 0.1, g: 0.15, b: 0.3, a: 1)),
                PaintCommand(
                    kind: .image, flags: [.antialias, .nearestImage], x: 8, y: 8, w: 48, h: 48,
                    imageHandle: Self.picture),
            ]
            frames.inputs.paints[PaintContentHandle(raw: 1)] = .init(
                commands: commands + padding, width: 64, height: 64)
            let image = try frames.makeImage()
            _ = try frames.render(frames.prepare(), into: image)
            frames.answer()
            pixels = try frames.pixels(of: image)
        }
        return pixels
    }

    /// An image drawn with its nearest pixels shows each as a flat square six
    /// pixels wide, where filtering would blend it into its neighbors. Drawn
    /// in place and through a texture it is the same picture.
    @Test func gpuHeadless_anEnlargedImageKeepsFlatPixels() throws {
        let inPlace = try enlarged(isTextured: false)
        let textured = try enlarged(isTextured: true)
        func pixel(_ pixels: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
            let at = ((y + 8) * 64 + x + 8) * 4
            return Array(pixels[at..<at + 4])
        }
        var uneven: [String] = []
        var apart: [String] = []
        for y in 0..<48 {
            for x in 0..<48 {
                let one = pixel(inPlace, x, y)
                if one != pixel(inPlace, x / 6 * 6, y / 6 * 6) { uneven.append("(\(x), \(y))") }
                let other = pixel(textured, x, y)
                if zip(one, other).contains(where: { abs(Int($0) - Int($1)) > 2 }) {
                    apart.append("(\(x), \(y)): \(one), \(other) through a texture")
                }
            }
        }
        #expect(uneven.isEmpty, "blended at \(uneven.prefix(20).joined(separator: " "))")
        #expect(
            apart.isEmpty, "\(apart.count) differ:\n\(apart.prefix(20).joined(separator: "\n"))")
        // Neighboring squares hold different pixels of the picture.
        #expect(pixel(inPlace, 0, 0) != pixel(inPlace, 6, 0))
        #expect(pixel(inPlace, 0, 0) != pixel(inPlace, 0, 6))
    }

    /// The warm-up knows every draw that common paintings make.
    @Test func gpuHeadless_aWarmedPaintingCompilesNoPipelines() throws {
        _ = try show(scale: 1.25, isTextured: true, isWarm: true)
    }
}
