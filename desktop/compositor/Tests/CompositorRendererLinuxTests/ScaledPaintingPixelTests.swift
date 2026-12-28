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

/// Paintings at rest on a fractional output cover whole pixels one to one, and
/// hold exactly what drawing their commands at the output's scale gives.
@MainActor
@Suite struct ScaledPaintingPixelTests {
    private nonisolated static let side: Float = 256
    /// Its size is a whole number of pixels at none of the scales tested. The
    /// pixels it covers number more across at some, and more down at others.
    private nonisolated static let board = PlanRect(x: 7, y: 5, w: 101, h: 101)
    private nonisolated static let label = PlanRect(x: 108, y: 5, w: 81, h: 43)
    private nonisolated static let base = Color(r: 0.1, g: 0.2, b: 0.3, a: 1)
    private nonisolated static let picture: UInt64 = 77

    private nonisolated static func fill(
        _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ color: Color
    ) -> PaintCommand {
        PaintCommand(kind: .rect, x: x, y: y, w: w, h: h, color: color)
    }

    /// `beyond` lengthens the background past the painting, whose edge then
    /// decides nothing.
    private nonisolated static func labelCommands(
        text: UInt64, beyond: Float = 0, rule: PlanRect = PlanRect(x: 4, y: 30, w: 60, h: 1)
    ) -> [PaintCommand] {
        var words = PaintCommand(kind: .textLayout, x: 4, y: 6, w: 70, h: 18)
        words.color = Color(r: 0, g: 0, b: 0, a: 1)
        words.textLayoutHandle = text
        words.overridesForeground = true
        return [
            fill(0, 0, label.w + beyond, label.h + beyond, Color(r: 1, g: 1, b: 1, a: 1)),
            words,
            // A one-point rule.
            fill(rule.x, rule.y, rule.w, rule.h, Color(r: 0.8, g: 0, b: 0, a: 1)),
            PaintCommand(
                kind: .roundedRect, x: 50.5, y: 8.5, w: 21, h: 17, radius: 6,
                color: Color(r: 0, g: 0.4, b: 0.8, a: 1)),
        ]
    }

    private static func scene() -> Transaction {
        var transaction = Transaction(contextId: compositorContextId)
        let areas = [PlanRect(x: 0, y: 0, w: side, h: side), board, label]
        for (index, area) in areas.enumerated() {
            let id = UInt64(index + 1)
            var layer = FrameDriverTests.layer(id, x: area.x, y: area.y, w: area.w, h: area.h)
            layer.initialContent = .paint(PaintContentHandle(raw: id))
            transaction.created.append(layer)
            transaction.inserted.append(LayerInserted(nodeId: id, parentId: 0, index: .max))
        }
        return transaction
    }

    /// The pixels between the boundaries nearest `area`'s edges.
    private nonisolated static func pixels(of area: PlanRect, at scale: Double) -> RegionRect {
        func nearest(_ value: Float) -> Int32 { Int32((Double(value) * scale).rounded()) }
        let x = nearest(area.x)
        let y = nearest(area.y)
        return RegionRect(
            x: x, y: y, width: nearest(area.x + area.w) - x, height: nearest(area.y + area.h) - y)
    }

