#if canImport(Metal)
import EncodedImageTestSupport
import Foundation
import FrameExecution
import Metal
import BitmeadowGraphics
import BitmeadowRendering
import BitmeadowTypography
@testable import PaintingMetal
import RenderModel
@testable import Renderer
import RendererMetal
import RendererMetalTestSupport
import SkiaGraphiteBridge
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
    @Test func aResizeReusesMemoryAndKeepsTheExactImage() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let storage = ImageStorage(limits: .init(budget: 64 << 20, ceiling: 64 << 20))
        let memory = CompositionMemory(device: device, storage: storage)
        let size = CompositionFormat(width: 512, height: 512, range: .standard)
        let (current, lease) = try #require(memory.replacement(size))
        let bytes = try #require(current.heap?.size)
        let first = try autoreleasepool {
            let (old, oldLease) = try #require(memory.replacement(size))
            let heap = try #require(old.heap)
            storage.settle(submitted: 1)
            try #require(memory.recycle(old, lease: oldLease, after: current))
            memory.settle(keeping: true)
            #expect(storage.bytes(of: .spare) == UInt64(heap.size))
            #expect(storage.takenBytes == UInt64(bytes + heap.size))
            storage.finished(through: 1)
            return heap
        }
        let slightlySmaller = CompositionFormat(width: 503, height: 499, range: .standard)
        let (resized, second) = try #require(memory.replacement(slightlySmaller))
        #expect(resized.heap === first)
        #expect(resized.width == 503 && resized.height == 499 && resized.pixelFormat == .bgra8Unorm)
        #expect(storage.bytes(of: .spare) == 0 && storage.takenImages == 2)
        try #require(memory.recycle(current, lease: lease, after: resized))
        memory.settle(keeping: true)
        storage.settle(submitted: 2)
        storage.finished(through: 2)
        memory.settle(keeping: true)
        #expect(storage.takenBytes == UInt64(first.size))
        storage.release(second)
        #expect(storage.takenBytes == 0)
    }

    @Test func aResizeRespectsPressureAndReferencesBeyondRetirement() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let storage = ImageStorage(limits: .init(budget: 64 << 20, ceiling: 64 << 20))
        let memory = CompositionMemory(device: device, storage: storage)
        let size = CompositionFormat(width: 384, height: 256, range: .extended)
        let (old, a) = try #require(memory.replacement(size))
        let (current, b) = try #require(memory.replacement(size))
        storage.settle(submitted: 1)
        storage.finished(through: 1)
        try #require(memory.recycle(old, lease: a, after: current))
        memory.settle(keeping: true)
        let (third, c) = try #require(memory.replacement(size))
        #expect(third.heap !== old.heap)
        #expect(third.pixelFormat == .rgba16Float)
        try #require(memory.recycle(current, lease: b, after: third))
        storage.relieve()
        #expect(storage.bytes(of: .spare) == 0 && storage.takenImages == 1)
        memory.trim()
        storage.settle(submitted: nil)
        storage.release(c)
        #expect(storage.takenBytes == 0)
        let large = CompositionFormat(width: 2048, height: 2048, range: .standard)
        #expect(memory.replacement(large) == nil)
        #expect(storage.takenBytes == 0 && storage.shortages == 0)
    }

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
                RenderCore(
                    gpu: gpu, resourceHost: host, asyncRenderWakeSink: IgnoredWakeSink(),
                    makeComposer: { MetalFrameComposer($0, $1) }))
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
            return try pixels()
        }

        func pixels() throws -> [UInt8] {
            let texture = try #require(presenter.presentedTexture)
            return Self.read(texture)
        }

        static func read(_ texture: any MTLTexture) -> [UInt8] {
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
            get throws {
                try #require(core.composer as? MetalFrameComposer).stores.paintings.count
            }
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

    /// Graphite and the composer each smooth the pixel where two edges meet in
    /// their own way, by this much at most.
    private static let corner = 16

    private func differing(_ a: [UInt8], _ b: [UInt8], beyond tolerance: Int = 2) -> Int {
        zip(a, b).count { abs(Int($0) - Int($1)) > tolerance }
    }

    private func withLabel(_ body: (PaintCommand) throws -> Void) throws {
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
        try body(label)
    }

    private static let unseen = fill(0, 0, 1, 1, Color(r: 0, g: 0, b: 0, a: 0))

    /// Each label is drawn together with `others`.
    private func labels(
        on stage: Stage, first: PaintCommand, neighbor: PaintCommand? = nil,
        with others: [PaintCommand] = []
    ) -> Transaction {
        var transaction = Transaction(contextId: compositorContextId)
        let paint = stage.host.paintContents.register([first] + others, width: 48, height: 48)
        if let neighbor {
            let other = stage.host.paintContents.register(
                [neighbor] + others, width: 48, height: 48)
            transaction.created = [
                Self.layer(1, paint, x: 16, y: 16, w: 48, h: 48),
                Self.layer(2, other, x: 96, y: 16, w: 48, h: 48),
            ]
            transaction.inserted = [
                LayerInserted(nodeId: 1, parentId: 0, index: 0),
                LayerInserted(nodeId: 2, parentId: 0, index: 1),
            ]
        } else {
            var edit = LayerPropertyUpdate(nodeId: 1)
            edit.content = .paint(paint)
            transaction.propertyUpdates = [edit]
        }
        return transaction
    }

    @Test func sharedLabelClipsAtEachRoundedEdge() throws {
        try withLabel { label in
            @MainActor func render(_ commands: [PaintCommand]) throws -> [UInt8] {
                let stage = try Stage()
                let paint = stage.host.paintContents.register(commands, width: 23.5, height: 48)
                var transaction = Transaction(contextId: compositorContextId)
                transaction.created = [
                    Self.layer(1, paint, x: 16, y: 16, w: 24, h: 48),
                    Self.layer(2, paint, x: 96, y: 16, w: 23, h: 48),
                ]
                transaction.inserted = [
                    LayerInserted(nodeId: 1, parentId: 0, index: 0),
                    LayerInserted(nodeId: 2, parentId: 0, index: 1),
                ]
                let pixels = try stage.show(transaction)
                let composer = try #require(stage.core.composer as? MetalFrameComposer)
                #expect((composer.painted == 0) == (commands.count == 1))
                return pixels
            }
            let shared = try render([label])
            let isolated = try render([label, Self.unseen])
            #expect(shared.contains { $0 > 100 && $0 < 255 })
            #expect(differing(shared, isolated) == 0)
        }
    }

    @Test func editingOneLabelKeepsItsNeighborAndMovingItNeedsNoPaint() throws {
        try withLabel(checkLabels)
    }

    private func checkLabels(_ label: PaintCommand) throws {
        let stage = try Stage()
        let composer = try #require(stage.core.composer as? MetalFrameComposer)
        var display = OutputColorState.sRGBDefault
        display.primaries = .displayP3
        stage.core.setOutputColor(outputID: 1, color: display, targetBits: 8)
        func tile(_ pixels: [UInt8], at x: Int) -> [UInt8] {
            (16..<64).flatMap { y in
                let start = (y * side + x) * 4
                return pixels[start..<(start + 48 * 4)]
            }
        }
        let first = try stage.show(labels(on: stage, first: label, neighbor: label))
        let serial = composer.composed
        // Graphite has nothing to submit for a label.
        #expect(serial > 0 && composer.painted == 0)
        let bytes = composer.stores.storage.bytes(of: .painting)
        #expect(bytes > 0)
        #expect(composer.kept.history(of: 1).isIntact)
        var blue = label
        blue.color = Color(r: 0.1, g: 0.3, b: 1, a: 1)
        let second = try stage.show(labels(on: stage, first: blue))
        let edited = composer.composed
        #expect(edited > serial && composer.painted == 0)
        #expect(differing(tile(first, at: 16), tile(second, at: 16)) > 0)
        #expect(differing(tile(first, at: 96), tile(second, at: 96)) == 0)
        #expect(composer.stores.storage.bytes(of: .painting) == bytes)

        var move = LayerPropertyUpdate(nodeId: 1)
        move.position = Point2D(x: 176, y: 16)
        var transaction = Transaction(contextId: compositorContextId)
        transaction.propertyUpdates = [move]
        let third = try stage.show(transaction)
        #expect(composer.composed > edited && composer.painted == 0)
        #expect(differing(tile(second, at: 16), tile(third, at: 176)) == 0)
        #expect(differing(tile(first, at: 176), tile(third, at: 16)) == 0)
        #expect(stage.core.pollCompletedSubmissionSerial() == composer.composed)
    }

    /// What waits on the GPU while more edits are drawn.
    enum Held: CaseIterable {
        /// Graphite's paintings.
        case paintings
        /// The frames that show Graphite's paintings.
        case frames
        /// The frames that show labels the processor drew.
        case labelFrames
    }

    /// A frame shows what was painted for it, and nothing paints over what an
    /// earlier one still reads.
    @Test(arguments: Held.allCases)
    func queuedPageEditsPreserveTheLabelInEachFrame(held: Held) throws {
        try withLabel { try checkQueuedEdits($0, held: held) }
    }

    private func checkQueuedEdits(_ label: PaintCommand, held: Held) throws {
        // Anything beside a label has Graphite draw it.
        let others = held == .labelFrames ? [] : [Self.unseen]
        let stage = try Stage()
        let core = stage.core
        let composer = try #require(core.composer as? MetalFrameComposer)
        core.finishPipelineWarmup()
        let gate = try #require(core.gpu.device.makeSharedEvent())
        defer { gate.signaledValue = 1 }
        if held == .paintings {
            let barrier = try #require(core.gpu.graphiteQueue.makeCommandBuffer())
            barrier.encodeWaitForEvent(gate, value: 1)
            barrier.commit()
        } else {
            composer.queue.commands.waitForEvent(gate, value: 1)
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        var targets: [any MTLTexture] = []
        let colors = [Color(0, 0, 1, 1), Color(0, 1, 0, 1), Color(1, 0, 0, 1)]
        for color in colors {
            var changed = label
            changed.color = color
            let transaction = labels(
                on: stage, first: changed, neighbor: targets.isEmpty ? label : nil, with: others)
            try stage.scene.store.ingest(transaction).get()
            let scene = try #require(stage.scene.publish())
            let frame = try #require(core.prepareFrame(outputID: 1, adopted: scene, isWhole: true))
            let target = try #require(core.gpu.device.makeTexture(descriptor: descriptor))
            _ = try #require(core.recordFrame(frame, target: MetalFrameTarget(texture: target)))
            targets.append(target)
            #expect(composer.painted == (held == .labelFrames ? 0 : composer.composed))
            #expect(composer.stores.paintings.page(1) != nil)
            #expect(core.pollCompletedSubmissionSerial() == 0)
        }
        gate.signaledValue = 1
        core.gpu.waitForIdle()
        #expect(core.pollCompletedSubmissionSerial() == composer.composed)
        for (channel, target) in targets.enumerated() {
            let pixels = Stage.read(target)
            let starts = (16..<64).flatMap { y in (16..<64).map { (y * side + $0) * 4 } }
            #expect(starts.contains { pixels[$0 + channel] > 128 })
            for other in 0..<3 where other != channel {
                #expect(starts.allSatisfy { pixels[$0 + other] == 0 })
            }
        }
    }

    /// The processor and Graphite put the same glyphs in the same place, in
    /// opaque and translucent colors, and where the label itself is turned.
    @Test func theProcessorDrawsALabelAsGraphiteDoes() throws {
        try withLabel { label in
            var translucent = label
            translucent.color = Color(r: 0.9, g: 0.8, b: 0.4, a: 0.6)
            var turned = label
            turned.transform = PaintTransform(a: 0.8, b: 0.3, c: -0.3, d: 0.8, tx: 12, ty: -6)
            for label in [label, translucent, turned] {
                var shown: [[UInt8]] = []
                for others in [[], [Self.unseen]] {
                    let stage = try Stage()
                    let composer = try #require(stage.core.composer as? MetalFrameComposer)
                    shown.append(
                        try stage.show(
                            labels(on: stage, first: label, neighbor: label, with: others)))
                    #expect((composer.painted == 0) == others.isEmpty)
                }
                #expect(shown[0].contains { $0 > 100 && $0 < 255 })
                #expect(differing(shown[0], shown[1]) == 0)
            }
        }
    }

    @Test func aLauncherNeedsTexturesOnlyWhereItsDrawingsAreIsolated() throws {
        try withLabel(checkLauncher)
    }

    private func checkLauncher(_ label: PaintCommand) throws {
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
        let inPlace = try draw(layers, painting: contents)
        let textured = try draw(
            layers,
            painting: contents.mapValues {
                $0 + Array(repeating: Self.unseen, count: DirectPainting.maximumCommands)
            })
        // Every tile with a label.
        #expect(inPlace.textures == 13)
        #expect(textured.textures == 26)
        #expect(differing(inPlace.pixels, textured.pixels, beyond: Self.corner) == 0)
        #expect(differing(inPlace.pixels, textured.pixels) < 400)
    }

    /// Also where a material and a clear blur are part of it.
    @Test(arguments: [false, true])
    func movingBackReusesTheStationaryStack(hasGlass: Bool) throws {
        let stage = try Stage()
        let composer = try #require(stage.core.composer as? MetalFrameComposer)
        var display = OutputColorState.sRGBDefault
        display.primaries = .displayP3
        stage.core.setOutputColor(outputID: 1, color: display, targetBits: 8)
        var setup = Transaction(contextId: compositorContextId)
        // Give the repair enough overdraw to justify keeping the stack
        // under the normal device budget, even at this small output size.
        for id: UInt64 in 1...40 {
            var layer = Self.layer(id, nil, x: 0, y: 0, w: 256, h: 256)
            layer.visualStyle = VisualStyle(
                backgroundColor: Color(0.2, Float(id) / 40, 0.6, 0.2))
            if hasGlass, id == 10 || id == 20 {
                // What they blur has edges.
                layer = Self.layer(id, nil, x: Float(id * 3), y: 40, w: 150, h: 120)
                layer.backdropAttachment = BackdropAttachment(
                    materialRole: .default, clearBlurSigma: id == 20 ? 3 : nil,
                    blendingMode: .behindWindow, state: .active, appearance: .auto,
                    emphasized: false, mask: .none, shape: .rect((0, 0, 150, 120)))
            } else if hasGlass, id == 5 {
                layer = Self.layer(id, nil, x: 70, y: 60, w: 40, h: 90)
                layer.visualStyle = VisualStyle(backgroundColor: Color(1, 1, 1, 1))
            }
            setup.created.append(layer)
        }
        var plate = Self.layer(41, nil, x: 20, y: 24, w: 180, h: 192)
        plate.visualStyle = VisualStyle(
            backgroundColor: Color(0.8, 0.1, 0.3, 0.7),
            shadow: LayerShadow(
                offsetX: 2, offsetY: 3, blurRadius: 5, color: Color(0, 0, 0, 0.6)))
        setup.created.append(plate)
        setup.inserted = (1...41).map { LayerInserted(nodeId: $0, parentId: 0, index: .max) }
        let first = try stage.show(setup)
        // Neither the layers nor the shadow has anything to paint first.
        #expect(composer.painted == 0)

        func move(to x: Float) throws -> RenderFrameTelemetry {
            var edit = LayerPropertyUpdate(nodeId: 41)
            edit.position = Point2D(x: x, y: 24)
            var transaction = Transaction(contextId: compositorContextId)
            transaction.propertyUpdates = [edit]
            try stage.scene.store.ingest(transaction).get()
            let publication = try #require(stage.scene.publish())
            var report: OutputFrameReport?
            stage.core.renderReady(backend: stage.presenter, adopted: publication) { report = $0 }
            stage.presenter.waitForPresentation()
            return try #require(report?.telemetry)
        }
        let out = try move(to: 38)
        #expect(out.groupWritePixels > 0)
        #expect(differing(first, try stage.pixels()) > 0)
        let back = try move(to: 20)
        #expect(back.groupReadPixels > 0 && back.groupWritePixels == 0)
        #expect(composer.painted == 0)
        #expect(differing(first, try stage.pixels()) == 0)

        guard hasGlass, stage.core.gpu.sharesSystemMemory else { return }
        let storage = composer.stores.storage
        for cycle in 1...3 {
            let scratch = storage.bytes(of: .scratch)
            #expect(scratch > 0)
            stage.core.relieveMemory()
            print(
                "Metal pressure cycle=\(cycle) peak=\(storage.peakBytes) scratch=\(scratch)",
                "held=\(storage.bytes(of: .scratch)) retiring=\(storage.retiringBytes)")
            #expect(storage.bytes(of: .scratch) == 0)
            _ = try move(to: 40)
            _ = try move(to: 20)
            #expect(differing(first, try stage.pixels()) == 0)
        }
    }

    @Test func aPictureCanBeSampledDirectlyAndInsideAPainting() throws {
        let stage = try Stage()
        let handle = stage.host.images.register(
            ImageSource(
                content: .raw(
                    RawPixelBuffer(
                        width: 8, height: 8, order: .rgba, isPremultiplied: true,
                        pixels: (0..<64).flatMap { [UInt8($0 * 3), 40, 90, 255] }))))
        let picture = PaintCommand(kind: .image, x: 0, y: 0, w: 8, h: 8, imageHandle: handle)
        let clear = Self.fill(0, 0, 1, 1, Color(0, 0, 0, 0))
        var transaction = Transaction(contextId: compositorContextId)
        for id: UInt64 in [1, 2] {
            let count = id == 1 ? 0 : DirectPainting.maximumCommands
            let paint = stage.host.paintContents.register(
                [picture] + Array(repeating: clear, count: count), width: 8, height: 8)
            transaction.created.append(
                Self.layer(id, paint, x: Float(id * 16), y: 16, w: 8, h: 8))
            transaction.inserted.append(LayerInserted(nodeId: id, parentId: 0, index: .max))
        }
        try stage.scene.store.ingest(transaction).get()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        repeat {
            try #require(ContinuousClock.now < deadline, "the picture never arrived")
            stage.core.pollWork()
            _ = stage.scene.renderReady(backend: stage.presenter)
            stage.presenter.waitForPresentation()
        } while stage.core.imageResidency(for: handle) != .resident
        #expect(try stage.textures == 1)
        let pixels = try stage.pixels()
        for y in 0..<8 {
            for x in 0..<8 {
                let at = ((16 + y) * side + 16 + x) * 4
                let expected: [UInt8] = [90, 40, UInt8((y * 8 + x) * 3), 255]
                #expect(Array(pixels[at..<(at + 4)]) == expected)
                #expect(Array(pixels[(at + 64)..<(at + 68)]) == expected)
            }
        }
    }

    /// An enlarged picture drawn with its nearest pixels shows each as a flat
    /// square six pixels wide, directly and inside a painting.
    @Test func anEnlargedPictureKeepsFlatPixels() throws {
        let stage = try Stage()
        let handle = stage.host.images.register(
            ImageSource(
                content: .raw(
                    RawPixelBuffer(
                        width: 8, height: 8, order: .rgba, isPremultiplied: true,
                        pixels: (0..<64).flatMap { [UInt8($0 * 3), 40, 90, 255] }))))
        let picture = PaintCommand(
            kind: .image, flags: [.antialias, .nearestImage], x: 0, y: 0, w: 48, h: 48,
            imageHandle: handle)
        let clear = Self.fill(0, 0, 1, 1, Color(0, 0, 0, 0))
        var transaction = Transaction(contextId: compositorContextId)
        for id: UInt64 in [1, 2] {
            let count = id == 1 ? 0 : DirectPainting.maximumCommands
            let paint = stage.host.paintContents.register(
                [picture] + Array(repeating: clear, count: count), width: 48, height: 48)
            transaction.created.append(
                Self.layer(id, paint, x: Float(id * 64), y: 16, w: 48, h: 48))
            transaction.inserted.append(LayerInserted(nodeId: id, parentId: 0, index: .max))
        }
        try stage.scene.store.ingest(transaction).get()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        repeat {
            try #require(ContinuousClock.now < deadline, "the picture never arrived")
            stage.core.pollWork()
            _ = stage.scene.renderReady(backend: stage.presenter)
            stage.presenter.waitForPresentation()
        } while stage.core.imageResidency(for: handle) != .resident
        let pixels = try stage.pixels()
        var wrong: [String] = []
        for y in 0..<48 {
            for x in 0..<48 {
                let at = ((16 + y) * side + 64 + x) * 4
                let expected: [UInt8] = [90, 40, UInt8((y / 6 * 8 + x / 6) * 3), 255]
                let direct = Array(pixels[at..<(at + 4)])
                let painted = Array(pixels[(at + 256)..<(at + 260)])
                if direct != expected || painted != expected {
                    wrong.append("(\(x), \(y)): \(direct) and \(painted), not \(expected)")
                }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count):\n\(wrong.prefix(12).joined(separator: "\n"))")
    }

    /// A picture's gain map brightens it as far as the display can show, by
    /// itself and inside a painting, and it follows the display.
    @Test func aGainMapIsAsBrightAsTheDisplayCanShow() throws {
        // The gain map leaves its left half gray and gives the right half up to
        // four times the light.
        let picture = ImageSource(
            content: .encoded(
                bytes: TestUltraHDR.encode(width: 64, height: 32, gray: 128, boostStops: 2)),
            maxWidth: 64, maxHeight: 32)
        let stage = try Stage()
        let handle = stage.host.images.register(picture)
        let command = PaintCommand(kind: .image, x: 0, y: 0, w: 64, h: 32, imageHandle: handle)
        let clear = Self.fill(0, 0, 1, 1, Color(0, 0, 0, 0))
        var transaction = Transaction(contextId: compositorContextId)
        for id: UInt64 in [1, 2] {
            let count = id == 1 ? 0 : DirectPainting.maximumCommands
            let paint = stage.host.paintContents.register(
                [command] + Array(repeating: clear, count: count), width: 64, height: 32)
            transaction.created.append(
                Self.layer(id, paint, x: 16, y: Float(id * 48), w: 64, h: 32))
            transaction.inserted.append(LayerInserted(nodeId: id, parentId: 0, index: .max))
        }
        try stage.scene.store.ingest(transaction).get()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        repeat {
            try #require(ContinuousClock.now < deadline, "the picture never arrived")
            stage.core.pollWork()
            _ = stage.scene.renderReady(backend: stage.presenter)
            stage.presenter.waitForPresentation()
        } while stage.core.imageResidency(for: handle) != .resident
        // Gray 128 is 0.2159 of white's light.
        let gray = Float(0.2159)
        for (headroom, light) in [(Float(1), gray), (2, 0.4318), (8, 0.8635), (1, gray)] {
            stage.core.setOutputHeadroom(outputID: 1, headroom: headroom)
            _ = stage.scene.renderReady(backend: stage.presenter)
            stage.presenter.waitForPresentation()
            let shown = channels(of: try #require(stage.presenter.presentedTexture))
            for y in [64, 112] {
                for (x, light) in [(8, gray), (56, light)] {
                    let value = shown[4 * (y * side + 16 + x)]
                    let expected = 1.055 * pow(light, 1 / 2.4) - 0.055
                    #expect(
                        abs(value - expected) <= 2 / 255,
                        "\(value) at \(x), \(y) with \(headroom)")
                }
            }
        }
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
        #expect(differing(tiled.pixels, whole.pixels, beyond: Self.corner) == 0)
        #expect(differing(tiled.pixels, whole.pixels) < 400)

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

    @Test(arguments: [false, true])
    func aFailedFrameKeepsOnlySubmittedPaint(refusePaint: Bool) throws {
        let stage = try Stage()
        let composer = try #require(stage.core.composer as? MetalFrameComposer)
        let commands = Self.illustration(shift: 0)
        var transaction = Transaction(contextId: compositorContextId)
        let paint = stage.host.paintContents.register(commands, width: 160, height: 160)
        transaction.created = [Self.layer(1, paint, x: 20, y: 30, w: 160, h: 160)]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        try stage.scene.store.ingest(transaction).get()
        let published = try #require(stage.scene.publish())
        let planned = try #require(
            stage.core.prepareFrame(outputID: 1, adopted: published, isWhole: true))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        descriptor.usage = refusePaint ? [.renderTarget] : [.shaderRead]
        let texture = try #require(stage.core.gpu.device.makeTexture(descriptor: descriptor))
        if refusePaint {
            unsafe stage.core.gpu.graphiteContext.failInsertion(.invalidRecording, 0)
        }
        let refused = stage.core.recordFrame(planned, target: MetalFrameTarget(texture: texture))
        #expect(refused == nil)
        let serial = composer.painted
        #expect((serial == 0) == refusePaint)
        #expect(composer.composed == 0)
        #expect(stage.core.lastSubmittedSerial == serial)
        #expect(!composer.kept.history(of: 1).isIntact)
        stage.core.gpu.waitForIdle()
        #expect(stage.core.pollCompletedSubmissionSerial() == serial)

        let retried = try stage.show(Transaction(contextId: compositorContextId))
        #expect(composer.composed > serial)
        #expect(composer.painted == (refusePaint ? composer.composed : serial))
        let layer = Layer(paint: 1, x: 20, y: 30, width: 160, height: 160)
        let reference = try draw([layer], painting: [1: commands])
        #expect(differing(retried, reference.pixels) == 0)
    }

    @Test func aMovingIllustrationShowsWhatDrawingItWholeWould() throws {
        // Large enough to keep a standalone painting and repair from its
        // previous image. Only the visible part has marks.
        let size: Float = 400
        func scene(on stage: Stage, at step: Int) -> Transaction {
            var transaction = Transaction(contextId: compositorContextId)
            transaction.created = [
                Self.layer(
                    1,
                    stage.host.paintContents.register(
                        Self.illustration(shift: Float(step) * 7), width: size, height: size),
                    x: 20 + Float(step) * 3.4, y: 30 + Float(step) * 1.7, w: size, h: size)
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
                    Self.illustration(shift: Float(step) * 7), width: size, height: size))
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
