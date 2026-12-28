@testable import FrameExecution
@testable import FramePlanning
import NucleusGraphics
internal import NucleusRendering
import RenderModel
import SkiaGraphiteBridge
import Testing
import Vulkan

@testable import Renderer

/// Frames repaired one after another, into display images reused in any order,
/// hold what drawing each frame whole gives, and so do their copies, which
/// leave the pointer out. That stands through moves, reorders, fades, clips
/// that end inside a pixel, new client content, backdrops over backdrops, a
/// stack of layers kept from frame to frame, a pointer that comes and goes,
/// color conversion and frames the display refuses. Frames drawn into the
/// display's images themselves hold it too, also as the output changes to an
/// image of its own and back.
///
/// A whole frame still leaves out what it finds covered. `WholeRedraw` leaves
/// out nothing, so both are held against it as well.
@MainActor
@Suite struct RepairPixelTests {
    nonisolated static let side: UInt32 = 160
    private static let layers: ClosedRange<UInt64> = 1...14
    nonisolated static let client: UInt32 = 5
    /// With one that samples most of so small an output, few frames would be
    /// repaired in part or find what a material samples filtered.
    static let blur = DualKawase(levels: 2, offset: 1.5)

    /// What a repaired frame has to get right at least now and then for a run
    /// to say anything of it.
    private enum Situation: CaseIterable {
        /// A drawn texture ends inside a pixel.
        case fractionalEdge
        /// Several layers draw the client's image.
        case repeatedContent
        case disjointRepair
        /// A backdrop samples what another drew.
        case nestedRead
        /// A material samples what lies behind its window, which draws first.
        case behindWindow
        /// A material is drawn from what earlier frames filtered, all of it or
        /// all but a part.
        case reusedFilter
    }

    private nonisolated static func situations(
        of frame: PreparedFrame, drawn encoded: EncodedFrame
    ) -> Set<Situation> {
        var found: Set<Situation> = []
        let composition = encoded.scene.composition
        var filtered = Region()
        for pass in composition.passes {
            switch pass {
            case .clear, .restore: break
            case .filter(let filtering):
                if !filtered.intersection(Region(filtering.reads)).isEmpty {
                    found.insert(.nestedRead)
                }
                if filtering.material.source < filtering.material.operation {
                    found.insert(.behindWindow)
                }
            case .backdrop(let backdrop):
                let filter = backdrop.filter
                if filter.blur == nil, !filtered.intersection(Region(filter.reads)).isEmpty {
                    found.insert(.nestedRead)
                }
                filtered.formUnion(backdrop.draws)
                switch Self.filter(of: backdrop, in: composition) {
                case .kept, .mended: found.insert(.reusedFilter)
                case .whole, nil: break
                }
            case .draw(let pieces):
                for piece in pieces {
                    if case .textureQuad(let quad) = frame.plan.ops[piece.operation],
                        quad.dst.exactPixels == nil
                    {
                        found.insert(.fractionalEdge)
                    }
                }
            }
        }
        if composition.clientOperations.count > 1 { found.insert(.repeatedContent) }
        if frame.damage.repair.rectangleCount > 1 { found.insert(.disjointRepair) }
        return found
    }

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

    /// Layers with rounded masks, and the parent of one. Without a scale their
    /// content fills its mask over whole pixels, as a window's does at rest.
    /// Where content ends across a corner of its mask, Graphite antialiases
    /// the mask one of two ways, depending on where else the draw is cut.
    /// `RoundedMaskPixelTests` keeps that case until a renderer ends it.
    private static let unscaled: Set<UInt64> = [2, 7, 10]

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
        var revision: UInt64 = 1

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
        image.revision += 1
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
    static let materials: Set<UInt64> = [4, 12]
    static let clearBlurs: Set<UInt64> = [8]
    static let backdrops = materials.union(clearBlurs)

    /// Put `layers` into the scene, or take them out.
    static func show(_ shown: Bool, _ layers: Set<UInt64> = backdrops) -> Transaction {
        var transaction = Transaction(contextId: compositorContextId)
        for id in layers.sorted() {
            if shown {
                transaction.inserted.append(
                    LayerInserted(nodeId: id, parentId: id > 9 ? id - 8 : 0, index: .max))
            } else {
                transaction.detached.append(LayerDetached(nodeId: id))
            }
        }
        return transaction
    }

