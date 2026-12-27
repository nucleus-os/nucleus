import FrameExecution
import FramePlanning
import NucleusGraphics
internal import NucleusRendering
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

/// A painting far larger than its output is kept in tiles: only those shown,
/// with no seam between them, and only those a change reaches are drawn again.
@MainActor
@Suite struct LargePaintingTests {
    private nonisolated static let side: UInt32 = 256
    private nonisolated static let width: Float = 3000
    private nonisolated static let height: Float = 2500

    /// Squares of many shades over an even background; `mark` recolors the
    /// one at the painting's corner of four tiles.
    private nonisolated static func content(squares: Bool, mark: Float = 0.5)
        -> PaintContentStore.Content
    {
        var commands = [
            PaintCommand(
                kind: .rect, x: 0, y: 0, w: width, h: height,
                color: Color(r: 0.2, g: 0.6, b: 0.4, a: 1))
        ]
        for row in 0..<64 {
            for column in 0..<64 {
                let shade = squares ? Float((row * 7 + column * 3) % 16) / 16 : 0
                commands.append(
                    PaintCommand(
                        kind: .roundedRect, x: Float(column * 40) + 3.5, y: Float(row * 36) + 2.5,
                        w: 31, h: 29, radius: 6,
                        color: Color(r: shade, g: 0.4, b: 1 - shade, a: squares ? 0.8 : 0)))
            }
        }
        commands.append(
            PaintCommand(
                kind: .rect, x: 1100, y: 1100, w: 20, h: 20,
                color: Color(r: mark, g: 0, b: 0, a: squares ? 1 : 0)))
        return .init(commands: commands, width: width, height: height)
    }

    @Test func gpuHeadless_aLargePaintingIsKeptInTheTilesItShows() throws {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var created = Transaction(contextId: compositorContextId)
        var layer = FrameDriverTests.layer(1, x: 0, y: 0, w: Self.width, h: Self.height)
        layer.initialContent = .paint(PaintContentHandle(raw: 1))
        created.created = [layer]
        created.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        try store.ingest(created).get()
        let target = RenderTargetAssembly.make(
            .init(
                outputId: 1, logicalRect: .init(width: 256, height: 256),
                pixelSize: .init(width: Self.side, height: Self.side), fractionalScale: 1))
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "LargePaintingTests"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context, resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()), "no frame driver")
            defer { driver.shutdown() }
            let resolver = TestFrameResourceResolver()
            resolver.paintContents = [
                PaintContentHandle(raw: 1): Self.content(squares: true),
                PaintContentHandle(raw: 2): Self.content(squares: true, mark: 0.9),
                PaintContentHandle(raw: 3): Self.content(squares: false),
            ]
            var serial: UInt64 = 0
            func finish(_ surface: nucleus.skia.Surface) throws -> [UInt8] {
                try requireTrue(
                    unsafe waitForGraphiteSerial(context: context, serial: serial),
                    "\(serial) did not complete")
                return try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "no readback")
            }
            @MainActor func show(_ change: (inout LayerPropertyUpdate) -> Void) throws -> [UInt8] {
                var update = LayerPropertyUpdate(nodeId: 1)
                change(&update)
                var transaction = Transaction(contextId: compositorContextId)
                transaction.propertyUpdates = [update]
                try store.ingest(transaction).get()
                let snapshot = try requireValue(store.publish(), "no room for the scene")
                store.markPresented()
                serial += 1
                let surface = unsafe driver.recorder.makeOffscreenSurface(
                    Int32(Self.side), Int32(Self.side), .standard)
                let frame = driver.prepare(
                    FramePlanRequest(
                        snapshot: snapshot, damage: snapshot.damage, target: target,
                        frame: FrameInfo(outputId: 1, frameSerial: serial)), content: resolver)
                let result = try unsafe requireValue(
                    driver.render(frame, into: surface, resolver: resolver) { recording, _ in
                        unsafe context.submitAsync(recording, serial)
                    }, "frame \(serial) failed")
                try requireTrue(result.submitted, "frame \(serial) was not submitted")
                driver.commitSubmittedSnapshot(output: 1)
                return try unsafe finish(surface)
            }
            /// The painting's own commands, drawn with its origin at `x`, `y`.
            func reference(_ paint: UInt64, x: Float, y: Float) throws -> [UInt8] {
                serial += 1
                let recorder = unsafe context.makeRecorder()
                let surface = unsafe recorder.makeOffscreenSurface(
                    Int32(Self.side), Int32(Self.side), .standard)
                let canvas = unsafe surface.getCanvas()
                var black = nucleus.skia.Color()
                black.a = 1
                unsafe canvas.clear(black)
                let place: [Float] = [1, 0, x, 0, 1, y, 0, 0, 1]
                unsafe canvas.concat(place.span)
                let content = try requireValue(
                    resolver.paintContents[PaintContentHandle(raw: paint)], "no painting")
                unsafe PaintRasterizer.draw(
                    commands: content.commands, payload: [], onto: canvas, scaleX: 1, scaleY: 1,
                    resolveImage: { _ in nil }, resolveEffect: { _ in nil })
                let recording = unsafe recorder.snapRecording()
                try requireTrue(
                    unsafe context.submitAsync(recording, serial).isOk(), "no reference")
                return try unsafe finish(surface)
            }
            func matches(_ a: [UInt8], _ b: [UInt8]) -> Bool {
                zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 2 }
            }

            // The corner four tiles share.
            let corner = try show { $0.position = Point2D(x: -900, y: -950) }
            #expect(driver.producer.cachedTextureCount == 4)
            #expect(driver.producer.drainStats().paintRepaint == 4)
            #expect(matches(corner, try reference(1, x: -900, y: -950)))

            // A move among the same tiles draws none of them again.
            let moved = try show { $0.position = Point2D(x: -930, y: -940) }
            #expect(driver.producer.drainStats().paintRepaint == 0)
            #expect(matches(moved, try reference(1, x: -930, y: -940)))

            // A change draws the tile it is in, and the others pass to the new
            // painting as they are.
            let changed = try show {
                $0.content = .paint(PaintContentHandle(raw: 2))
                $0.contentDamage = [RenderRect(x: 1100, y: 1100, w: 20, h: 20)]
            }
            let work = driver.producer.drainStats()
            #expect(work.paintRepaint == 1)
            #expect(work.paintPartialRepaint == 1)
            #expect(driver.producer.cachedTextureCount == 4)
            #expect(matches(changed, try reference(2, x: -930, y: -940)))

            // Tiles no longer shown are released.
            let away = try show { $0.position = Point2D(x: -2200, y: -100) }
            #expect(driver.producer.cachedTextureCount == 1)
            #expect(matches(away, try reference(2, x: -2200, y: -100)))

            // An even, faded painting between pixels shows no seam.
            let faded = try show {
                $0.position = Point2D(x: -900.4, y: -950.7)
                $0.content = .paint(PaintContentHandle(raw: 3))
                $0.opacity = 0.5
            }
            #expect(driver.producer.cachedTextureCount == 4)
            let first = Array(faded[0..<4])
            #expect(first[1] > 60 && first[1] < 90)
            #expect(
                stride(from: 0, to: faded.count, by: 4).allSatisfy { at in
                    (0..<4).allSatisfy { abs(Int(faded[at + $0]) - Int(first[$0])) <= 1 }
                }, "a seam shows")
        }
    }
}
