import FrameExecution
import BitmeadowGraphics
import RenderModel
import Testing

/// A list of painted rows scrolling in a clip, with other content around it.
@MainActor
@Suite struct ScrolledListTests {
    private nonisolated static let side: UInt32 = 160
    private static let rowHeight = 20
    private static let rowTotal = 40
    private static let clip = RegionRect(x: 20, y: 30, width: 100, height: 80)

    private static func rowID(_ row: Int) -> UInt64 { UInt64(100 + row) }

    private static func scene() -> Transaction {
        var transaction = Transaction(contextId: compositorContextId)
        func add(_ layer: LayerCreated, to parent: UInt64) {
            transaction.created.append(layer)
            transaction.inserted.append(
                LayerInserted(nodeId: layer.nodeId, parentId: parent, index: .max))
        }
        var background = FrameDriverTests.layer(
            1, x: 0, y: 0, w: Float(side), h: Float(side))
        background.initialContent = .paint(PaintContentHandle(raw: 1))
        add(background, to: 0)
        add(
            FrameDriverTests.layer(
                2, x: Float(clip.x), y: Float(clip.y), w: Float(clip.width),
                h: Float(clip.height)), to: 0)
        var clipped = LayerPropertyUpdate(nodeId: 2)
        clipped.clip = .some(
            RenderClip(
                rect: (0, 0, Float(clip.width), Float(clip.height)), radii: (0, 0, 0, 0),
                antiAlias: false, transform: .identity))
        transaction.propertyUpdates = [clipped]
        add(FrameDriverTests.layer(3, x: 0, y: 0, w: Float(clip.width), h: 800), to: 2)
        for row in 0..<rowTotal {
            var layer = FrameDriverTests.layer(
                rowID(row), x: 0, y: Float(row * rowHeight), w: Float(clip.width),
                h: Float(rowHeight))
            layer.initialContent = .paint(PaintContentHandle(raw: rowID(row)))
            add(layer, to: 3)
        }
        return transaction
    }

    /// `commands` rectangles, one over another.
    private static func paint(_ shade: Float, width: Float, height: Float, commands: Int = 1)
        -> PaintContentStore.Content
    {
        PaintContentStore.Content(
            commands: Array(
                repeating: PaintCommand(
                    kind: .rect, x: 0, y: 0, w: width, h: height,
                    color: Color(r: shade, g: 0.3, b: 0.4, a: 1)), count: commands),
            width: width, height: height)
    }

    /// Each scrolled frame paints the dense rows it exposes and no others, or
    /// no simple row at all, draws nothing outside the list, and shows what
    /// drawing every row alone would.
    @Test(arguments: [false, true])
    func gpuHeadless_aScrolledListPaintsOnlyItsExposedRows(dense: Bool) throws {
        try withNativeFrames(Self.scene(), side: Self.side) { frames in
            frames.inputs.paints[PaintContentHandle(raw: 1)] = Self.paint(
                0.1, width: Float(Self.side), height: Float(Self.side))
            for row in 0..<Self.rowTotal {
                frames.inputs.paints[PaintContentHandle(raw: Self.rowID(row))] = Self.paint(
                    0.2 + Float(row) / 60, width: Float(Self.clip.width),
                    height: Float(Self.rowHeight),
                    commands: dense ? DirectPainting.maximumCommands + 1 : 1)
            }
            let image = try frames.makeImage()
            let history = FinalPassHistory()
            let paintings = frames.renderer.stores.paintings
            // A slow drag, a fling, a reversal and a jump to rows never shown.
            let list = Region(Self.clip)
            var shown = Set<Int>()
            for (step, offset) in [0, 5, 15, 25, 65, 145, 100, 600].enumerated() {
                var scrolled = LayerPropertyUpdate(nodeId: 3)
                scrolled.position = Point2D(x: 0, y: Float(-offset))
                var change = Transaction(contextId: compositorContextId)
                change.propertyUpdates = [scrolled]
                try frames.edit(change)
                let frame = frames.prepare()
                _ = try frames.render(frame, into: image, history: history)
                frames.answer()

                let last = (offset + Int(Self.clip.height) - 1) / Self.rowHeight
                let visible = Set((offset / Self.rowHeight)...last)
                let exposed = visible.subtracting(shown)
                #expect(
                    paintings.takeWork().paintings == UInt64(dense ? exposed.count : 0),
                    "scrolled to \(offset)")
                #expect(paintings.count == (dense ? shown.union(visible).count : 0))
                if step > 0 {
                    #expect(!frame.damage.full)
                    #expect(
                        frame.damage.repair.subtracting(list).isEmpty,
                        "drew outside the list at \(offset)")
                }
                #expect(try frames.compare(image, frames.redraw(), "at \(offset)"))
                shown.formUnion(visible)
            }
        }
    }
}
