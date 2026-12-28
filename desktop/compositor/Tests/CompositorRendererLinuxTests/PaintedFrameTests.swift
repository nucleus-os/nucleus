import NucleusGraphics
internal import NucleusRendering
import NucleusTypography
import RenderModel
import Renderer
import RendererVulkan
import SkiaGraphiteBridge
import Testing
import TextBackend
import Vulkan

@testable import CompositionVulkan
@testable import FrameExecution
@testable import FramePlanning

/// Text, curves and pictures that Graphite draws for a native frame show in
/// that very frame, as they do when each painting is drawn whole and by itself:
/// however little of them is drawn again, whatever still reads the images they
/// were drawn into, and whichever submission fails.
@MainActor
@Suite struct PaintedFrameTests {
    /// Paintings that only Graphite draws: a curve, text and a picture over a
    /// rounded plate, with a square that edits move. Without the curve, one is
    /// plain and shares a page with others.
    @MainActor private final class Labels {
        private struct Look {
            var square = 0
            /// Whether its plate is brighter than a display's white.
            var isBright = false
            var isPlain = false
        }

        private static let picture: UInt64 = 77
        private let frames: NativeFrames
        private let texts = TextSystem()
        private let text: TextBackendLayout
        private var shown: [UInt64: Look] = [:]
        private var lastHandle: UInt64 = 100

        init(_ frames: NativeFrames) throws {
            self.frames = frames
            try requireTrue(SkiaTextLayoutBackend.install(in: texts), "no text backend")
            text = try requireValue(
                SkiaTextLayoutBackend().createLayout(
                    AttributedText(runs: [TextRun(text: "Agfy", font: Font(pointSize: 12))]),
                    containerWidth: 40, paragraphStyle: ParagraphStyle(), scale: 1), "no layout")
            let texels: [UInt8] = (0..<64).flatMap {
                [UInt8($0 * 4), 90, UInt8(255 - $0 * 4), 255]
            }
            let picture = unsafe frames.recorder.makeTextureImage(
                nucleus.skia.makeRasterImageRGBA(8, 8, texels.span))
            try requireTrue(
                unsafe submitGraphiteAndWait(
                    context: frames.context, recording: frames.recorder.snapRecording(),
                    serial: frames.nextSerial()), "no picture")
            let shown = unsafe SampledImage(picture)
            frames.painter.sources.show(shown, for: Self.picture)
            frames.redrawer.sources.show(shown, for: Self.picture)
        }

        func words(_ x: Float, _ y: Float) -> PaintCommand {
            var command = PaintCommand(
                kind: .textLayout, x: x, y: y, w: 40, h: 16,
                color: Color(r: 0.9, g: 0.8, b: 0.4, a: 1), textLayoutHandle: text.handle.rawValue)
            command.overridesForeground = true
            return command
        }

        private static func square(_ place: Int) -> RenderRect {
            RenderRect(x: Float(4 + place % 7 * 6), y: 22, w: 5, h: 5)
        }

        private func content(_ look: Look) throws -> PaintContentStore.Content {
            var payload: [UInt8] = []
            let curve = try requireValue(
                PaintPayload.append(
                    to: &payload, verbs: [.move, .cubic], points: [4, 20, 16, 2, 30, 34, 44, 10]),
                "no curve")
            let place = Self.square(look.square)
            var commands = [
                PaintCommand(
                    kind: .roundedRect, x: 0.5, y: 0.5, w: 47, h: 29, radius: 6,
                    color: Color(r: look.isBright ? 1.4 : 0.1, g: 0.2, b: 0.4, a: 0.8)),
                PaintCommand(
                    kind: .path, x: 4, y: 2, w: 40, h: 32, strokeWidth: 2.5,
                    color: Color(r: 0.3, g: 0.7, b: 0.9, a: 0.9),
                    payloadOffset: curve.offset, payloadLength: curve.length, stroke: true),
                words(4, 6),
                PaintCommand(
                    kind: .image, x: 36, y: 3, w: 8, h: 8, imageHandle: Self.picture),
                PaintCommand(
                    kind: .rect, x: place.x, y: place.y, w: place.w, h: place.h,
                    color: Color(r: 1, g: Float(look.square * 37 % 256) / 255, b: 0.2, a: 1)),
            ]
            if look.isPlain {
                // These reach past the painting, whose neighbors on the page
                // they must not touch.
                commands[1] = words(30, 24)
                commands.append(words(-6, -5))
            }
            let content = PaintContentStore.Content(
                commands: commands, payload: payload, width: 48, height: 30)
            try requireTrue(content.isPlain == look.isPlain, "not what it is for")
            return content
        }

