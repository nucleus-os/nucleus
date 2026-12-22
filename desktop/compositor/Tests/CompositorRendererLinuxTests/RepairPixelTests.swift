import FramePlanning
import NucleusGraphics
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

/// A composition repaired frame after frame holds what drawing each frame
/// whole gives, through moves, reorders, fades, new client content and
/// backdrops over backdrops.
@MainActor
@Suite struct RepairPixelTests {
    private nonisolated static let side: UInt32 = 160
    private static let layers: ClosedRange<UInt64> = 1...12
    private nonisolated static let client: UInt32 = 5

    private struct Random {
        var state: UInt64
        mutating func next(_ bound: UInt64) -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (state >> 33) % bound
        }
    }

    /// Fills, shadows, client content, two kinds of blur and nested layers,
    /// overlapping one another.
    private static func scene() -> Transaction {
        var transaction = Transaction(contextId: compositorContextId)
        for id in layers {
            var layer = LayerCreated(
                nodeId: id, kind: .container,
                position: Point2D(x: Float(id * 37 % 110), y: Float(id * 23 % 110)),
                anchorPoint: Point2D(), bounds: Bounds(w: 46, h: 40))
            var style = LayerPropertyUpdate(nodeId: id)
            switch id % 4 {
            case 0:
                layer.backdropAttachment = BackdropAttachment(
                    materialRole: .default, clearBlurSigma: id == 8 ? 3 : nil,
                    blendingMode: .behindWindow, state: .active,
                    appearance: .auto, emphasized: false, mask: .none,
                    shape: .rect((0, 0, 46, 40)))
            case 1:
                layer.visualStyle = VisualStyle(
                    backgroundColor: Color(r: Float(id) / 12, g: 0.7, b: 0.2, a: 0.8),
                    shadow: LayerShadow(
                        offsetX: 3, offsetY: 4, blurRadius: 6,
                        color: Color(r: 0, g: 0, b: 0, a: 0.6)))
                style.cornerRadii = (6, 2, 9, 4)
            case 2:
                layer.visualStyle = VisualStyle(
                    backgroundColor: Color(r: 0.9, g: Float(id) / 14, b: 0.3, a: 1))
            default:
                layer.initialContent = .external(ClientSurfaceID(raw: client))
            }
            transaction.created.append(layer)
            transaction.inserted.append(
                LayerInserted(nodeId: id, parentId: id > 9 ? id - 8 : 0, index: .max))
            transaction.propertyUpdates.append(style)
        }
        return transaction
    }

    private static func edit(_ step: Int, _ random: inout Random) -> Transaction {
        var transaction = Transaction(contextId: compositorContextId)
        let id = 1 + random.next(12)
        var update = LayerPropertyUpdate(nodeId: id)
        switch random.next(6) {
        case 0, 1:
            update.position = Point2D(
                x: Float(random.next(560)) / 4 - 10, y: Float(random.next(560)) / 4 - 10)
        case 2: update.opacity = Float(random.next(5)) / 4
        case 3:
            transaction.detached = [LayerDetached(nodeId: id)]
            transaction.inserted = [
                LayerInserted(
                    nodeId: id, parentId: id > 9 ? id - 8 : 0,
                    index: random.next(2) == 0 ? 0 : .max)
            ]
        case 4: update.bounds = Bounds(w: Float(8 + random.next(60)), h: Float(8 + random.next(50)))
        default:
            // New pixels in the client surface, for every layer showing it.
            transaction.propertyUpdates = ([3, 7, 11] as [UInt64]).map { layer in
                var update = LayerPropertyUpdate(nodeId: layer)
                update.content = .external(ClientSurfaceID(raw: client))
                // The image fills the layer, whatever size it has now.
                update.contentDamage = [RenderRect(x: 0, y: 0, w: 100, h: 100)]
                return update
            }
            return transaction
        }
        transaction.propertyUpdates = [update]
        return transaction
    }

    @Test(arguments: 1...12 as ClosedRange<UInt64>)
    func gpuHeadless_aRepairedFrameMatchesOneDrawnWhole(seed: UInt64) throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try store.ingest(Self.scene()).get()
        let target = RenderTargetAssembly.make(
            .init(
                outputId: 1, logicalRect: .init(width: 128, height: 128),
                pixelSize: .init(width: Self.side, height: Self.side), fractionalScale: 1.25))
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "RepairPixelTests"
        ) { _, context, _ in
            func makeDriver() throws -> FrameDriver {
                try requireValue(
                    unsafe FrameDriver(
                        context: context, resourceHost: SwiftResourceHost(),
                        wakeSink: RendererTestWakeSink()), "no frame driver")
            }
            let repairing = try makeDriver()
            defer { repairing.shutdown() }
            let whole = try makeDriver()
            defer { whole.shutdown() }
            var serial: UInt64 = 0
            func pixels(
                _ driver: FrameDriver, _ snapshot: RenderSnapshot, gray: UInt8, full: Bool
            ) throws -> (pixels: [UInt8], damage: FrameDamage) {
                serial += 1
                let source = [UInt8](repeating: 255, count: 16 * 16 * 4).enumerated().map {
                    $0.offset % 4 == 3 ? 255 : gray &+ UInt8($0.offset % 4 * 20)
                }
                let resolver = TestFrameResourceResolver()
                let decoded = nucleus.skia.makeRasterImageRGBA(16, 16, source.span)
                unsafe resolver.textures[
                    PlanTextureReference(
                        role: .content, handle: PlanTextureHandle(raw: UInt64(Self.client)))] =
                    unsafe driver.recorder.makeTextureImage(decoded)
                let surface = unsafe driver.recorder.makeOffscreenSurface(
                    Int32(Self.side), Int32(Self.side), .standard)
                let frame = driver.prepare(
                    FrameDriver.FramePlanRequest(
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
                return (
                    try requireValue(
                        unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                        "no readback"), frame.damage
                )
            }

            var random = Random(state: seed)
            var gray: UInt8 = 40
            var partial = 0
            for step in 0..<40 {
                if step > 0 {
                    let edit = Self.edit(step, &random)
                    if edit.propertyUpdates.contains(where: { $0.contentDamage != nil }) {
                        gray = UInt8(40 + step * 3)
                    }
                    try store.ingest(edit).get()
                }
                let snapshot = try requireValue(store.publish(), "no room for the scene")
                store.markPresented()
                let repaired = try pixels(repairing, snapshot, gray: gray, full: false)
                let expected = try pixels(whole, snapshot, gray: gray, full: true)
                if !repaired.damage.full { partial += 1 }
                let wrong = zip(repaired.pixels, expected.pixels).enumerated().filter {
                    abs(Int($0.element.0) - Int($0.element.1)) > 1
                }.map(\.offset)
                if let first = wrong.first {
                    let pixel = first / 4
                    Issue.record(
                        """
                        seed \(seed) step \(step): \(wrong.count) channels differ, first at \
                        (\(pixel % Int(Self.side)), \(pixel / Int(Self.side))): \
                        \(repaired.pixels[first]) for \(expected.pixels[first]); repaired \
                        \(repaired.damage.repair.rectangles)
                        """)
                    return
                }
            }
            #expect(partial > 20, "only \(partial) frames were repaired in part")
        }
    }
}