    @Test(arguments: [1.25, 1.5, 1.75], [false, true])
    func gpuHeadless_aPaintingCoversWholePixelsAtTheOutputsScale(
        scale: Double, textured: Bool
    ) throws {
        let texts = TextSystem()
        try requireTrue(SkiaTextLayoutBackend.install(in: texts), "no text backend")
        let layout = try requireValue(
            SkiaTextLayoutBackend().createLayout(
                AttributedText(runs: [TextRun(text: "Agfy", font: Font(pointSize: 13))]),
                containerWidth: 70, paragraphStyle: ParagraphStyle(), scale: 1), "no layout")
        defer { SkiaTextLayoutBackend().releaseLayout(layout.handle) }
        let board = Self.pixels(of: Self.board, at: scale)
        let label = Self.pixels(of: Self.label, at: scale)
        #expect(board.x + board.width == label.x)
        let side = Int(Double(Self.side) * scale)

        try withNativeFrames(Self.scene(), side: UInt32(side), scale: scale) { frames in
            // One black or white texel for each pixel the board covers.
            let texels: [UInt8] = (0..<board.height).flatMap { y in
                (0..<board.width).flatMap { x -> [UInt8] in
                    let shade: UInt8 = (x + y).isMultiple(of: 2) ? 255 : 0
                    return [shade, shade, shade, 255]
                }
            }
            try frames.show(Self.picture, width: board.width, texels)
            // Too many commands to draw in place.
            let unseen = Self.fill(0, 0, 1, 1, Color(r: 0, g: 0, b: 0, a: 0))
            let padding = Array(
                repeating: unseen, count: textured ? DirectPainting.maximumCommands : 0)
            let paintings: [(PlanRect, [PaintCommand])] = [
                (
                    PlanRect(x: 0, y: 0, w: Self.side, h: Self.side),
                    [Self.fill(0, 0, Self.side, Self.side, Self.base)]
                ),
                (
                    Self.board,
                    [
                        PaintCommand(
                            kind: .image, x: 0, y: 0, w: Self.board.w, h: Self.board.h,
                            imageHandle: Self.picture)
                    ]
                ),
                (Self.label, Self.labelCommands(text: layout.handle.rawValue)),
            ]
            for (index, painting) in paintings.enumerated() {
                frames.inputs.paints[PaintContentHandle(raw: UInt64(index + 1))] = .init(
                    commands: painting.1 + padding, width: painting.0.w, height: painting.0.h)
            }

            let kept = frames.renderer.stores.paintings
            let shown = try frames.show()
            let work = kept.takeWork()
            // Text is always drawn apart.
            #expect(work.inPlace == (textured ? 0 : 2))
            #expect(work.paintings == (textured ? 3 : 1))

            func offset(_ x: Int32, _ y: Int32) -> Int { (Int(y) * side + Int(x)) * 4 }
            var blended = 0
            for y in 0..<board.height {
                for x in 0..<board.width {
                    let at = offset(board.x + x, board.y + y)
                    let expected = (x + y).isMultiple(of: 2) ? 255 : 0
                    if abs(Int(shown[at]) - expected) > 2 { blended += 1 }
                }
            }
            #expect(blended == 0, "\(blended) of the board's pixels are blended")

            // The label's commands alone, at exactly the output's scale. Its
            // rule lies nearer the far edges, twelve and seventeen points in.
            func whole(_ points: Double) -> Double { (points * scale).rounded() }
            let left = whole(4)
            let right = Double(label.width) - whole(17)
            let bottom = Double(label.height) - whole(12)
            let thickness = whole(1)
            let rule = PlanRect(
                x: Float(left / scale), y: Float((bottom - thickness) / scale),
                w: Float((right - left) / scale), h: Float(thickness / scale))
            let recorder = unsafe frames.recorder
            let surface = unsafe recorder.makeOffscreenSurface(label.width, label.height, .standard)
            unsafe PaintRasterizer.draw(
                commands: Self.labelCommands(text: layout.handle.rawValue, beyond: 2, rule: rule),
                payload: [], onto: surface.getCanvas(), scaleX: Float(scale), scaleY: Float(scale),
                resolveImage: { _ in nil }, resolveEffect: { _ in nil })
            try requireTrue(
                unsafe submitGraphiteAndWait(
                    context: frames.context, recording: recorder.snapRecording(),
                    serial: frames.nextSerial()), "no reference")
            let reference = try requireValue(
                unsafe readGraphiteSurfaceRGBA(context: frames.context, surface: surface),
                "no readback")
            var worst = 0
            var differing = 0
            for y in 0..<label.height {
                for x in 0..<label.width {
                    let at = offset(label.x + x, label.y + y)
                    let from = Int(y * label.width + x) * 4
                    for channel in 0..<4 {
                        let difference = abs(
                            Int(shown[at + channel]) - Int(reference[from + channel]))
                        worst = max(worst, difference)
                        if difference > 2 { differing += 1 }
                    }
                }
            }
            #expect(differing == 0, "\(differing) channels differ, by up to \(worst)")
            guard textured else { return }

            // Four points are a whole number of pixels at every scale here.
            var moved = Transaction(contextId: compositorContextId)
            var update = LayerPropertyUpdate(nodeId: 2)
            update.position = Point2D(x: Self.board.x + 4, y: Self.board.y + 4)
            moved.propertyUpdates = [update]
            try frames.edit(moved)
            _ = try frames.show()
            #expect(kept.takeWork().paintings == 0)

            frames.resize(to: UInt32(Self.side * 2), scale: 2)
            _ = try frames.show()
            #expect(kept.takeWork().paintings == 3)
        }
    }
}