        func register(_ content: PaintContentStore.Content) -> PaintContentHandle {
            lastHandle += 1
            let handle = PaintContentHandle(raw: lastHandle)
            frames.inputs.paints[handle] = content
            return handle
        }

        /// Put a label over the scene, or into `parent`.
        func add(
            _ layer: UInt64, x: Float, y: Float, to parent: UInt64 = 0, radius: Float = 0,
            isPlain: Bool = false
        ) throws {
            var created = FrameDriverTests.layer(layer, x: x, y: y, w: 48, h: 30)
            let look = Look(isPlain: isPlain)
            created.initialContent = .paint(register(try content(look)))
            shown[layer] = look
            var style = LayerPropertyUpdate(nodeId: layer)
            style.cornerRadii = (radius, radius, radius, radius)
            var change = Transaction(contextId: compositorContextId)
            change.created = [created]
            change.inserted = [LayerInserted(nodeId: layer, parentId: parent, index: .max)]
            change.propertyUpdates = [style]
            try frames.edit(change)
        }

        /// Move the square of a label. The scene says that only the square
        /// changed, or, for one that turns `bright`, nothing.
        func change(_ layer: UInt64, bright: Bool? = nil) throws {
            let old = try requireValue(shown[layer], "no such label")
            var new = old
            new.square += 1
            new.isBright = bright ?? old.isBright
            shown[layer] = new
            var update = LayerPropertyUpdate(nodeId: layer)
            update.content = .paint(register(try content(new)))
            if bright == nil {
                update.contentDamage = [Self.square(old.square), Self.square(new.square)]
            }
            try edit(update)
        }

        func edit(_ update: LayerPropertyUpdate) throws {
            var change = Transaction(contextId: compositorContextId)
            change.propertyUpdates = [update]
            try frames.edit(change)
        }
    }

