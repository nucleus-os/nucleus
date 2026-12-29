import NucleusGraphics
internal import NucleusRendering
import RenderModel
import RendererVulkan
import Testing

@testable import CompositionVulkan
@testable import FrameExecution
@testable import FramePlanning

/// Frames repaired one after another, into display images reused in any order,
/// hold to the byte what drawing every operation of the scene alone gives, and
/// so do their copies, one of which has a pointer of its own. That stands
/// through moves, reorders, fades, clips that end inside a pixel, new client
/// content, backdrops over backdrops, a stack of layers kept from frame to
/// frame, a pointer that comes and goes, color conversion, frames the display
/// refuses and memory running short. Frames drawn into the display's images
/// themselves hold it too, also as the output changes to an image of its own
/// and back.
@MainActor
@Suite struct RepairPixelTests {
    nonisolated static let side: UInt32 = 160
    private static let layers: ClosedRange<UInt64> = 1...14
    nonisolated static let client: UInt32 = 5
    /// With one that samples most of so small an output, few frames would be
    /// repaired in part or find what a material samples filtered.
    static let blur = DualKawase(levels: 2, offset: 1.5)

    /// How much of what a material samples an earlier frame had filtered.
    enum Filter { case kept, mended, whole }

    /// Nil for a clear blur, which filters nothing ahead.
    nonisolated static func filter(
        of backdrop: FrameComposition.Backdrop, in composition: FrameComposition
    ) -> Filter? {
        guard let blur = backdrop.filter.blur else { return nil }
        let filtered = composition.passes.lazy.compactMap {
            if case .filter(let filtering) = $0, filtering.material == backdrop.filter {
                filtering.writes
            } else {
                nil
            }
        }.first
        guard let filtered else { return .kept }
        let sampled = blur.filtered(
            under: backdrop.filter.writes, width: backdrop.output.width,
            height: backdrop.output.height)
        return filtered == sampled ? .whole : .mended
    }

