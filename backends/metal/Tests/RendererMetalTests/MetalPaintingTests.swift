#if canImport(Metal)
import Metal
import NucleusGraphics
import NucleusRendering
import NucleusTypography
import RenderModel
@testable import Renderer
import RendererMetal
import RendererMetalTestSupport
import Testing
import TextBackend

private struct IgnoredWakeSink: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

private let side = 256

/// Paintings drawn where they are shown, and large ones kept in tiles, hold on
/// Metal what drawing each through a texture of its own gives.
@MainActor
@Suite struct MetalPaintingTests {

    private struct Layer {
        var paint: UInt64
        var x: Float
        var y: Float
        var width: Float
        var height: Float
        var opacity: Float = 1
        var radius: Float = 0
    }

    private static func fill(
        _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ color: Color,
        kind: PaintCommandKind = .rect
    ) -> PaintCommand {
        PaintCommand(kind: kind, x: x, y: y, w: w, h: h, radius: 6, color: color)
    }

    /// A render core of its own and the offscreen output it draws.
    @MainActor private struct Stage {
        let host = SwiftResourceHost()
        let core: RenderCore<MetalRenderGPU>
        let scene: ScenePublisher<MetalRenderGPU>
        let presenter: MetalOffscreenPresenter

        init() throws {
            let device = try #require(MTLCreateSystemDefaultDevice())
            let gpu = try #require(MetalRenderGPU(device: device))
            core = try #require(
                RenderCore(gpu: gpu, resourceHost: host, asyncRenderWakeSink: IgnoredWakeSink()))
            scene = ScenePublisher(
                store: RetainedTreeStore(resourceHost: host), core: core, wake: IgnoredWakeSink())
            presenter = try #require(
                MetalOffscreenPresenter(gpu: gpu, width: side, height: side))
            core.attachOutputGeometry(
                outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: Double(side),
                logicalHeight: Double(side), pixelWidth: UInt32(side), pixelHeight: UInt32(side),
                fractionalScale: 1)
        }

        /// What the output shows once `transaction` is drawn.
        func show(_ transaction: Transaction) throws -> [UInt8] {
            try scene.store.ingest(transaction).get()
            try #require(scene.renderReady(backend: presenter))
            presenter.waitForPresentation()
            let texture = try #require(presenter.presentedTexture)
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            pixels.withUnsafeMutableBytes {
                unsafe texture.getBytes(
                    $0.baseAddress!, bytesPerRow: side * 4,
                    from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
            }
            return pixels
        }

        /// How many textures the paintings hold.
        var textures: Int {
            get throws { try #require(core.frameDriver).producer.cachedTextureCount }
        }
    }

    private static func layer(
        _ id: UInt64, _ content: PaintContentHandle?, x: Float, y: Float, w: Float, h: Float
    ) -> LayerCreated {
        var created = LayerCreated(
            nodeId: id, kind: .container, position: Point2D(x: x, y: y),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: w, h: h))
        if let content { created.initialContent = .paint(content) }
        return created
    }

    /// Draw `layers` on a stage of their own.
    private func draw(
        _ layers: [Layer], painting contents: [UInt64: [PaintCommand]]
    ) throws -> (pixels: [UInt8], textures: Int) {
        let stage = try Stage()
        var transaction = Transaction(contextId: compositorContextId)
        for (index, layer) in layers.enumerated() {
            let id = UInt64(index + 1)
            let commands = try #require(contents[layer.paint])
            transaction.created.append(
                Self.layer(
                    id,
                    stage.host.paintContents.register(
                        commands, width: layer.width, height: layer.height),
                    x: layer.x, y: layer.y, w: layer.width, h: layer.height))
            transaction.inserted.append(LayerInserted(nodeId: id, parentId: 0, index: .max))
            var update = LayerPropertyUpdate(nodeId: id)
            update.opacity = layer.opacity
            update.cornerRadii = Float4(layer.radius, layer.radius, layer.radius, layer.radius)
            transaction.propertyUpdates.append(update)
        }
        return (try stage.show(transaction), try stage.textures)
    }

    private func differing(_ a: [UInt8], _ b: [UInt8]) -> Int {
        zip(a, b).count { abs(Int($0) - Int($1)) > 2 }
    }

    @Test func aLauncherNeedsTexturesOnlyWhereItsDrawingsAreIsolated() throws {
        let texts = TextSystem()
        try #require(SkiaTextLayoutBackend.install(in: texts))
        let layout = try #require(
            SkiaTextLayoutBackend().createLayout(
                AttributedText(runs: [TextRun(text: "Agfy", font: Font(pointSize: 12))]),
                containerWidth: 40, paragraphStyle: ParagraphStyle(), scale: 1))
        defer { SkiaTextLayoutBackend().releaseLayout(layout.handle) }
        var label = PaintCommand(kind: .textLayout, x: 6, y: 28, w: 40, h: 16)
        label.color = Color(r: 0.9, g: 0.8, b: 0.4, a: 1)
        label.textLayoutHandle = layout.handle.rawValue
        label.overridesForeground = true
        let contents: [UInt64: [PaintCommand]] = [
            1: [Self.fill(0, 0, 256, 256, Color(r: 0.1, g: 0.15, b: 0.3, a: 1))],
            2: [
                Self.fill(
                    2.4, 3.3, 40.2, 38.7, Color(r: 0.3, g: 0.5, b: 0.4, a: 0.9), kind: .roundedRect),
                label,
            ],
            3: [
                Self.fill(4, 4, 12, 40, Color(r: 0.7, g: 0.3, b: 0.8, a: 0.8)),
                Self.fill(28, 4, 12, 40, Color(r: 0.3, g: 0.7, b: 0.8, a: 0.8), kind: .roundedRect),
            ],
        ]
        var layers = [Layer(paint: 1, x: 0, y: 0, width: 256, height: 256)]
        for index in 0..<25 {
            layers.append(
                Layer(
                    paint: UInt64(2 + index % 2), x: Float(index % 5 * 48 + 8),
                    y: Float(index / 5 * 48 + 8), width: 48, height: 48,
                    opacity: index == 7 || index == 12 ? 0.6 : 1, radius: index == 18 ? 14 : 0))
        }
        let unseen = Self.fill(0, 0, 1, 1, Color(r: 0, g: 0, b: 0, a: 0))
        let inPlace = try draw(layers, painting: contents)
        let textured = try draw(
            layers,
            painting: contents.mapValues {
                $0 + Array(repeating: unseen, count: DirectPainting.maximumCommands)
            })
        // The faded and the rounded tile that cover themselves.
        #expect(inPlace.textures == 2)
        #expect(textured.textures == 26)
        #expect(differing(inPlace.pixels, textured.pixels) == 0)
    }

    @Test func aLargePaintingShowsNoSeamBetweenItsTiles() throws {
        let even = Self.fill(0, 0, 3000, 2500, Color(r: 0.2, g: 0.6, b: 0.4, a: 1))
        var squares = [even]
        for index in 0..<16 {
            squares.append(
                Self.fill(
                    Float(890 + index % 4 * 70), Float(940 + index / 4 * 70), 61, 57,
                    Color(r: Float(index) / 16, g: 0.4, b: 0.7, a: 0.8), kind: .roundedRect))
        }
        let unseen = Self.fill(0, 0, 1, 1, Color(r: 0, g: 0, b: 0, a: 0))
        let padding = Array(repeating: unseen, count: DirectPainting.maximumCommands)
        let place = Layer(paint: 1, x: -900, y: -950, width: 3000, height: 2500)
        let tiled = try draw([place], painting: [1: squares + padding])
        let whole = try draw([place], painting: [1: squares])
        #expect(tiled.textures == 4)
        #expect(whole.textures == 0)
        #expect(differing(tiled.pixels, whole.pixels) == 0)

        var between = place
        between.x = -900.4
        between.y = -950.7
        between.opacity = 0.5
        let faded = try draw([between], painting: [1: [even] + padding])
        #expect(faded.textures == 4)
        let first = Array(faded.pixels[0..<4])
        #expect(first[1] > 60 && first[1] < 90)
        #expect(
            stride(from: 0, to: faded.pixels.count, by: 4).allSatisfy { at in
                (0..<4).allSatisfy { abs(Int(faded.pixels[at + $0]) - Int(first[$0])) <= 1 }
            }, "a seam shows")
    }

    /// Rows of a list in a clip, scrolled to `offset`.
    private func list(on stage: Stage, offset: Float, dense: Bool) -> Transaction {
        var transaction = Transaction(contextId: compositorContextId)
        func add(_ layer: LayerCreated, to parent: UInt64) {
            transaction.created.append(layer)
            transaction.inserted.append(
                LayerInserted(nodeId: layer.nodeId, parentId: parent, index: .max))
        }
        add(Self.layer(2, nil, x: 20, y: 30, w: 200, h: 160), to: 0)
        var clipped = LayerPropertyUpdate(nodeId: 2)
        clipped.clip = .some(
            RenderClip(
                rect: (0, 0, 200, 160), radii: (0, 0, 0, 0), antiAlias: false,
                transform: .identity))
        transaction.propertyUpdates = [clipped]
        add(Self.layer(3, nil, x: 0, y: -offset, w: 200, h: 1200), to: 2)
        let unseen = Self.fill(0, 0, 1, 1, Color(r: 0, g: 0, b: 0, a: 0))
        for row in 0..<40 {
            var commands = [
                Self.fill(0, 0, 200, 30, Color(r: 0.2 + Float(row) / 60, g: 0.3, b: 0.4, a: 1)),
                Self.fill(5, 5, 20, 20, Color(r: 0.8, g: 0.7, b: 0.2, a: 1), kind: .roundedRect),
            ]
            if dense {
                commands += Array(repeating: unseen, count: DirectPainting.maximumCommands)
            }
            add(
                Self.layer(
                    UInt64(100 + row),
                    stage.host.paintContents.register(commands, width: 200, height: 30),
                    x: 0, y: Float(row * 30), w: 200, h: 30), to: 3)
        }
        return transaction
    }

    @Test(arguments: [false, true])
    func aScrolledListShowsWhatDrawingItWholeWould(dense: Bool) throws {
        let scrolling = try Stage()
        _ = try scrolling.show(list(on: scrolling, offset: 0, dense: dense))
        // A slow drag, a fling, a reversal and a jump to rows never shown.
        for offset: Float in [5, 15.5, 65, 145.25, 100, 900] {
            var update = LayerPropertyUpdate(nodeId: 3)
            update.position = Point2D(x: 0, y: -offset)
            var transaction = Transaction(contextId: compositorContextId)
            transaction.propertyUpdates = [update]
            let scrolled = try scrolling.show(transaction)
            let fresh = try Stage()
            let whole = try fresh.show(list(on: fresh, offset: offset, dense: dense))
            #expect(differing(scrolled, whole) == 0, "scrolled to \(offset)")
        }
        #expect(try (scrolling.textures > 0) == dense)
    }

    /// Shapes beyond what is drawn in place, one of them at `shift`.
    private static func illustration(shift: Float) -> [PaintCommand] {
        var commands = [fill(0, 0, 160, 160, Color(r: 0.1, g: 0.3, b: 0.3, a: 1))]
        for index in 0..<40 {
            commands.append(
                fill(
                    Float(index % 8 * 20) + 1.5, Float(index / 8 * 20) + 2.5, 15, 15,
                    Color(r: Float(index) / 40, g: 0.5, b: 0.6, a: 0.8), kind: .roundedRect))
        }
        commands.append(
            fill(10 + shift, 120, 24, 24, Color(r: 0.9, g: 0.6, b: 0.1, a: 0.9), kind: .roundedRect)
        )
        return commands
    }

    @Test func aMovingIllustrationShowsWhatDrawingItWholeWould() throws {
        func scene(on stage: Stage, at step: Int) -> Transaction {
            var transaction = Transaction(contextId: compositorContextId)
            transaction.created = [
                Self.layer(
                    1,
                    stage.host.paintContents.register(
                        Self.illustration(shift: Float(step) * 7), width: 160, height: 160),
                    x: 20 + Float(step) * 3.4, y: 30 + Float(step) * 1.7, w: 160, h: 160)
            ]
            transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
            return transaction
        }
        let moving = try Stage()
        _ = try moving.show(scene(on: moving, at: 0))
        for step in 1...6 {
            var update = LayerPropertyUpdate(nodeId: 1)
            update.position = Point2D(x: 20 + Float(step) * 3.4, y: 30 + Float(step) * 1.7)
            update.content = .paint(
                moving.host.paintContents.register(
                    Self.illustration(shift: Float(step) * 7), width: 160, height: 160))
            update.contentDamage = [
                RenderRect(x: 10 + Float(step - 1) * 7, y: 120, w: 31, h: 24)
            ]
            var transaction = Transaction(contextId: compositorContextId)
            transaction.propertyUpdates = [update]
            let moved = try moving.show(transaction)
            let fresh = try Stage()
            #expect(differing(moved, try fresh.show(scene(on: fresh, at: step))) == 0, "\(step)")
            #expect(try moving.textures == 1)
        }
    }
}
#endif