    /// `absent` names the backdrops that are not in the scene. `scalesMasks`
    /// has the layers of `unscaled` scale too.
    static func edit(
        _ step: Int, _ random: inout Random, absent: Set<UInt64> = [], scalesMasks: Bool = false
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
        case 5 where scalesMasks || !unscaled.contains(id):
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

    /// A client's surface, a translucent layer over all of it, and a small
    /// translucent window that moves over both. Two drivers draw it: one that
    /// keeps the stack beneath the window, and one that draws every frame
    /// whole.
    @MainActor @safe private final class StackedScene {
        let cached: FrameDriver
        let whole: FrameDriver
        /// Whether the output converts its colors.
        let convert: Bool
        /// The client's content, a pixel of which follows from its revision.
        private(set) var client: (revision: UInt64, image: nucleus.skia.RasterImage)
        private(set) var snapshot: RenderSnapshot
        private(set) var serial: UInt64 = 0

        private let device: VulkanDeviceLifetime
        private let context: nucleus.skia.GraphiteContext
        private let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        // No renderer owns the compiled scene, so both draw from one.
        private let scene = CompiledScene()

        /// The window shows the client too where `repeatClient`, and moves over
        /// `stillLayers()` as well where `hasGlass`.
        init(
            device: VulkanDeviceLifetime, context: nucleus.skia.GraphiteContext, convert: Bool,
            repeatClient: Bool = false, hasGlass: Bool = false
        ) throws {
            self.device = device
            unsafe self.context = context
            self.convert = convert
            func makeDriver() throws -> FrameDriver {
                try requireValue(
                    unsafe FrameDriver(
                        context: context, resourceHost: SwiftResourceHost(),
                        wakeSink: RendererTestWakeSink(),
                        limits: .init(deviceBytes: 0, stackSaving: 1)), "no frame driver")
            }
            cached = try makeDriver()
            whole = try makeDriver()
            client = (1, Self.content(revision: 1))
            var setup = Transaction(contextId: compositorContextId)
            var base = FrameDriverTests.layer(1, x: 0, y: 0, w: 64, h: 64)
            base.initialContent = .external(ClientSurfaceID(raw: RepairPixelTests.client))
            var middle = FrameDriverTests.layer(2, x: 0, y: 0, w: 64, h: 64)
            middle.visualStyle = VisualStyle(backgroundColor: Color(0.2, 0.4, 0.6, 0.4))
            var window = FrameDriverTests.layer(3, x: 4, y: 8, w: 24, h: 28)
            window.visualStyle = VisualStyle(backgroundColor: Color(0.8, 0.2, 0.4, 0.6))
            if repeatClient {
                window.initialContent = .external(ClientSurfaceID(raw: RepairPixelTests.client))
            }
            setup.created =
                [base, middle] + (hasGlass ? RepairPixelTests.stillLayers() : []) + [window]
            setup.inserted = setup.created.map {
                LayerInserted(nodeId: $0.nodeId, parentId: 0, index: .max)
            }
            try store.ingest(setup).get()
            snapshot = try requireValue(store.publish(), "no scene")
            store.markPresented()
        }

        func shutdown() {
            cached.shutdown()
            whole.shutdown()
        }

        static func target(_ output: UInt64) -> RenderTarget {
            var target = RenderTargetAssembly.make(
                .init(
                    outputId: output, logicalRect: .init(width: 64, height: 64),
                    pixelSize: .init(width: 64, height: 64), fractionalScale: 1))
            target.materialBlur = RepairPixelTests.blur
            return target
        }

        private static func content(revision: UInt64) -> nucleus.skia.RasterImage {
            var rgba = [[UInt8]](repeating: [80, 40, 70, 255], count: 64 * 64).flatMap { $0 }
            rgba[(16 * 64 + 16) * 4] = UInt8(revision * 80)
            return nucleus.skia.makeRasterImageRGBA(64, 64, rgba.span)
        }

        /// Change the client beneath the window inside the known repair. Only
        /// the resource generation exposes this to the stationary stack.
        func commit(revision: UInt64) {
            client = (revision, Self.content(revision: revision))
        }

        /// Have the window lie at one of two places, by turns.
        func move(_ step: Int) throws {
            var update = LayerPropertyUpdate(nodeId: 3)
            update.position = Point2D(x: step.isMultiple(of: 2) ? 12 : 8, y: 8)
            var change = Transaction(contextId: compositorContextId)
            change.propertyUpdates = [update]
            try store.ingest(change).get()
            snapshot = try requireValue(store.publish(), "no scene")
            store.markPresented()
        }

        func nextSerial() -> UInt64 {
            serial += 1
            return serial
        }

        /// Draw the scene for `output` with `driver`, whose display has yet to
        /// answer. `name` is the capture's, without how it was drawn.
        func draw(
            with driver: FrameDriver, output: UInt64 = 1, lock: UInt64 = 0,
            isPending: Bool = false, name: String? = nil
        ) throws -> (encoded: EncodedFrame, pixels: [UInt8]) {
            let serial = nextSerial()
            let isWhole = driver === whole
            let resolver = TestFrameResourceResolver()
            resolver.paintContents = RepairPixelTests.paintings
            let id = UInt64(RepairPixelTests.client)
            if isPending { resolver.pendingAcquires.insert(id) }
            unsafe resolver.textures[.init(role: .content, handle: .init(raw: id))] =
                unsafe driver.recorder.makeTextureImage(client.image)
            let frame = driver.prepare(
                .init(
                    snapshot: snapshot, damage: snapshot.damage, target: Self.target(output),
                    frame: FrameInfo(outputId: output, frameSerial: serial, fullDamage: isWhole)),
                content: resolver, colorPipeline: convert ? FinalPassTests.sRGB8 : nil,
                generations: FrameGenerations(lock: lock, clients: [id: client.revision]),
                scene: scene)
            let surface = unsafe driver.recorder.makeOffscreenSurface(64, 64, .standard)
            let name = name.map { "repair-stack-\($0)-\(isWhole ? "whole" : "partial")" }
            return try VulkanFrameCapture.record(name, device: device) {
                let result = try unsafe requireValue(
                    driver.render(frame, into: surface, resolver: resolver) { recording, _ in
                        unsafe context.submitAsync(recording, serial)
                    }, "recording failed")
                try requireTrue(result.submitted, "submission failed")
                try requireTrue(
                    unsafe waitForGraphiteSerial(context: context, serial: serial),
                    "submission did not retire")
                let pixels = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "no readback")
                if let name {
                    try VulkanFrameCapture.save(
                        name, shown: pixels, repair: frame.damage.repair,
                        written: result.encoded.written)
                }
                return (result.encoded, pixels)
            }
        }
    }

