import FrameExecution
import FramePlanning
import NucleusGraphics
internal import NucleusRendering
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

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

    /// Each scrolled frame rasterizes the dense rows it exposes and no others,
    /// or no simple row at all, draws nothing outside the list, and shows what
    /// drawing it whole would.
    @Test(arguments: [false, true])
    func gpuHeadless_aScrolledListPaintsOnlyItsExposedRows(dense: Bool) throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try store.ingest(Self.scene()).get()
        let target = RenderTargetAssembly.make(
            .init(
                outputId: 1, logicalRect: .init(width: 160, height: 160),
                pixelSize: .init(width: Self.side, height: Self.side), fractionalScale: 1))
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "ScrolledListTests"
        ) { _, context, _ in
            let resolver = TestFrameResourceResolver()
            resolver.paintContents[PaintContentHandle(raw: 1)] = Self.paint(
                0.1, width: Float(Self.side), height: Float(Self.side))
            for row in 0..<Self.rowTotal {
                resolver.paintContents[PaintContentHandle(raw: Self.rowID(row))] = Self.paint(
                    0.2 + Float(row) / 60, width: Float(Self.clip.width),
                    height: Float(Self.rowHeight),
                    commands: dense ? DirectPainting.maximumCommands + 1 : 1)
            }
            func makeDriver() throws -> FrameDriver {
                try requireValue(
                    unsafe FrameDriver(
                        context: context, resourceHost: SwiftResourceHost(),
                        wakeSink: RendererTestWakeSink()), "no frame driver")
            }
            let scrolling = try makeDriver()
            defer { scrolling.shutdown() }
            let whole = try makeDriver()
            defer { whole.shutdown() }
            var serial: UInt64 = 0
            func draw(_ driver: FrameDriver, _ snapshot: RenderSnapshot, full: Bool) throws -> (
                pixels: [UInt8], damage: FrameDamage, painted: UInt64
            ) {
                serial += 1
                let surface = unsafe driver.recorder.makeOffscreenSurface(
                    Int32(Self.side), Int32(Self.side), .standard)
                let frame = driver.prepare(
                    FramePlanRequest(
                        snapshot: snapshot, damage: snapshot.damage, target: target,
                        frame: FrameInfo(outputId: 1, frameSerial: serial, fullDamage: full)),
                    content: resolver)
                let result = try unsafe requireValue(
                    driver.render(frame, into: surface, resolver: resolver) { recording, _ in
                        unsafe context.submitAsync(recording, serial)
                    }, "frame \(serial) failed")
                try requireTrue(result.submitted, "frame \(serial) was not submitted")
                driver.commitSubmittedSnapshot(output: 1)
                try requireTrue(
                    unsafe waitForGraphiteSerial(context: context, serial: serial),
                    "frame \(serial) did not complete")
                let pixels = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "no readback")
                return (pixels, frame.damage, driver.producer.drainStats().paintRepaint)
            }

            // A slow drag, a fling, a reversal and a jump to rows never shown.
            let list = Region(Self.clip)
            var shown = Set<Int>()
            for (step, offset) in [0, 5, 15, 25, 65, 145, 100, 600].enumerated() {
                var scrolled = LayerPropertyUpdate(nodeId: 3)
                scrolled.position = Point2D(x: 0, y: Float(-offset))
                var transaction = Transaction(contextId: compositorContextId)
                transaction.propertyUpdates = [scrolled]
                try store.ingest(transaction).get()
                let snapshot = try requireValue(store.publish(), "no room for the scene")
                store.markPresented()
                let frame = try draw(scrolling, snapshot, full: false)
                let expected = try draw(whole, snapshot, full: true)

                let last = (offset + Int(Self.clip.height) - 1) / Self.rowHeight
                let visible = Set((offset / Self.rowHeight)...last)
                let exposed = visible.subtracting(shown)
                #expect(
                    frame.painted == UInt64(dense ? exposed.count : 0), "scrolled to \(offset)")
                #expect(
                    scrolling.producer.cachedTextureCount
                        == (dense ? shown.union(visible).count : 0))
                if step > 0 {
                    #expect(!frame.damage.full)
                    #expect(
                        frame.damage.repair.subtracting(list).isEmpty,
                        "drew outside the list at \(offset)")
                }
                #expect(
                    zip(frame.pixels, expected.pixels).allSatisfy {
                        abs(Int($0) - Int($1)) <= 1
                    }, "differs from a whole frame at \(offset)")
                shown.formUnion(visible)
            }
        }
    }
}