    struct Random {
        var state: UInt64
        mutating func next(_ bound: UInt64) -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (state >> 33) % bound
        }
    }

    /// The painting `layer` shows, if it has one. Two share the first.
    private static func painting(of layer: UInt64) -> PaintContentHandle {
        PaintContentHandle(raw: layer == 14 ? 6 : layer)
    }

    private static func clip(
        _ x: Float, _ y: Float, _ w: Float, _ h: Float, radius: Float = 0
    ) -> RenderClip {
        RenderClip(
            rect: (x, y, w, h), radii: (radius, radius, radius, radius), antiAlias: radius > 0,
            transform: .identity)
    }

    /// A color of whole levels. Halfway between two, where a fill is cut
    /// decides which it takes, and what blends over it can add another level.
    private static func color(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8) -> Color {
        Color(r: Float(r) / 255, g: Float(g) / 255, b: Float(b) / 255, a: Float(a) / 255)
    }

    /// A translucent pointer.
    static func arrow(_ x: Int32, _ y: Int32, side: Int32 = 12) -> OutputCursor {
        OutputCursor(
            pixels: [[UInt8]](repeating: [16, 96, 32, 128], count: Int(side * side))
                .flatMap { $0 },
            width: side, height: side, x: x, y: y, generation: 1)
    }

    /// The client's whole image, which hides what lies under it, at `size`.
    private static func sample(over size: Bounds) -> ContentSample {
        ContentSample(
            sourceSurfaceId: UInt64(client), srcSize: (16, 16), logicalSize: size,
            opaqueFullSurface: true)
    }

    /// Paintings of layers 6 and 10: one that fades by its commands, and one
    /// that is composed on its own to fade.
    nonisolated static let paintings: [PaintContentHandle: PaintContentStore.Content] = {
        func rect(_ x: Float, _ y: Float, _ shade: Float, _ kind: PaintCommandKind) -> PaintCommand
        {
            PaintCommand(
                kind: kind, x: x, y: y, w: 18, h: 15, radius: 5,
                color: Color(r: 0.2, g: shade, b: 0.8, a: 0.9))
        }
        return [
            PaintContentHandle(raw: 6): .init(
                commands: [rect(1, 2, 0.3, .rect), rect(24, 20, 0.7, .roundedRect)],
                width: 46, height: 40),
            PaintContentHandle(raw: 10): .init(
                commands: [rect(4, 3, 0.5, .roundedRect), rect(12, 9, 0.9, .roundedRect)],
                width: 46, height: 40),
        ]
    }()

    /// Fills, shadows, paintings, client content, two kinds of blur and nested
    /// layers, overlapping one another.
    static func scene() -> Transaction {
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
                // A window of glass that casts a shadow and holds more glass.
                if id == 4 {
                    layer.role = .windowRoot
                    layer.visualStyle = VisualStyle(
                        shadow: LayerShadow(
                            offsetX: 2, offsetY: 3, blurRadius: 5,
                            color: Color(r: 0, g: 0, b: 0, a: 0.5)))
                }
                // It starts where it lies over the window and beside it.
                if id == 12 { layer.position = Point2D(x: 12, y: -24) }
            case 1:
                layer.visualStyle = VisualStyle(
                    backgroundColor: color(UInt8(id * 19), 179, 51, 204),
                    shadow: LayerShadow(
                        offsetX: 3, offsetY: 4, blurRadius: 6,
                        color: Color(r: 0, g: 0, b: 0, a: 0.6)))
                style.cornerRadii = (6, 2, 9, 4)
            case 2 where paintings[painting(of: id)] != nil:
                layer.initialContent = .paint(painting(of: id))
                // Its corners cut it, so it takes an image, the only one here
                // that can give way. It starts where its parent's clip shows it.
                if id == 10 {
                    layer.position = Point2D(x: 9, y: 6)
                    style.cornerRadii = (12, 12, 12, 12)
                }
            case 2:
                layer.visualStyle = VisualStyle(
                    backgroundColor: color(230, UInt8(id * 18), 77, 255))
            default:
                layer.initialContent = .external(ClientSurfaceID(raw: client))
                style.contentSample = sample(over: layer.bounds)
            }
            switch id {
            // Their children show through these too.
            case 2: style.clip = .some(clip(1.3, 2.1, 38.4, 33.7))
            case 3:
                style.clip = .some(clip(2.7, 0.6, 40.2, 36.9))
                style.transform = .scale(0.85, 0.85, 1)
            case 7: style.clip = .some(clip(0, 0, 46, 40, radius: 8))
            default: break
            }
            transaction.created.append(layer)
            transaction.inserted.append(
                LayerInserted(nodeId: id, parentId: id > 9 ? id - 8 : 0, index: .max))
            transaction.propertyUpdates.append(style)
        }
        return transaction
    }

    /// The client's 16×16 image. Every pixel has a color of its own row and
    /// column, and each edit gives one cell a new shade.
    struct ClientImage {
        var shades = [UInt8](repeating: 40, count: 16 * 16)

        var rgba: [UInt8] {
            shades.enumerated().flatMap { index, shade in
                [shade, shade &+ UInt8(index % 16 * 4), shade &+ UInt8(index / 16 * 4), 255]
            }
        }
    }

    /// Give two opposite cells of the client's image a new shade. Every layer
    /// showing it hears where they are at its own size, with the neighbors
    /// that filtering blends in.
    static func editCells(
        _ image: inout ClientImage, sizes: [UInt64: Bounds], step: Int, _ random: inout Random
    ) -> Transaction {
        let x = Int(random.next(4))
        let y = Int(random.next(4))
        let cells = [(x, y), (15 - x, 15 - y)]
        for (x, y) in cells { image.shades[y * 16 + x] = UInt8(60 + step % 64 * 3) }
        var transaction = Transaction(contextId: compositorContextId)
        transaction.propertyUpdates = ([3, 7, 11] as [UInt64]).map { layer in
            let size = sizes[layer] ?? Bounds(w: 46, h: 40)
            var update = LayerPropertyUpdate(nodeId: layer)
            update.content = .external(ClientSurfaceID(raw: client))
            update.contentDamage = cells.map { x, y in
                RenderRect(
                    x: Float(x - 1) * size.w / 16, y: Float(y - 1) * size.h / 16,
                    w: 3 * size.w / 16, h: 3 * size.h / 16)
            }
            return update
        }
        return transaction
    }

    /// The layers that filter what lies behind them: two materials, one of
    /// which holds the other, and a clear blur.
    static let backdrops: Set<UInt64> = [4, 8, 12]

    /// Put the backdrops into the scene, or take them out.
    static func show(_ shown: Bool) -> Transaction {
        var transaction = Transaction(contextId: compositorContextId)
        for id in backdrops.sorted() {
            if shown {
                transaction.inserted.append(
                    LayerInserted(nodeId: id, parentId: id > 9 ? id - 8 : 0, index: .max))
            } else {
                transaction.detached.append(LayerDetached(nodeId: id))
            }
        }
        return transaction
    }

    /// `absent` names the backdrops that are not in the scene.
    static func edit(
        _ step: Int, _ random: inout Random, absent: Set<UInt64> = []
    ) -> Transaction {
        var transaction = Transaction(contextId: compositorContextId)
        var id = 1 + random.next(UInt64(layers.count))
        if absent.contains(id) { id -= 1 }
        var update = LayerPropertyUpdate(nodeId: id)
        switch random.next(7) {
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
        case 4 where id != 7:
            func length(_ bound: UInt64) -> Float { Float(random.next(bound * 10)) / 10 }
            update.clip = .some(
                random.next(4) == 0
                    ? nil : clip(length(16), length(16), 6 + length(40), 6 + length(34)))
        case 5:
            let scale = 0.7 + Float(random.next(12)) / 20
            update.transform = .scale(scale, scale, 1)
        default:
            let size = Bounds(w: Float(8 + random.next(60)), h: Float(8 + random.next(50)))
            update.bounds = size
            if id % 4 == 3 { update.contentSample = sample(over: size) }
        }
        transaction.propertyUpdates = [update]
        return transaction
    }

    /// A material, a clear blur and a painting with an image of its own, to lie
    /// still under the window of a stack 64 pixels wide.
    static func stillLayers() -> [LayerCreated] {
        func backdrop(
            _ id: UInt64, sigma: Float?, x: Float, y: Float, w: Float, h: Float
        ) -> LayerCreated {
            var layer = FrameDriverTests.layer(id, x: x, y: y, w: w, h: h)
            layer.backdropAttachment = BackdropAttachment(
                materialRole: .default, clearBlurSigma: sigma, blendingMode: .behindWindow,
                state: .active, appearance: .auto, emphasized: false, mask: .none,
                shape: .rect((0, 0, w, h)))
            return layer
        }
        var painted = FrameDriverTests.layer(13, x: 0, y: 14, w: 46, h: 40)
        painted.initialContent = .paint(painting(of: 10))
        painted.visualStyle = VisualStyle(cornerRadii: (12, 12, 12, 12))
        return [
            backdrop(11, sigma: nil, x: 10, y: 4, w: 40, h: 22),
            backdrop(12, sigma: 2, x: 4, y: 28, w: 20, h: 20), painted,
        ]
    }

    /// What of `stillLayers()` the image of the stack takes in a frame that
    /// moves the window between two places, by turns. Memory runs short before
    /// `shortage`.
    static func checkStillLayers(
        _ group: FrameComposition.Group, step: Int, shortage: Int
    ) {
        var (filters, backdrops) = (0, 0)
        for pass in group.materialize.passes {
            switch pass {
            case .filter: filters += 1
            case .backdrop: backdrops += 1
            case .clear, .restore, .draw: break
            }
        }
        for pass in group.foreground.passes {
            switch pass {
            case .filter, .backdrop: Issue.record("step \(step) draws glass over the stack")
            case .clear, .restore, .draw: break
            }
        }
        let kept = group.read.subtracting(group.write)
        switch step {
        case 1, shortage:
            #expect(kept.isEmpty && backdrops == 2, "step \(step)")
            #expect(group.materialize.paintings.count == 1, "step \(step)")
            // The first frame filtered the material, and that was kept.
            #expect(filters == (step == 1 ? 0 : 1), "step \(step)")
        // The window started further to the left.
        case 2: #expect(!kept.isEmpty && !group.write.isEmpty, "step \(step)")
        default: #expect(group.write.isEmpty, "step \(step)")
        }
    }

    @Test(arguments: 1...12 as ClosedRange<UInt64>)
    func gpuHeadless_aRepairedFrameShowsWhatARedrawDoes(seed: UInt64) throws {
        try compareWithRedraws(seed: seed, steps: 40, isDirect: false)
    }

    /// The display's images take the scene themselves until a copy, a backdrop
    /// or a conversion needs a composition, which then stays a while.
    @Test(arguments: 1...6 as ClosedRange<UInt64>)
    func gpuHeadless_aFrameDrawnIntoTheDisplaysImageShowsWhatARedrawDoes(seed: UInt64) throws {
        try compareWithRedraws(seed: seed, steps: 170, isDirect: true)
    }

    @Test func gpuHeadless_repairAcrossSamplesOfOnePublication() throws {
        var scene = Self.scene()
        // Move the window, its shadow and its nested glass together.
        scene.animationsAdded = [
            AnimationRecord(
                id: AnimationID(raw: 1), layerId: 4,
                animation: .basic(
                    BasicAnimation(
                        keyPath: .positionX, fromValue: 38, toValue: 73, duration: 1,
                        timingFunction: .linear)))
        ]
        try withNativeFrames(scene, side: Self.side, scale: 1.25) { frames in
            frames.target.materialBlur = Self.blur
            try frames.commit(ClientImage().rgba)
            let image = try frames.makeImage()
            let history = FinalPassHistory()
            let base = frames.snapshot
            let early = try #require(base.samplingAnimations(at: 250_000_000))
            let late = try #require(base.samplingAnimations(at: 750_000_000))
            var partial = false
            for (step, sample) in [base, late, early, base].enumerated() {
                frames.snapshot = sample
                let frame = frames.prepare()
                let rendered = try frames.render(frame, into: image, history: history)
                if rendered.written != nil { partial = true }
                guard try frames.compare(image, frames.redraw(), "sample \(step)") else { return }
                frames.answer()
            }
            #expect(partial)
        }
    }

    private func compareWithRedraws(seed: UInt64, steps: Int, isDirect: Bool) throws {
        let copied = 12
        let converted = 82..<88
        // They read a composition while they show.
        let backdrops = isDirect ? 40..<70 : 8..<38
        // Each need keeps the composition for the frames after it.
        let composed = [copied..<(copied + 1), backdrops, converted].map {
            $0.lowerBound..<($0.upperBound + CompositionRetention.heldFrames)
        }
        try withNativeFrames(Self.scene(), side: Self.side, scale: 1.25) { frames in
            try frames.edit(Self.show(false))
            frames.isDirect = isDirect
            frames.target.materialBlur = Self.blur
            let half = frames.output.width / 2
            // The images one display cycles through, and those of two copies:
            // one that takes only what changed, and a scaled one with a
            // pointer of its own.
            let images = [
                try frames.makeImage(), try frames.makeImage(), try frames.makeImage(),
            ]
            let whole = try frames.makeImage()
            let scaled = try frames.makeImage(width: half, height: half)
            let history = FinalPassHistory()
            frames.pipeline = !isDirect && seed % 2 == 0 ? FinalPassTests.sRGB8 : nil
            var random = Random(state: seed)
            // When the system runs short of memory, apart from the edits.
            var pressure = Random(state: seed + 100)
            var client = ClientImage()
            try frames.commit(client.rgba)
            var sizes: [UInt64: Bounds] = [:]
            var holdsCopy = false
            var reused = 0
            var disjoint = 0
            var blended = 0
            var painted = 0
            var filters: [Filter: Int] = [:]
            var spread = 0
            for step in 0..<steps {
                if isDirect {
                    frames.pipeline = converted.contains(step) ? FinalPassTests.sRGB8 : nil
                }
                if step == backdrops.lowerBound || step == backdrops.upperBound {
                    try frames.edit(Self.show(backdrops.contains(step)))
                }
                if step > 0 {
                    let absent = backdrops.contains(step) ? [] : Self.backdrops
                    let edit =
                        step % 3 == 0
                        ? Self.editCells(&client, sizes: sizes, step: step, &random)
                        : Self.edit(step, &random, absent: absent)
                    if step % 3 == 0 { try frames.commit(client.rgba) }
                    for update in edit.propertyUpdates {
                        if let bounds = update.bounds { sizes[update.nodeId] = bounds }
                    }
                    try frames.edit(edit)
                }
                let cursor =
                    random.next(4) == 0
                    ? nil : Self.arrow(Int32(random.next(170)) - 10, Int32(random.next(170)) - 10)
                let isCopied = !isDirect || step == copied
                let frame = frames.prepare(cursor: cursor, isCopied: isCopied)
                #expect(
                    frame.isDirect == (isDirect && !composed.contains { $0.contains(step) }),
                    "seed \(seed) step \(step)")
                let copies = [
                    FrameRenderer.CopyTarget(
                        .init(
                            id: 1, source: frames.output, width: frames.output.width,
                            height: frames.output.height,
                            repair: holdsCopy && !frame.damage.full ? frame.damage.repair : nil),
                        into: whole),
                    FrameRenderer.CopyTarget(
                        .init(
                            id: 2, source: frames.output, width: half, height: half,
                            pointer: cursor.map {
                                RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                            }), into: scaled, cursor: cursor),
                    // The same again, for the CPU to read.
                    FrameRenderer.CopyTarget(
                        .init(
                            id: 3, source: frames.output, width: half, height: half,
                            pointer: cursor.map {
                                RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                            }, readsBack: true), into: nil, cursor: cursor),
                ]
                let slot = Int(random.next(3))
                let rendered = try frames.render(
                    frame, into: images[slot], history: history, copies: isCopied ? copies : [])
                #expect(rendered.copies.failed.isEmpty)
                holdsCopy = isCopied
                if rendered.written != nil { reused += 1 }
                if frame.damage.repair.rectangleCount > 1 { disjoint += 1 }
                if rendered.graph.storage[.pointerBlend] != nil { blended += 1 }
                let composition = rendered.scene.composition
                for case .backdrop(let backdrop) in composition.passes {
                    guard let filter = Self.filter(of: backdrop, in: composition) else {
                        spread += 1
                        continue
                    }
                    filters[filter, default: 0] += 1
                }
                let paintsInPlace = composition.passes.contains {
                    if case .draw(let pieces) = $0 {
                        pieces.contains(where: \.inPlace)
                    } else {
                        false
                    }
                }
                if paintsInPlace { painted += 1 }

                let name = "seed \(seed) step \(step), \(frame.isDirect ? "direct" : "kept")"
                let shown = try frames.converted(frames.redraw(with: cursor))
                guard try frames.compare(images[slot], shown, name) else { return }
                if isCopied {
                    let redrawn = try frames.redraw()
                    guard try frames.compare(whole, redrawn, "\(name), copied") else { return }
                    let expected = try frames.makeImage(width: half, height: half)
                    try frames.scale(redrawn, copies[1].copy, into: expected, cursor)
                    guard try frames.compare(scaled, expected, "\(name), scaled") else { return }
                    let rows = try requireValue(rendered.copies.rows[3], "no rows")
                    let isRead = try frames.pixels(of: rows) == frames.pixels(of: expected)
                    #expect(isRead, "\(name), read")
                    guard isRead else { return }
                }
                let isAccepted = random.next(10) != 0
                frames.answer(isAccepted: isAccepted)
                if !isAccepted { holdsCopy = false }
                if pressure.next(8) == 0 {
                    // Every submission has finished, so all that can be made
                    // again goes. The next repair must not show that.
                    try frames.finish()
                    frames.renderer.relieveMemory()
                }
            }
            #expect(reused > 10, "only \(reused) frames repaired an image shown before")
            #expect(disjoint > 5, "only \(disjoint) frames repaired separate areas")
            #expect(painted > 3, "only \(painted) frames drew a painting's commands")
            #expect(filters[.whole] != nil && filters[.mended] != nil, "materials were \(filters)")
            #expect(spread > 2, "only \(spread) frames drew a clear blur")
            if frames.pipeline != nil || isDirect { #expect(blended > 0) }
        }
    }
}