    /// One output's stack is kept. Another draws its frames without it, and
    /// never takes the image from the first. Once the image gave way, the
    /// next frame draws the stack again, into another one.
    @Test func gpuHeadless_aSecondOutputAndAnEvictionLeaveTheStackRight() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "Retained stack"
        ) { device, context, _ in
            let stacked = try unsafe StackedScene(device: device, context: context, convert: true)
            defer { stacked.shutdown() }
            let storage = stacked.cached.stores.storage
            for step in 0...7 {
                if step > 0 { try stacked.move(step) }
                if step == 5 {
                    // Every submission has finished, so the stack can go.
                    let evictions = storage.evictions
                    storage.finished(through: stacked.serial)
                    stacked.cached.relieveMemory()
                    #expect(storage.evictions > evictions)
                }
                for output: UInt64 in [1, 2] {
                    let name: String? =
                        switch (step, output) {
                        case (3, 2): "second"
                        case (5, 1): "evicted"
                        default: nil
                        }
                    let expected = try stacked.draw(with: stacked.whole, output: output, name: name)
                    let drawn = try stacked.draw(with: stacked.cached, output: output, name: name)
                    stacked.whole.stores.accept(output)
                    stacked.cached.stores.accept(output)
                    try requireTrue(
                        drawn.pixels == expected.pixels,
                        "step \(step) of output \(output) differs from full replay")
                    let group = drawn.encoded.scene.group
                    if step == 0 || output == 2 {
                        #expect(group == nil)
                        continue
                    }
                    let work = try requireValue(group, "no group for step \(step)")
                    switch step {
                    case 1, 5: #expect(work.write == work.read)
                    case 2: #expect(!work.write.isEmpty && work.write != work.read)
                    default: #expect(work.write.isEmpty)
                    }
                }
            }
        }
    }

    /// Glass that lies still is part of the stack, with the painting over it.
    /// It is drawn into the image once, and again only when that gave way with
    /// what was filtered.
    @Test(arguments: [false, true])
    func gpuHeadless_aStackWithGlassMatchesReplay(convert: Bool) throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "Retained stack"
        ) { device, context, _ in
            let stacked = try unsafe StackedScene(
                device: device, context: context, convert: convert, hasGlass: true)
            defer { stacked.shutdown() }
            let shortage = 5
            for step in 0...8 {
                if step > 0 { try stacked.move(step) }
                if step == shortage {
                    stacked.cached.stores.storage.finished(through: stacked.serial)
                    stacked.cached.relieveMemory()
                }
                let expected = try stacked.draw(with: stacked.whole)
                let drawn = try stacked.draw(with: stacked.cached)
                stacked.whole.stores.accept(1)
                stacked.cached.stores.accept(1)
                try requireTrue(
                    drawn.pixels == expected.pixels, "step \(step) differs from full replay")
                let group = drawn.encoded.scene.group
                if step == 0 {
                    #expect(group == nil)
                } else {
                    Self.checkStillLayers(
                        try requireValue(group, "no stack in step \(step)"), step: step,
                        shortage: shortage)
                }
            }
        }
    }

    /// The lower client stays visible beneath the moving translucent
    /// foreground. A reversal can read the entire repair from the group.
    @Test(arguments: [false, true], [false, true])
    func gpuHeadless_retainedStackMatchesReplay(convert: Bool, repeatClient: Bool) throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "Retained stack"
        ) { device, context, recorder in
            let stacked = try unsafe StackedScene(
                device: device, context: context, convert: convert, repeatClient: repeatClient)
            let reference = unsafe WholeRedraw(context: context, recorder: recorder)
            defer { stacked.shutdown() }
            // Repeat the reversal while the client has pending acquires.
            // The group must age out even if the frame geometry still fits.
            let acquiring = 11..<(11 + CompositionRetention.heldFrames)
            let recovered = acquiring.upperBound + 1
            for step in 0...recovered {
                if step > 0 { try stacked.move(step) }
                if step == 4 { stacked.commit(revision: 2) }
                let name =
                    convert && !repeatClient && (step == 1 || step == 3) ? "\(step)" : nil
                var expected: [UInt8] = []
                for driver in [stacked.whole, stacked.cached] {
                    let whole = driver === stacked.whole
                    let (encoded, pixels) = try stacked.draw(
                        with: driver, lock: step >= 5 ? 1 : 0,
                        isPending: acquiring.contains(step), name: name)
                    let group = encoded.scene.group
                    if whole {
                        expected = pixels
                        #expect(group == nil)
                    } else {
                        try requireTrue(pixels == expected, "step \(step) differs from full replay")
                        // Converted colors have only the replay to match.
                        if !convert {
                            let redrawn = try reference.pixels(
                                of: stacked.snapshot, on: StackedScene.target(1),
                                clients: [Self.client: stacked.client.image],
                                serial: stacked.nextSerial())
                            try requireTrue(pixels == redrawn, "step \(step) differs from a redraw")
                        }
                        if acquiring.contains(step) {
                            #expect(group == nil)
                            #expect(encoded.clients.acquired == [UInt64(Self.client)])
                        } else if step == 0 || step == 8 {
                            #expect(group == nil)
                        } else {
                            let work = try requireValue(group, "no group for step \(step)")
                            if step == 2 {
                                #expect(!work.write.isEmpty && work.write != work.read)
                            } else if [3, 6, 7, 10, recovered].contains(step) {
                                #expect(work.write.isEmpty)
                                let clients = encoded.clients.sampled
                                let paths = encoded.clients.contributions.map(\.path)
                                if repeatClient {
                                    #expect(clients == [UInt64(Self.client)])
                                    #expect(paths == [.retained, .sampled])
                                } else {
                                    #expect(clients.isEmpty)
                                    #expect(paths == [.retained])
                                }
                            } else {
                                #expect(work.write == work.read)
                            }
                        }
                    }
                    if step == 7 && !whole {
                        driver.stores.refuse(1)
                    } else {
                        driver.stores.accept(1)
                    }
                }
            }
        }
    }

    @Test(arguments: 1...12 as ClosedRange<UInt64>)
    func gpuHeadless_aRepairedFrameMatchesOneDrawnWhole(seed: UInt64) throws {
        try compareWithWholeFrames(seed: seed, steps: 40, isDirect: false)
    }

    /// The display's images take the scene themselves until a copy, a
    /// backdrop or a conversion needs a composition, which then stays a while.
    @Test(arguments: 1...6 as ClosedRange<UInt64>)
    func gpuHeadless_aFrameDrawnIntoTheDisplaysImageMatchesOneDrawnWhole(seed: UInt64) throws {
        try compareWithWholeFrames(seed: seed, steps: 200, isDirect: true)
    }

    private func compareWithWholeFrames(seed: UInt64, steps: Int, isDirect: Bool) throws {
        /// What a step of a direct run needs a composition for.
        let copied = 20
        let blurred = 100..<122
        let converted = 120..<125
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        try store.ingest(Self.scene()).get()
        if isDirect { try store.ingest(Self.show(false)).get() }
        var target = RenderTargetAssembly.make(
            .init(
                outputId: 1, logicalRect: .init(width: 128, height: 128),
                pixelSize: .init(width: Self.side, height: Self.side), fractionalScale: 1.25))
        target.materialBlur = Self.blur
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "RepairPixelTests"
        ) { device, context, recorder in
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
            let reference = unsafe WholeRedraw(context: context, recorder: recorder)
            func makeSurface(_ driver: FrameDriver) -> nucleus.skia.Surface {
                unsafe driver.recorder.makeOffscreenSurface(
                    Int32(Self.side), Int32(Self.side), .standard)
            }
            // The images one display cycles through, and what each lacks.
            final class Slot {}
            let slots = [Slot(), Slot(), Slot()]
            let images = unsafe slots.map { _ in unsafe makeSurface(repairing) }
            let wholeImage = unsafe makeSurface(whole)
            let copies = unsafe (repairing: makeSurface(repairing), whole: makeSurface(whole))
            let history = FinalPassHistory()
            var pipeline = !isDirect && seed % 2 == 0 ? FinalPassTests.sRGB8 : nil
            var serial: UInt64 = 0
            // Keep the history leading up to the edit, including target
            // rotation and refused frames. Stop after a sparse edit that
            // can reuse the display image as well as the composition.
            var captureStep: Int?
            var capturedReuse = false
            var pointerStep: Int?
            let clientReference = PlanTextureReference(
                role: .content, handle: PlanTextureHandle(raw: UInt64(Self.client)))
            /// Draw the scene's operations alone, all of them and no pointer.
            func redraw(_ snapshot: RenderSnapshot, image: ClientImage) throws -> [UInt8] {
                serial += 1
                let source = image.rgba
                let decoded = nucleus.skia.makeRasterImageRGBA(16, 16, source.span)
                return try reference.pixels(
                    of: snapshot, on: target,
                    in: PreparedFrame.compositionRange(of: .standard, through: pipeline),
                    paintings: Self.paintings, clients: [Self.client: decoded], serial: serial)
            }
            // No renderer owns the compiled scene, so both draw from one.
            let scene = CompiledScene()
            /// Draw a frame whole, or repair the display's image `slot`.
            func pixels(
                _ driver: FrameDriver, _ snapshot: RenderSnapshot, image: ClientImage,
                cursor: CursorComposition, slot: Int?, isCopied: Bool, step: Int
            ) throws -> (
                shown: [UInt8], copied: [UInt8], damage: FrameDamage, written: Region?,
                isDirect: Bool, situations: Set<Situation>
            ) {
                serial += 1
                let source = image.rgba
                let resolver = TestFrameResourceResolver()
                resolver.paintContents = Self.paintings
                let decoded = nucleus.skia.makeRasterImageRGBA(16, 16, source.span)
                unsafe resolver.textures[clientReference] =
                    unsafe driver.recorder.makeTextureImage(decoded)
                let surface = unsafe slot.map { unsafe images[$0] } ?? wholeImage
                let copy = unsafe slot == nil ? copies.whole : copies.repairing
                let frame = driver.prepare(
                    FramePlanRequest(
                        snapshot: snapshot, damage: snapshot.damage, target: target,
                        frame: FrameInfo(outputId: 1, frameSerial: serial, fullDamage: slot == nil)),
                    content: resolver, colorPipeline: pipeline, cursor: cursor,
                    copies: isCopied ? [1] : [],
                    targetHoldsComposition: isDirect && slot != nil,
                    generations: FrameGenerations(clients: [UInt64(Self.client): image.revision]),
                    scene: scene)
                if VulkanFrameCapture.enabled, seed == 1, !capturedReuse, slot != nil,
                    step > 0, step % 3 == 0, !frame.damage.full,
                    frame.damage.repair.rectangleCount > 1, frame.isDirect == isDirect
                {
                    captureStep = step
                }
                // Conversion blends the pointer into its own image. Record
                // the same visible pointer on both paths through the scene.
                if VulkanFrameCapture.enabled, seed == 1, isDirect, slot != nil,
                    pointerStep == nil, frame.convertsThroughFinalPass, cursor.image != nil
                {
                    pointerStep = step
                }
                let path = pointerStep == step ? "pointer" : isDirect ? "direct" : "composed"
                let variant = slot == nil ? "whole" : "partial"
                let name =
                    captureStep == step || pointerStep == step
                    ? "repair-\(path)-\(step)-\(variant)" : nil
                return try VulkanFrameCapture.record(name, device: device) {
                    let result = try unsafe requireValue(
                        driver.render(
                            frame, into: surface, resolver: resolver,
                            finalPassTarget: slot.map { history.target(for: slots[$0]) },
                            copies: isCopied
                                ? [
                                    FrameCopyTarget(
                                        copy: FrameGraph.Copy(
                                            id: 1, source: frame.composition.output,
                                            width: copy.width(), height: copy.height()),
                                        surface: copy, cursor: nil)
                                ] : []
                        ) { recording, _ in
                            unsafe context.submitAsync(recording, serial)
                        }, "frame \(serial) failed")
                    try requireTrue(result.submitted, "frame \(serial) was not submitted")
                    try requireTrue(
                        unsafe waitForGraphiteSerial(context: context, serial: serial),
                        "frame \(serial) did not complete")
                    let shown = try requireValue(
                        unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                        "no readback")
                    let copied =
                        isCopied
                        ? try requireValue(
                            unsafe readGraphiteSurfaceRGBA(context: context, surface: copy),
                            "no readback of the copy") : []
                    if let name {
                        try VulkanFrameCapture.save(
                            name, shown: shown, copied: copied, repair: frame.damage.repair,
                            written: result.encoded.written)
                    }
                    return (
                        shown, copied, frame.damage, result.encoded.written, frame.isDirect,
                        Self.situations(of: frame, drawn: result.encoded)
                    )
                }
            }

            var random = Random(state: seed)
            // When the system runs short of memory, apart from the edits.
            var pressure = Random(state: seed + 100)
            var shortages = 0
            var image = ClientImage()
            var sizes: [UInt64: Bounds] = [:]
            var sparse = 0
            var partial = 0
            var reused = 0
            var situations: [Situation: Int] = [:]
            var direct: [Bool] = []
            var pointer: OutputCursor?
            let arrow = [[UInt8]](repeating: [16, 96, 32, 128], count: 12 * 12).flatMap { $0 }
            for step in 0..<steps {
                let hasBackdrops = !isDirect || blurred.contains(step)
                if isDirect {
                    pipeline = converted.contains(step) ? FinalPassTests.sRGB8 : nil
                    if step == blurred.lowerBound || step == blurred.upperBound {
                        try store.ingest(Self.show(hasBackdrops)).get()
                    }
                }
                if step > 0 {
                    let edit =
                        step % 3 == 0
                        ? Self.editCells(&image, sizes: sizes, step: step, &random)
                        : Self.edit(step, &random, absent: hasBackdrops ? [] : Self.backdrops)
                    for update in edit.propertyUpdates {
                        if let bounds = update.bounds { sizes[update.nodeId] = bounds }
                    }
                    try store.ingest(edit).get()
                }
                let snapshot = try requireValue(store.publish(), "no room for the scene")
                store.markPresented()
                let next =
                    random.next(4) == 0
                    ? nil
                    : OutputCursor(
                        pixels: arrow, width: 12, height: 12, x: Int32(random.next(170)) - 10,
                        y: Int32(random.next(170)) - 10, generation: 1)
                let slot = Int(random.next(3))
                let isCopied = !isDirect || step == copied
                let repaired = try pixels(
                    repairing, snapshot, image: image,
                    cursor: CursorComposition(previous: pointer, image: next), slot: slot,
                    isCopied: isCopied, step: step)
                let expected = try pixels(
                    whole, snapshot, image: image, cursor: CursorComposition(image: next),
                    slot: nil, isCopied: isCopied, step: step)
                if captureStep == step { capturedReuse = repaired.written != nil }
                direct.append(repaired.isDirect)
                whole.stores.accept(1)
                if random.next(10) == 0 {
                    repairing.stores.refuse(1)
                } else {
                    repairing.stores.accept(1)
                    pointer = next
                }
                // Every submission has finished, so all that can be drawn
                // again goes. The next repair must not show that.
                if pressure.next(8) == 0 {
                    shortages += 1
                    repairing.stores.storage.finished(through: serial)
                    repairing.relieveMemory()
                }
                if repaired.written != nil { reused += 1 }
                if !repaired.damage.full {
                    partial += 1
                    for situation in repaired.situations { situations[situation, default: 0] += 1 }
                }
                if step % 3 == 0, !repaired.damage.full,
                    repaired.damage.repair.rectangleCount > 1
                {
                    sparse += 1
                }
                let redrawn = try redraw(snapshot, image: image)
                // Converted colors have only the whole frame to match, and the
                // redraw has no pointer to compare where one shows.
                var pairs = [
                    ("shown", repaired.shown, expected.shown, OutputCursor?.none),
                    ("copied", repaired.copied, expected.copied, nil),
                ]
                if isCopied { pairs.append(("copied, redrawn", repaired.copied, redrawn, nil)) }
                if pipeline == nil {
                    pairs.append(("shown, redrawn", repaired.shown, redrawn, next))
                }
                for (name, actual, wanted, hidden) in pairs where actual != wanted {
                    let wrong = zip(actual, wanted).enumerated().filter {
                        abs(Int($0.element.0) - Int($0.element.1)) > 1
                    }.map(\.offset).filter { offset in
                        guard let hidden else { return true }
                        let x = Int32(offset / 4 % Int(Self.side)) - hidden.x
                        let y = Int32(offset / 4 / Int(Self.side)) - hidden.y
                        return !(0..<hidden.width).contains(x)
                            || !(0..<hidden.height).contains(y)
                    }
                    guard let first = wrong.first else { continue }
                    let pixel = first / 4
                    let at = RegionRect(
                        x: Int32(pixel % Int(Self.side)), y: Int32(pixel / Int(Self.side)),
                        width: 1, height: 1)
                    // What drew there, in order, to find the draw at fault.
                    let drawn = PresentationWalk.lower(
                        tree: snapshot.tree, target: target, frame: FrameInfo(outputId: 1)
                    ).ops.filter { $0.footprint?.intersection(at) != nil }
                    Issue.record(
                        """
                        seed \(seed) step \(step), \(repaired.isDirect ? "direct" : "kept"): \
                        \(wrong.count) \(name) channels differ, first \
                        at (\(pixel % Int(Self.side)), \(pixel / Int(Self.side))): \
                        \(actual[first]) for \(wanted[first]); repaired \
                        \(repaired.damage.repair.rectangles), drawn by \(drawn)
                        """)
                    return
                }
            }
            if VulkanFrameCapture.enabled && seed == 1 {
                #expect(capturedReuse)
                if isDirect { #expect(pointerStep != nil) }
            }
            #expect(reused > 10, "only \(reused) frames repaired an image shown before")
            #expect(partial > 20, "only \(partial) frames were repaired in part")
            #expect(sparse > 5, "only \(sparse) client edits were repaired as separate areas")
            #expect(
                repairing.stores.storage.evictions > 0,
                "no image gave way in \(shortages) shortages")
            for situation in Situation.allCases {
                #expect(situations[situation] != nil, "no frame repaired in part had \(situation)")
            }
            guard isDirect else {
                #expect(!direct.contains(true), "a display that cannot hold the scene was given it")
                return
            }
            // Each need keeps the composition for the frames after it.
            let held = CompositionRetention.heldFrames
            let kept = [
                copied..<(copied + 1 + held),
                blurred.lowerBound..<(converted.upperBound + held),
            ]
            for step in 0..<steps {
                #expect(
                    direct[step] == !kept.contains { $0.contains(step) },
                    "step \(step) was \(direct[step] ? "" : "not ")drawn directly")
            }
        }
    }
}