    /// A client that fills the output.
    private static func client() -> Transaction {
        var base = FrameDriverTests.layer(1, x: 0, y: 0, w: 128, h: 128)
        base.initialContent = .external(ClientSurfaceID(raw: RepairPixelTests.client))
        var scene = Transaction(contextId: compositorContextId)
        scene.created = [base]
        scene.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: .max)]
        return scene
    }

    /// Show `client`, and one label over it, on an output of 160 pixels.
    private func withLabel(
        limits: ImageStorage.Limits = .init(deviceBytes: 0, stackSaving: 1),
        _ body: @MainActor (NativeFrames, Labels) throws -> Void
    ) throws {
        try withNativeFrames(Self.client(), side: 160, scale: 1.25, limits: limits) { frames in
            frames.isDirect = true
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            let labels = try Labels(frames)
            try labels.add(20, x: 12, y: 16)
            try body(frames, labels)
        }
    }

    // MARK: - What a frame shows

    /// Labels change, fade, move, scale and lie beneath, over and inside other
    /// layers, while images give way and displays refuse frames.
    @Test(arguments: 1...8 as ClosedRange<UInt64>)
    func gpuHeadless_aFrameShowsWhatGraphiteDrawsForIt(seed: UInt64) throws {
        try withNativeFrames(
            RepairPixelTests.scene(), side: RepairPixelTests.side, scale: 1.25
        ) { frames in
            try frames.edit(RepairPixelTests.showBackdrops(false))
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            let labels = try Labels(frames)
            try labels.add(20, x: 20, y: 24)
            try labels.add(21, x: 6.3, y: 8.1, to: 2, radius: 9)
            try labels.add(22, x: 48, y: 50.4, isPlain: true)
            try labels.add(23, x: 10.6, y: 66, radius: 7, isPlain: true)
            frames.isDirect = seed % 2 == 0
            frames.pipeline = seed % 4 == 1 ? FinalPassTests.sRGB8 : nil
            let images = [try frames.makeImage(), try frames.makeImage()]
            let history = FinalPassHistory()
            var random = RepairPixelTests.Random(state: seed)
            var work = PaintWork()
            // The device blends texels by multiples of 1/256. In an image of
            // another size, one that lies between two can go to the other.
            var tolerance = 0
            for step in 0..<48 {
                let layer = 20 + random.next(4)
                var update = LayerPropertyUpdate(nodeId: layer)
                switch random.next(8) {
                case 0, 1, 2: try labels.change(layer)
                case 3: try labels.change(layer, bright: random.next(2) == 0)
                case 4:
                    update.position = Point2D(
                        x: Float(random.next(300)) / 4, y: Float(random.next(300)) / 4)
                    try labels.edit(update)
                case 5:
                    let scale = 0.7 + Float(random.next(12)) / 20
                    update.transform = .scale(scale, scale, 1)
                    try labels.edit(update)
                    if layer >= 22 { tolerance = 1 }
                case 6:
                    update.opacity = Float(1 + random.next(4)) / 4
                    try labels.edit(update)
                default:
                    try frames.edit(
                        RepairPixelTests.edit(step, &random, backdrops: false, scalesMasks: true))
                }
                let slot = Int(random.next(2))
                _ = try frames.render(frames.prepare(), into: images[slot], history: history)
                let drawn = frames.renderer.stores.paintings.takeWork()
                work.whole += drawn.whole
                work.partial += drawn.partial
                work.shadows += drawn.shadows
                let shown = try frames.converted(frames.redraw())
                guard
                    try frames.compare(
                        images[slot], shown, within: tolerance, "seed \(seed) step \(step)")
                else { return }
                frames.answer(isAccepted: random.next(10) != 0)
                if random.next(10) == 0 {
                    try frames.finish()
                    frames.renderer.relieveMemory()
                }
            }
            #expect(work.whole > 5 && work.partial > 2 && work.shadows > 3, "\(work)")
        }
    }

    /// A painting too large for one image is drawn in tiles, and only those
    /// that show or change.
    @Test func gpuHeadless_aLargePaintingShowsWhatItsTilesHold() throws {
        var scene = Transaction(contextId: compositorContextId)
        scene.created = [FrameDriverTests.layer(1, x: 0, y: 0, w: 160, h: 160)]
        scene.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: .max)]
        try withNativeFrames(scene, side: 160) { frames in
            let labels = try Labels(frames)
            @MainActor func page(_ shade: Float) -> PaintContentStore.Content {
                var commands = [
                    PaintCommand(
                        kind: .rect, x: 0, y: 0, w: 2300, h: 2300,
                        color: Color(r: 0.2, g: 0.3, b: 0.35, a: 1))
                ]
                for index in 0..<400 {
                    let x = Float(900 + index % 20 * 13)
                    let y = Float(900 + index / 20 * 13)
                    commands.append(
                        PaintCommand(
                            kind: .roundedRect, x: x, y: y, w: 9, h: 9, radius: 3,
                            color: Color(
                                r: Float(index % 20) / 20, g: Float(index / 20) / 20, b: 0.5, a: 1))
                    )
                }
                // Over the corner that four tiles share, and beside it.
                commands += [labels.words(1004, 1016), labels.words(1000, 1050)]
                commands.append(
                    PaintCommand(
                        kind: .rect, x: 1060, y: 1060, w: 12, h: 12,
                        color: Color(r: shade, g: 0, b: 0, a: 1)))
                return .init(commands: commands, width: 2300, height: 2300)
            }
            var created = FrameDriverTests.layer(2, x: -950, y: -940, w: 2300, h: 2300)
            created.initialContent = .paint(labels.register(page(0.2)))
            var change = Transaction(contextId: compositorContextId)
            change.created = [created]
            change.inserted = [LayerInserted(nodeId: 2, parentId: 1, index: .max)]
            try frames.edit(change)
            let image = try frames.makeImage()
            let history = FinalPassHistory()
            @MainActor func show(_ name: String, drawing work: PaintWork) throws {
                _ = try frames.render(frames.prepare(), into: image, history: history)
                frames.answer()
                #expect(frames.renderer.stores.paintings.takeWork() == work, "\(name)")
                #expect(try frames.compare(image, frames.redraw(), name))
            }
            var update = LayerPropertyUpdate(nodeId: 2)
            try show("a corner", drawing: PaintWork(whole: 4))
            update.position = Point2D(x: -980, y: -960)
            try labels.edit(update)
            try show("moved", drawing: PaintWork())
            update = LayerPropertyUpdate(nodeId: 2)
            update.content = .paint(labels.register(page(0.9)))
            update.contentDamage = [RenderRect(x: 1060, y: 1060, w: 12, h: 12)]
            try labels.edit(update)
            try show("changed", drawing: PaintWork(partial: 1))
            update = LayerPropertyUpdate(nodeId: 2)
            update.position = Point2D(x: -1030, y: -980)
            try labels.edit(update)
            try show("away from two", drawing: PaintWork())
            #expect(frames.renderer.stores.paintings.count == 2)
        }
    }

    // MARK: - The images it is drawn into

    /// No image is drawn into while a frame that shows it is still to come.
    /// Once none is, changing content makes no more of them, and what nothing
    /// asks for any longer goes.
    @Test func gpuHeadless_aChangingPaintingReusesTheImagesNothingReads() throws {
        try withLabel { frames, labels in
            let client = UInt64(RepairPixelTests.client)
            let storage = frames.renderer.stores.storage
            let producer = try HeldProducer(frames.gpu)
            frames.inputs.acquires[client] = producer.isDone
            var shown: [(image: CompositionImage, wanted: CompositionImage)] = []
            let first = frames.serial + 1
            for step in 0..<4 {
                if step > 0 { try labels.change(20) }
                let image = try frames.makeImage()
                _ = try frames.render(frames.prepare(isWhole: true), into: image)
                frames.answer()
                // The painting's image, and the memory of one more held frame.
                #expect(frames.counted["allocations"] == 2, "step \(step)")
                shown.append((image, try frames.redraw()))
            }
            try frames.renderer.retire()
            #expect(frames.composer.completed < first)
            #expect(storage.bytes(of: .spare) == 0)
            producer.finish()
            frames.inputs.acquires = [:]
            try frames.finish()
            for (step, pair) in shown.enumerated() {
                #expect(try frames.compare(pair.image, pair.wanted, "held \(step)"))
            }

            let image = try frames.makeImage()
            for step in 0..<6 {
                try labels.change(20)
                _ = try frames.render(
                    frames.prepare(isWhole: true), into: image,
                    named: step == 5 ? "native-painted" : nil)
                frames.answer()
                try frames.finish()
                #expect(frames.counted["allocations"] == 0, "step \(step)")
                #expect(frames.counted["descriptorWrites"] == 0, "step \(step)")
                #expect(try frames.compare(image, frames.redraw(), "reused \(step)"))
            }
            #expect(storage.bytes(of: .spare) > 0)
            for _ in 0...CompositionRetention.heldFrames {
                _ = try frames.render(frames.prepare(isWhole: true), into: image)
                frames.answer()
                try frames.finish()
            }
            #expect(storage.bytes(of: .spare) == 0)
        }
    }

    /// Texts on one page change in place while earlier frames are still
    /// queued. Each frame shows them as they
    /// were when it was made, in one image and one batch.
    @Test func gpuHeadless_textsOnAPageChangeWhileEarlierFramesShowThem() throws {
        try withNativeFrames(Self.client(), side: 160, scale: 1.25) { frames in
            frames.isDirect = true
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            let labels = try Labels(frames)
            let layers: ClosedRange<UInt64> = 20...25
            for layer in layers {
                let place = Float(layer - layers.lowerBound)
                try labels.add(
                    layer, x: 4 + place.truncatingRemainder(dividingBy: 2) * 55, y: 3 + place * 15,
                    isPlain: true)
            }
            let client = UInt64(RepairPixelTests.client)
            let producer = try HeldProducer(frames.gpu)
            frames.inputs.acquires[client] = producer.isDone
            var shown: [(image: CompositionImage, wanted: CompositionImage)] = []
            for step in 0..<5 {
                for layer in layers where step > 0 && (Int(layer) + step) % 3 != 0 {
                    try labels.change(layer)
                }
                let image = try frames.makeImage()
                _ = try frames.render(frames.prepare(isWhole: true), into: image)
                frames.answer()
                #expect(frames.counted["draws"] == 2, "step \(step): the client and the page")
                shown.append((image, try frames.redraw()))
            }
            #expect(frames.renderer.stores.storage.bytes(of: .painting) == 256 * 256 * 4)
            producer.finish()
            frames.inputs.acquires = [:]
            try frames.finish()
            for (step, pair) in shown.enumerated() {
                #expect(try frames.compare(pair.image, pair.wanted, "held \(step)"))
            }
        }
    }

    /// Forty layouts fill the smallest page. One page holds them
    /// through edits. Refusing a recording then evicts that
    /// page, so the next frame has to restore every label.
    @Test func gpuHeadless_aRunOfLabelsSharesOnePageUntilARefusedEdit() throws {
        try withNativeFrames(Self.client(), side: 400, scale: 1) { frames in
            frames.isDirect = true
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            let labels = try Labels(frames)
            let image = try frames.makeImage()
            for index in 0..<40 {
                let layer = UInt64(20 + index)
                try labels.add(layer, x: Float(index % 8 * 49), y: Float(index / 8 * 32))
                var update = LayerPropertyUpdate(nodeId: layer)
                update.content = .paint(
                    labels.register(
                        .init(commands: [labels.words(2, 4)], width: 48, height: 30)))
                try labels.edit(update)
            }
            let store = frames.renderer.stores
            _ = try frames.render(frames.prepare(isWhole: true), into: image)
            frames.answer()
            #expect(store.storage.bytes(of: .painting) == 256 * 256 * 4)
            #expect(try frames.compare(image, frames.redraw(), "initial"))
            for column in 0..<3 {
                for row in 0..<5 {
                    var change = LayerPropertyUpdate(nodeId: UInt64(20 + column + 8 * row))
                    change.content = .paint(
                        labels.register(
                            .init(commands: [labels.words(6, 9)], width: 48, height: 30)))
                    try labels.edit(change)
                }
                if column == 2 {
                    try frames.finish()
                    unsafe frames.context.failInsertion(.invalidRecording, 0)
                    #expect(throws: FrameRenderer.Failure.unavailable) {
                        try frames.render(frames.prepare(isWhole: true), into: image)
                    }
                    #expect(store.storage.bytes(of: .painting) == 0)
                }
                _ = store.paintings.takeWork()
                _ = try frames.render(frames.prepare(isWhole: true), into: image)
                frames.answer()
                let repaints = store.paintings.takeWork().paintings
                #expect(repaints == (column == 2 ? 40 : 5))
                if column < 2 { #expect(store.storage.bytes(of: .painting) == 256 * 256 * 4) }
                #expect(try frames.compare(image, frames.redraw(), "column \(column)"))
            }
        }
    }

    /// A page draws one layout directly under the place's clip. Compare it
    /// with replay into an image of its own, including overhanging ink.
    @Test func gpuHeadless_aLabelKeepsItsTransformAndOpacityOnAPage() throws {
        try withNativeFrames(Self.client(), side: 160, scale: 1.25) { frames in
            frames.isDirect = true
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            let labels = try Labels(frames)
            let image = try frames.makeImage()
            for layer in 20...22 as ClosedRange<UInt64> {
                try labels.add(layer, x: 8, y: 4 + Float(layer - 20) * 36, isPlain: true)
            }
            for step in 0...2 {
                for layer in 20...22 as ClosedRange<UInt64> {
                    var words = labels.words(Float(step * 6 - 4), 3.5)
                    if layer != 20 {
                        words.transform = PaintTransform(
                            a: 1, b: 0, c: 0.125, d: 1, tx: 0.5, ty: 1)
                    }
                    if layer == 22 { words.alpha = 0.6 }
                    var update = LayerPropertyUpdate(nodeId: layer)
                    update.content = .paint(
                        labels.register(.init(commands: [words], width: 48, height: 30)))
                    try labels.edit(update)
                }
                _ = try frames.render(frames.prepare(isWhole: true), into: image)
                frames.answer()
                #expect(frames.renderer.stores.storage.bytes(of: .painting) == 256 * 256 * 4)
                #expect(try frames.compare(image, frames.redraw(), "layout \(step)"))
            }
        }
    }

    /// A text on a page gets a curve, and with it an image of its own. That
    /// shows the text and the curve, and nothing of what else is on the page.
    @Test func gpuHeadless_aTextThatLeavesItsPageTakesNothingAlong() throws {
        try withNativeFrames(Self.client(), side: 160, scale: 1.25) { frames in
            frames.isDirect = true
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            let labels = try Labels(frames)
            for layer in 20...25 as ClosedRange<UInt64> {
                try labels.add(layer, x: 4, y: 3 + Float(layer - 20) * 15, isPlain: true)
            }
            var content = PaintContentStore.Content(
                commands: [
                    PaintCommand(
                        kind: .roundedRect, x: 0, y: 0, w: 48, h: 30, radius: 6,
                        color: Color(r: 0.1, g: 0.2, b: 0.4, a: 0.8)),
                    labels.words(4, 6),
                ], width: 48, height: 30)
            var update = LayerPropertyUpdate(nodeId: 22)
            update.content = .paint(labels.register(content))
            try labels.edit(update)
            let image = try frames.makeImage()
            _ = try frames.render(frames.prepare(), into: image)
            frames.answer()
            #expect(frames.renderer.stores.storage.bytes(of: .painting) == 256 * 256 * 4)

            var payload: [UInt8] = []
            let curve = try requireValue(
                PaintPayload.append(
                    to: &payload, verbs: [.move, .cubic], points: [32, 22, 36, 18, 40, 28, 44, 22]),
                "no curve")
            content = PaintContentStore.Content(
                commands: content.commands + [
                    PaintCommand(
                        kind: .path, x: 32, y: 18, w: 12, h: 10, strokeWidth: 1.5,
                        color: Color(r: 0.3, g: 0.7, b: 0.9, a: 1), payloadOffset: curve.offset,
                        payloadLength: curve.length, stroke: true)
                ], payload: payload, width: 48, height: 30)
            update.content = .paint(labels.register(content))
            update.contentDamage = [RenderRect(x: 30, y: 16, w: 16, h: 14)]
            try labels.edit(update)
            _ = try frames.render(frames.prepare(), into: image)
            #expect(try frames.compare(image, frames.redraw(), "an image of its own"))
        }
    }

    /// An edit that finds room for one image of its painting waits for the
    /// frame that shows the old one, and then takes its place.
    @Test func gpuHeadless_aPaintingThatFindsNoRoomTakesTheOldOnesPlace() throws {
        let bytes: UInt64 = 60 * 38 * 4
        try withLabel(
            limits: .init(budget: bytes + 512, ceiling: bytes + 512)
        ) { frames, labels in
            let producer = try HeldProducer(frames.gpu)
            frames.inputs.acquires[UInt64(RepairPixelTests.client)] = producer.isDone
            let image = try frames.makeImage()
            _ = try frames.render(frames.prepare(), into: image)
            frames.answer()
            #expect(frames.renderer.stores.storage.bytes(of: .painting) == bytes)
            let work = frames.composer.work
            let use = image.use
            try labels.change(20)
            #expect(throws: FrameRenderer.Failure.unavailable) {
                try frames.render(frames.prepare(), into: image)
            }
            #expect(frames.composer.work.submissions == work.submissions)
            #expect(image.use == use)
            producer.finish()
            frames.inputs.acquires = [:]
            try frames.finish()
            _ = frames.renderer.stores.paintings.takeWork()
            _ = try frames.render(frames.prepare(isWhole: true), into: image)
            frames.answer()
            #expect(frames.renderer.stores.paintings.takeWork() == PaintWork(whole: 1))
            #expect(try frames.compare(image, frames.redraw(), "after"))
        }
    }

    // MARK: - What a frame takes over

    /// A frame has what Graphite painted for it ready to be sampled in its own
    /// time, whose passes are timed apart from that. One that paints nothing
    /// takes nothing over. How long any of it took is not judged here.
    @Test func gpuHeadless_aFramesTimeCoversWhatItTakesOver() throws {
        try withLabel { frames, labels in
            frames.composer.timesPasses = true
            let image = try frames.makeImage()
            @MainActor func draw() throws -> Composer.Time {
                _ = try frames.render(frames.prepare(isWhole: true), into: image, isTimed: true)
                frames.answer()
                try frames.finish()
                return try requireValue(
                    frames.composer.takeTime(of: frames.serial), "no time")
            }
            let painted = try draw()
            let takeover = try requireValue(painted.takeover, "nothing was taken over")
            #expect(painted.timing == .afterPaintings)
            #expect(!painted.passes.isEmpty)
            let parts = painted.passes.reduce(takeover) { $0 + $1.nanoseconds }
            #expect(try requireValue(painted.nanoseconds, "no clock") >= parts)

            let repeated = try draw()
            #expect(repeated.timing == .whole)
            #expect(repeated.takeover == nil)
            #expect(repeated.passes.count == painted.passes.count)
        }
    }

    /// The queue can take a frame's paintings and not get the frame. They are
    /// there for the next one, which takes them over as Graphite left them, and
    /// Graphite can draw over them again after it.
    @Test func gpuHeadless_aFrameThatFailsLeavesItsPaintingsToTheNext() throws {
        try withLabel { frames, labels in
            let image = try frames.makeImage()
            _ = try frames.render(frames.prepare(), into: image)
            frames.answer()
            let shown = try requireValue(
                frames.inputs.images[NativeFrames.client], "no client")
            for step in 0..<3 {
                try labels.change(20)
                // An image that no frame can sample stops this one late.
                frames.commit(
                    try frames.composer.adopt(
                        shown.image, of: shown.owner, width: shown.width, height: shown.height,
                        format: shown.format, use: .sampled, isSampled: false))
                _ = frames.renderer.stores.paintings.takeWork()
                #expect(throws: FrameRenderer.Failure.device(.missingImage)) {
                    try frames.render(frames.prepare(), into: image)
                }
                #expect(frames.renderer.stores.paintings.takeWork() == PaintWork(partial: 1))
                // Graphite reads what no frame took over, too.
                if step == 1 { try labels.change(20) }
                frames.commit(shown)
                _ = try frames.render(frames.prepare(isWhole: true), into: image)
                frames.answer()
                #expect(
                    frames.renderer.stores.paintings.takeWork()
                        == PaintWork(partial: step == 1 ? 1 : 0))
                #expect(try frames.compare(image, frames.redraw(), "step \(step)"))
            }
        }
    }

    /// However many frames in a row fail once the queue has their paintings,
    /// what those were drawn into is free as soon as the device is done with it
    /// and no layer shows it.
    @Test func gpuHeadless_framesThatFailHoldOnToNoPaintings() throws {
        try withLabel { frames, labels in
            let image = try frames.makeImage()
            _ = try frames.render(frames.prepare(), into: image)
            frames.answer()
            try frames.finish()
            let shown = try requireValue(
                frames.inputs.images[NativeFrames.client], "no client")
            frames.commit(
                try frames.composer.adopt(
                    shown.image, of: shown.owner, width: shown.width, height: shown.height,
                    format: shown.format, use: .sampled, isSampled: false))
            let before = frames.composer.work
            for _ in 0..<8 {
                try labels.change(20)
                #expect(throws: FrameRenderer.Failure.device(.missingImage)) {
                    try frames.render(frames.prepare(), into: image)
                }
                try frames.finish()
            }
            // One that is shown, and one that is drawn over it.
            let allocations = try requireValue(
                frames.composer.work.since(before)["allocations"], "not counted")
            #expect(allocations <= 2)

            // What the next frame takes over can be gone by then.
            frames.renderer.relieveMemory()
            frames.commit(shown)
            _ = try frames.render(frames.prepare(isWhole: true), into: image)
            frames.answer()
            #expect(try frames.compare(image, frames.redraw(), "after"))
        }
    }

    // MARK: - What fails

    /// Where the device does not take what Graphite drew, it does not get the
    /// frame that was to show it either, and the next one draws it again.
    @Test func gpuHeadless_whatGraphiteCannotSubmitIsDrawnAgain() throws {
        try withLabel { frames, labels in
            let image = try frames.makeImage()
            _ = try frames.render(frames.prepare(), into: image)
            frames.answer()
            try labels.change(20)
            let work = frames.composer.work
            unsafe frames.context.failInsertion(.invalidRecording, 0)
            #expect(throws: FrameRenderer.Failure.unavailable) {
                try frames.render(frames.prepare(), into: image)
            }
            #expect(frames.composer.work.submissions == work.submissions)
            _ = frames.renderer.stores.paintings.takeWork()
            _ = try frames.render(frames.prepare(isWhole: true), into: image)
            frames.answer()
            #expect(frames.renderer.stores.paintings.takeWork().paintings == 1)
            #expect(try frames.compare(image, frames.redraw(), "again"))

            // A context that failed for good says so.
            try labels.change(20)
            unsafe frames.context.failInsertion(.addCommandsFailed, 0)
            #expect(throws: FrameRenderer.Failure.device(.painterFailed)) {
                try frames.render(frames.prepare(), into: image)
            }
        }
    }
}
