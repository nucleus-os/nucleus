import NucleusGraphics
internal import NucleusRendering
import PaintingVulkan
import RenderModel
import RendererVulkan
import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import CompositionVulkan
@testable import FrameExecution
@testable import FramePlanning
@testable import Renderer

extension Composer.Work {
    /// What was counted after `earlier`, by name.
    func since(_ earlier: Self) -> [String: Int] {
        func counts(_ work: Self) -> [String: Int] {
            Dictionary(
                uniqueKeysWithValues: Mirror(reflecting: work).children.compactMap { child in
                    guard let name = child.label, let count = child.value as? Int else {
                        return nil
                    }
                    return (name, count)
                })
        }
        return counts(self).merging(counts(earlier), uniquingKeysWith: -)
    }
}

/// The images a scene's clients lend it, and what its paintings draw.
final class NativeInputs: FrameInputs, FrameContentSource {
    var images: [FrameComposition.Content: CompositionImage] = [:]
    var acquires: [UInt64: Composer.SemaphorePoint] = [:]
    var paints = RepairPixelTests.paintings

    func image(of content: FrameComposition.Content) -> LentImage? {
        images[content].map { LentImage($0) }
    }

    func acquire(ofClientSurfaceID id: UInt64) -> Composer.SemaphorePoint? { acquires[id] }

    func paintContent(for handle: PaintContentHandle) -> PaintContentStore.Content? {
        paints[handle]
    }

    func runtimeEffect(for handle: UInt64) -> RuntimeEffectSource? { nil }
}

/// Draws a client's content for as long as a test wants.
final class HeldProducer {
    private let timeline: VkOwned<VK.Semaphore>
    private let gpu: VulkanDeviceLifetime
    var isDone: Composer.SemaphorePoint {
        .init(timeline.handle, value: 1, stages: .fragmentShaderBit, of: self)
    }

    init(_ gpu: VulkanDeviceLifetime) throws {
        self.gpu = gpu
        timeline = try gpu.createTimeline()
    }

    func finish() {
        var info = unsafe VkSemaphoreSignalInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_SEMAPHORE_SIGNAL_INFO
        unsafe info.semaphore = timeline.handle.raw
        unsafe info.value = 1
        #expect(unsafe vkSignalSemaphore(gpu.handle, &info) == VK_SUCCESS)
    }
}

/// Run `body` with a device whose validation finds nothing wrong, down to the
/// end of the Graphite context.
@MainActor func withNativeFrames(
    _ scene: Transaction, side: UInt32, scale: Double = 1,
    limits: ImageStorage.Limits = .init(deviceBytes: 0, stackSaving: 1),
    _ body: @MainActor (NativeFrames) throws -> Void
) throws {
    let report = try unsafe withRequiredVulkanGraphite(
        presentation: .headless, applicationName: "Native frames", labelPasses: true
    ) { gpu, context, recorder in
        let report = try requireValue(gpu.instance.validation, "no Vulkan validation")
        let frames = try unsafe NativeFrames(
            gpu, context, recorder, showing: scene, side: side, scale: scale, limits: limits)
        defer { for driver in frames.drivers { driver.shutdown() } }
        try body(frames)
        return report
    }
    #expect(report.errorCount == 0)
}

/// Draws one output of a scene with the native renderer, and the same scene
/// again with nothing decided about it.
@MainActor @safe final class NativeFrames {
    nonisolated static let client = FrameComposition.Content.texture(
        .init(role: .content, handle: .init(raw: UInt64(RepairPixelTests.client))))
    /// The pointer, where it is drawn as one more operation of a scene.
    private nonisolated static let pointer = PlanTextureHandle(raw: 999)

    let renderer: FrameRenderer
    /// Draws the paintings of frames.
    let painter: GraphitePainter
    /// Draws those of redraws, each whole and into an image of its own.
    let redrawer: GraphitePainter
    let gpu: VulkanDeviceLifetime
    let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
    let inputs = NativeInputs()
    var target: RenderTarget
    private(set) var output: RegionRect
    /// What the display's images take their colors through.
    var pipeline: OutputColorPipeline?
    /// The colors frames hold, and the display's images with them unless these
    /// are converted.
    var range = ContentRange.standard
    /// Whether the display's images can take the scene themselves.
    var isDirect = false
    var composer: Composer { renderer.composer }

    private let scene = CompiledScene()
    private(set) var snapshot: RenderSnapshot
    private var clientRevision: UInt64 = 0
    /// The pointer the display shows, and the one it was given last.
    private var shownCursor: OutputCursor?
    private var offeredCursor: OutputCursor?
    private(set) var serial: UInt64 = 0
    /// The work of the last frame, by name.
    private(set) var counted: [String: Int] = [:]
    /// What was drawn for redraws. Neither changes once it has a key.
    private var paintings: [PaintKey: CompositionImage] = [:]
    let context: nucleus.skia.GraphiteContext
    let recorder: nucleus.skia.Recorder
    /// What each painter records with. The first one's bound is the renderer's.
    let drivers: [FrameDriver]

    init(
        _ gpu: VulkanDeviceLifetime, _ context: nucleus.skia.GraphiteContext,
        _ recorder: nucleus.skia.Recorder, showing scene: Transaction, side: UInt32,
        scale: Double = 1, limits: ImageStorage.Limits = .init(deviceBytes: 0, stackSaving: 1)
    ) throws {
        self.gpu = gpu
        unsafe self.context = context
        unsafe self.recorder = recorder
        func makeDriver() throws -> FrameDriver {
            try requireValue(
                unsafe FrameDriver(
                    context: context, resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink(), limits: limits), "no frame driver")
        }
        drivers = [try makeDriver(), try makeDriver()]
        painter = GraphitePainter(drivers[0], on: gpu)
        redrawer = GraphitePainter(drivers[1], on: gpu)
        renderer = try FrameRenderer(gpu, painter: painter, storage: drivers[0].storage)
        try requireTrue(renderer.composer.labelPasses(), "no Vulkan capture labels")
        (target, output) = Self.output(side, scale)
        try store.ingest(scene).get()
        snapshot = try requireValue(store.publish(), "no scene")
        store.markPresented()
    }

    private static func output(_ side: UInt32, _ scale: Double) -> (RenderTarget, RegionRect) {
        let target = RenderTargetAssembly.make(
            .init(
                outputId: 1,
                logicalRect: .init(width: Double(side) / scale, height: Double(side) / scale),
                pixelSize: .init(width: side, height: side), fractionalScale: scale))
        return (target, RegionRect(x: 0, y: 0, width: Int32(side), height: Int32(side)))
    }

    /// Have the display be `side` pixels wide and high from now on, at `scale`
    /// pixels to a point if that changes too.
    func resize(to side: UInt32, scale: Double? = nil) {
        (target, output) = Self.output(side, scale ?? target.fractionalScale)
    }

    // MARK: - The scene

    func edit(_ change: Transaction) throws {
        try store.ingest(change).get()
        snapshot = try requireValue(store.publish(), "no room for the scene")
        store.markPresented()
    }

    /// Have the client show `rgba`, 16 pixels to a row.
    func commit(_ rgba: [UInt8]) throws {
        commit(
            try composer.makeImage(
                width: 16, height: Int32(rgba.count / 64), format: VK_FORMAT_R8G8B8A8_UNORM,
                pixels: rgba))
    }

    /// Have the client show `image`, once `acquire` signals.
    func commit(_ image: CompositionImage, acquire: Composer.SemaphorePoint? = nil) {
        clientRevision += 1
        inputs.images[Self.client] = image
        inputs.acquires[UInt64(RepairPixelTests.client)] = acquire
    }

    /// Have paintings draw `rgba`, `width` pixels to a row, as `picture`,
    /// wherever they are drawn.
    func show(_ picture: UInt64, width: Int32, _ rgba: [UInt8]) throws {
        let height = Int32(rgba.count / 4) / width
        let texture = unsafe recorder.makeTextureImage(
            nucleus.skia.makeRasterImageRGBA(width, height, rgba.span))
        try requireTrue(
            unsafe submitGraphiteAndWait(
                context: context, recording: recorder.snapRecording(), serial: nextSerial()),
            "no picture")
        for painter in [painter, redrawer] {
            painter.sources.show(unsafe SampledImage(texture), for: picture)
        }
        inputs.images[.image(picture)] = try composer.makeImage(
            width: width, height: height, format: VK_FORMAT_R8G8B8A8_UNORM, pixels: rgba)
    }

    // MARK: - Frames

    func makeImage(width: Int32? = nil, height: Int32? = nil) throws -> CompositionImage {
        try composer.makeImage(
            width: width ?? output.width, height: height ?? output.height,
            format: range == .extended && pipeline == nil
                ? VK_FORMAT_R16G16B16A16_SFLOAT : VK_FORMAT_B8G8R8A8_UNORM)
    }

    func nextSerial() -> UInt64 {
        serial += 1
        return serial
    }

    private func request(cursor: CursorComposition, isWhole: Bool) -> FramePlanRequest {
        scene.update(snapshot, paints: store.resourceHost.paintContents)
        return FramePlanRequest(
            snapshot: snapshot, damage: snapshot.damage, target: target,
            frame: FrameInfo(outputId: 1, frameSerial: serial + 1, fullDamage: isWhole),
            history: renderer.stores.compositions.history(of: 1), cursor: cursor,
            drawnApart: DrawnApart(text: true))
    }

    func draft(isWhole: Bool = false, cursor: OutputCursor? = nil) -> FrameDraft {
        FrameDraft(
            request(
                cursor: CursorComposition(previous: shownCursor, image: cursor), isWhole: isWhole),
            scene: scene.view, content: inputs)
    }

    func prepare(
        cursor: OutputCursor? = nil, isCopied: Bool = false, isWhole: Bool = false
    ) -> PreparedFrame {
        offeredCursor = cursor
        return draft(isWhole: isWhole, cursor: cursor).prepared(
            with: FrameDraft.Facts(
                generations: FrameGenerations(
                    clients: [UInt64(RepairPixelTests.client): clientRevision]),
                contentRange: range, colorPipeline: pipeline, copies: isCopied ? [1] : [],
                targetHoldsComposition: isDirect))
    }

    /// Draw `frame`, whose passes must keep every rule of their graph and
    /// scene, in one submission. Where captures are taken, one named `name`
    /// comes with the pixels it shows and copies, and the work it counts.
    /// `reading` gives the image that an image drawn into is read through.
    func render(
        _ frame: PreparedFrame, into image: CompositionImage, history: FinalPassHistory? = nil,
        copies: [FrameRenderer.CopyTarget] = [], waits: [Composer.SemaphorePoint] = [],
        signals: [Composer.SemaphorePoint] = [], isTimed: Bool = false, named name: String? = nil,
        reading: (CompositionImage) -> CompositionImage = { $0 }
    ) throws -> FrameRenderer.Rendered {
        if let name, VulkanFrameCapture.enabled {
            return try VulkanFrameCapture.record(name, device: gpu) {
                let rendered = try render(
                    frame, into: image, history: history, copies: copies, waits: waits,
                    signals: signals, isTimed: isTimed)
                let work = counted
                try composer.wait(for: serial)
                try VulkanFrameCapture.save(
                    name, shown: pixels(of: reading(image)),
                    copied: copies.first?.image.map { try pixels(of: reading($0)) } ?? [],
                    repair: frame.damage.repair, written: rendered.written, work: work)
                return rendered
            }
        }
        let before = composer.work
        let rendered = try renderer.render(
            frame, as: nextSerial(), into: .init(image, waits: waits, signals: signals),
            history: history?.target(for: image), copies: copies, isTimed: isTimed, inputs: inputs)
        counted = composer.work.since(before)
        #expect(counted["submissions"] == 1)
        #expect(rendered.graph.violation == nil)
        #expect(
            rendered.scene.composition.violation(in: frame.plan, paints: frame.content.paints)
                == nil)
        #expect(
            rendered.scene.group?.materialize.violation(
                in: frame.plan, paints: frame.content.paints) == nil)
        return rendered
    }

    /// The pixels that a frame shows of the scene as it is now, drawn whole.
    func show(cursor: OutputCursor? = nil) throws -> [UInt8] {
        let image = try makeImage()
        _ = try render(prepare(cursor: cursor, isWhole: true), into: image)
        answer()
        return try pixels(of: image)
    }

    /// The display's answer to the frame drawn last.
    func answer(isAccepted: Bool = true) {
        if isAccepted {
            renderer.stores.accept(1)
            shownCursor = offeredCursor
        } else {
            renderer.stores.refuse(1)
        }
    }

    /// Have every submission finish.
    func finish() throws {
        try composer.wait(for: composer.submitted)
        try requireTrue(
            unsafe waitForGraphiteSerial(context: context, serial: painter.submitted),
            "the paintings of \(painter.submitted) never completed")
        try renderer.retire()
    }

    // MARK: - With nothing decided

    /// The painting that each operation of `plan` samples, whole and in one
    /// image, however large it is and whatever it follows. Commands and an image
    /// of them cover an edge's pixels differently, so one that a frame draws in
    /// place has none.
    private func content(of plan: FramePlan) throws -> [Int: CompositionImage] {
        redrawer.retire()
        var images: [Int: CompositionImage] = [:]
        func image(_ width: Int32, _ height: Int32, _ range: ContentRange) throws
            -> CompositionImage
        {
            try composer.makePaintedImage(
                width: width, height: height,
                format: range == .standard
                    ? VK_FORMAT_B8G8R8A8_UNORM : VK_FORMAT_R16G16B16A16_SFLOAT)
        }
        for (index, op) in plan.ops.enumerated() {
            guard case .textureQuad(let quad) = op, quad.role == .paint,
                let handle = quad.texture,
                let content = inputs.paints[PaintContentHandle(raw: handle.raw)],
                content.keepingTexture(for: DrawnApart(text: true)).direct.map(quad.draws) != true
            else { continue }
            let production = FramePaintRequest(
                layerID: quad.layerId, reference: .init(role: .paint, handle: handle),
                extent: quad.paintExtent
            ).production(content: content, scale: target.fractionalScale)
            let key = PaintKey(
                layerID: production.layerID, revision: production.revision,
                width: production.width, height: production.height, scale: production.scale,
                range: redrawer.range(of: content))
            if paintings[key] == nil {
                let made = try image(key.width, key.height, key.range)
                try redrawer.draw(production, as: .init(key: key, previous: nil), into: made)
                paintings[key] = made
            }
            images[index] = paintings[key]
        }
        if redrawer.hasRecorded {
            try redrawer.submit(as: nextSerial())
            try composer.submit(
                FrameDraws(), as: nextSerial(), painted: redrawer.filled()
            ) { _ in nil }
            redrawer.wereTakenOver()
        }
        return images
    }

    /// What the scene looks like when every operation its layers lower to is
    /// drawn whole and alone, in order, over `ground`. No culling, damage,
    /// pieces, tiles, retained stack, batch or image kept from an earlier frame
    /// takes part. It shares with a frame how each operation lies on the output
    /// and how it is drawn, which other tests check.
    func redraw(
        with cursor: OutputCursor? = nil, over ground: Float4 = (0, 0, 0, 1)
    ) throws -> CompositionImage {
        var plan = PresentationWalk.lower(
            tree: snapshot.tree, target: target, frame: FrameInfo(outputId: 1))
        let content = try content(of: plan)
        if let cursor {
            plan.appendTextureQuad(
                TextureQuad(
                    role: .content, texture: Self.pointer,
                    dst: PlanRect(
                        x: Float(cursor.x), y: Float(cursor.y), w: Float(cursor.width),
                        h: Float(cursor.height)), src: nil, alpha: 1))
            inputs.images[.texture(.init(role: .content, handle: Self.pointer))] =
                try composer.makeImage(
                    width: cursor.width, height: cursor.height, format: VK_FORMAT_B8G8R8A8_UNORM,
                    pixels: cursor.pixels)
        }
        let composed = try composer.makeImage(
            width: output.width, height: output.height,
            format: pipeline == nil ? VK_FORMAT_B8G8R8A8_UNORM : VK_FORMAT_R16G16B16A16_SFLOAT)
        let whole = Region(output)
        try submit(
            .init(
                .scene(.clear(whole)), reads: [], write: .init(.init(.composition, 1), whole)),
            of: plan, over: ground, into: composed)
        /// What each material shows, filtered once all that it samples is drawn.
        var filtered: [Int: CompositionImage] = [:]
        for index in plan.ops.indices {
            for material in plan.resourceSummary.backdrops
            where material.source == index && material.blur != nil {
                filtered[material.operation] = try filter(composed, for: material)
            }
            if case .backdrop = plan.ops[index] {
                let clear = plan.resourceSummary.backdrops.first { $0.operation == index }?.clear
                if let clear {
                    try spread(composed, by: clear, at: index, of: plan, over: ground)
                } else if let material = filtered[index] {
                    try show(material, at: index, of: plan, over: ground, in: composed)
                }
                continue
            }
            guard let area = plan.ops[index].footprint?.intersection(output) else { continue }
            let region = Region(area)
            var isPainting = false
            if case .textureQuad(let quad) = plan.ops[index] { isPainting = quad.role == .paint }
            let inPlace = isPainting && content[index] == nil
            try submit(
                .init(
                    .scene(.draw([.init(operation: index, area: area, inPlace: inPlace)])),
                    reads: [.init(.init(.composition, 0), region, .blend)],
                    write: .init(.init(.composition, 1), region)),
                of: plan, over: ground, showing: content[index], into: composed)
        }
        return composed
    }

    /// The half size of `image` that `material` shows. All of the image goes
    /// through every step, each into images of its own, however little of it
    /// the material shows.
    private func filter(
        _ image: CompositionImage, for material: BackdropDependency
    ) throws -> CompositionImage {
        let blur = try requireValue(material.blur, "a redraw has no clear blur")
        let half = DualKawase.halfSize(of: output)
        let pyramid = blur.pyramid(filtering: half, width: output.width, height: output.height)
        var storage: [FrameGraph.Resource: FrameGraph.Storage] = [
            .composition: .init(bounds: output, held: Region(output))
        ]
        var images: [FrameGraph.Resource: CompositionImage] = [.composition: image]
        /// The image that has `level`. The last step ends in the output's own.
        func resource(_ level: Int, isLast: Bool = false) -> FrameGraph.Resource {
            if isLast { return .filtered }
            return level == 0 ? .composition : .level(level, beneath: material.operation)
        }
        // Whether colors can go past the display's decides what a material
        // clamps, and follows from the image it is drawn into.
        let range: ContentRange = pipeline == nil ? .standard : .extended
        for (level, grid) in pyramid.grids.enumerated().dropFirst() {
            storage[resource(level)] = .init(bounds: grid, range: range, isTransient: true)
            images[resource(level)] = try composer.makeImage(
                width: grid.width, height: grid.height, format: image.format, isScratch: true)
        }
        storage[.filtered] = .init(bounds: half, range: range)
        let filtered = try composer.makeImage(
            width: half.width, height: half.height, format: image.format)
        images[.filtered] = filtered
        var passes: [FrameGraph.Pass] = []
        for (step, pass) in pyramid.steps.enumerated() {
            let isLast = step == pyramid.steps.count - 1
            passes.append(
                .init(
                    .blur(step: step, of: pyramid),
                    reads: [.init(.init(resource(pass.from), step), Region(pass.reads), .sample)],
                    write: .init(
                        .init(resource(pass.to, isLast: isLast), step + 1), Region(pass.writes))))
        }
        var draws = FrameDraws()
        try draws.draw(
            FrameGraph(storage: storage, passes: passes), of: FramePlan(), paints: [:],
            scale: target.fractionalScale, over: (0, 0, 0, 1)
        ) { _ in nil }
        try composer.submit(draws, as: nextSerial()) {
            guard case .image(let resource) = $0 else { return nil }
            return images[resource]
        }
        return filtered
    }

    /// Draw all of the material at `index` over `image`, from the `filtered`
    /// half size.
    private func show(
        _ filtered: CompositionImage, at index: Int, of plan: FramePlan, over ground: Float4,
        in image: CompositionImage
    ) throws {
        guard case .backdrop(let spec) = plan.ops[index] else { return }
        // A material that does not fade shows nothing of what lies beneath it.
        let backdrop = FrameComposition.Backdrop(
            .init(
                operation: index, reads: output, writes: output, blur: spec.blur,
                replaces: spec.replacedArea?.intersection(output)),
            draws: Region(output), on: output)
        let range: ContentRange = pipeline == nil ? .standard : .extended
        let half = DualKawase.halfSize(of: output)
        let storage: [FrameGraph.Resource: FrameGraph.Storage] = [
            .composition: .init(bounds: output, range: range, held: Region(output)),
            .filtered: .init(bounds: half, range: range, held: Region(half)),
        ]
        let pass = FrameGraph.Pass(
            .scene(.backdrop(backdrop)),
            reads: [
                .init(.init(.filtered, 0), backdrop.shows, .sample),
                .init(.init(.composition, 0), backdrop.draws, .blend),
            ], write: .init(.init(.composition, 1), backdrop.draws))
        var draws = FrameDraws()
        try draws.draw(
            FrameGraph(storage: storage, passes: [pass]), of: plan, paints: [:],
            scale: target.fractionalScale, over: ground
        ) { _ in nil }
        try composer.submit(draws, as: nextSerial()) {
            guard case .image(let resource) = $0 else { return nil }
            return resource == .filtered ? filtered : image
        }
    }

    /// Draw all of the clear blur at `index` over `image`, all of which goes
    /// through every step, however little of it the blur shows.
    private func spread(
        _ image: CompositionImage, by blur: GaussianBlur, at index: Int, of plan: FramePlan,
        over ground: Float4
    ) throws {
        let range: ContentRange = pipeline == nil ? .standard : .extended
        let whole = Region(output)
        var storage: [FrameGraph.Resource: FrameGraph.Storage] = [
            .composition: .init(bounds: output, range: range, held: whole)
        ]
        var images: [FrameGraph.Resource: CompositionImage] = [.composition: image]
        var passes: [FrameGraph.Pass] = []
        var last = FrameGraph.Version(.composition, 0)
        var held = whole
        for (number, step) in blur.steps(drawing: output, of: output).enumerated() {
            let level = FrameGraph.Resource.level(number + 1, beneath: index)
            storage[level] = .init(bounds: step.writes, range: range, isTransient: true)
            images[level] = try composer.makeImage(
                width: step.writes.width, height: step.writes.height, format: image.format,
                isScratch: true)
            passes.append(
                .init(
                    .spread(step, of: blur),
                    reads: [.init(last, Region(step.reads), .sample)],
                    write: .init(.init(level, 1), Region(step.writes))))
            (last, held) = (.init(level, 1), Region(step.writes))
        }
        let backdrop = FrameComposition.Backdrop(
            whole: .init(operation: index, reads: output, writes: output, clear: blur),
            on: output)
        passes.append(
            .init(
                .scene(.backdrop(backdrop)),
                reads: [
                    .init(last, held, .sample), .init(.init(.composition, 0), whole, .blend),
                ], write: .init(.init(.composition, 1), whole)))
        var draws = FrameDraws()
        try draws.draw(
            FrameGraph(storage: storage, passes: passes), of: plan, paints: [:],
            scale: target.fractionalScale, over: ground
        ) { _ in nil }
        try composer.submit(draws, as: nextSerial()) {
            guard case .image(let resource) = $0 else { return nil }
            return images[resource]
        }
    }

    /// What the display is given of `composed`.
    func converted(_ composed: CompositionImage) throws -> CompositionImage {
        guard let pipeline else { return composed }
        let parameters = FinalPassParameters(pipeline)
        let shown = try makeImage()
        let conversion = try composer.makeConversion(parameters, parameters.makeTables())
        try submit(
            .init(
                .convert, reads: [.init(.init(.composition, 0), Region(output), .sample)],
                write: .init(.init(.target, 1), Region(output))),
            of: FramePlan(), from: composed, into: shown, conversion: conversion)
        return shown
    }

    /// Draw `copy` of all of `composed`, and `cursor` over that.
    func scale(
        _ composed: CompositionImage, _ copy: FrameGraph.Copy, into image: CompositionImage,
        _ cursor: OutputCursor?
    ) throws {
        let graph = FrameGraph([copy], of: .composition(output, .standard))
        var draws = FrameDraws()
        try draws.draw(
            graph, of: FramePlan(), paints: [:], scale: 1, over: (0, 0, 0, 1), copies: [copy]
        ) { _ in nil }
        let picture = try cursor.map {
            try composer.makeImage(
                width: $0.width, height: $0.height, format: VK_FORMAT_B8G8R8A8_UNORM,
                pixels: $0.pixels)
        }
        try composer.submit(draws, as: nextSerial()) {
            switch $0 {
            case .image(.composition): composed
            case .image(.copyPointer): picture
            default: image
            }
        }
    }

    /// Draw all of `image` into `other`, which has its size.
    func draw(
        _ image: CompositionImage, into other: CompositionImage,
        signals: [Composer.SemaphorePoint] = []
    ) throws {
        let bounds = Region(RegionRect(x: 0, y: 0, width: image.width, height: image.height))
        try submit(
            .init(
                .copy, reads: [.init(.init(.composition, 0), bounds, .sample)],
                write: .init(.init(.target, 1), bounds)),
            of: FramePlan(), from: image, into: other, signals: signals)
    }

    /// Submit one pass, whose operation samples `content`, or what a client
    /// lends.
    private func submit(
        _ pass: FrameGraph.Pass, of plan: FramePlan, over ground: Float4 = (0, 0, 0, 1),
        showing content: CompositionImage? = nil, from source: CompositionImage? = nil,
        into image: CompositionImage, conversion: OutputConversion? = nil,
        signals: [Composer.SemaphorePoint] = []
    ) throws {
        let bounds = RegionRect(x: 0, y: 0, width: image.width, height: image.height)
        let storage = FrameGraph.Storage(bounds: bounds, held: Region(bounds))
        var draws = FrameDraws()
        try draws.draw(
            FrameGraph(storage: [.composition: storage, .target: storage], passes: [pass]),
            of: plan, paints: inputs.paints, scale: target.fractionalScale, over: ground
        ) {
            (content ?? inputs.images[$0]).map { .init(width: $0.width, height: $0.height) }
        }
        try composer.submit(
            draws, as: nextSerial(), conversion: conversion, signals: signals
        ) { wanted in
            switch wanted {
            case .content(let sampled, tile: _): content ?? inputs.images[sampled]
            case .page: nil
            case .image(let resource):
                source != nil && resource == .composition ? source : image
            }
        }
    }

    // MARK: - Pixels

    /// A red, green, blue and alpha byte for each pixel of `image`. Graphite
    /// reads them from a copy, and never touches the image itself.
    func pixels(of image: CompositionImage) throws -> [UInt8] {
        let read = try ComparisonImage(
            gpu, extent: VkExtent2D(width: UInt32(image.width), height: UInt32(image.height)),
            format: VK_FORMAT_B8G8R8A8_UNORM)
        try draw(
            image,
            into: composer.adopt(
                read.image.borrowed, of: read, width: image.width, height: image.height,
                format: read.format, use: .untouched, home: EncoderComparison.shared,
                isSampled: false))
        let surface = unsafe ScanoutSurface.wrap(
            recorder: recorder,
            params: read.params(layout: VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL))
        return try requireValue(
            unsafe readGraphiteSurfaceRGBA(context: context, surface: surface), "no readback")
    }

    /// The same for `rows`, which hold blue first and which the last submission
    /// or one before it writes.
    func pixels(of rows: any CopiedRows) throws -> [UInt8] {
        try composer.wait(for: composer.submitted)
        var pixels: [UInt8] = []
        let isRead = rows.withRows { rows in
            for start in stride(from: 0, to: rows.count, by: 4) {
                pixels += [rows[start + 2], rows[start + 1], rows[start], rows[start + 3]]
            }
            return true
        }
        try requireTrue(isRead, "no rows")
        return pixels
    }

    /// Record an issue where `image` shows other than `wanted`, and say where.
    /// Returns whether they are the same to the byte, or no byte is more than
    /// `tolerance` off.
    func compare(
        _ image: CompositionImage, _ wanted: CompositionImage, within tolerance: Int = 0,
        _ name: String, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> Bool {
        let shown = try pixels(of: image)
        let expected = try pixels(of: wanted)
        guard shown != expected else { return true }
        let wrong = shown.indices.filter {
            abs(Int(shown[$0]) - Int(expected[$0])) > tolerance
        }
        guard let first = wrong.first else { return true }
        let (x, y) = (Int32(first / 4) % image.width, Int32(first / 4) / image.width)
        let largest = wrong.map { abs(Int(shown[$0]) - Int(expected[$0])) }.max() ?? 0
        let pixels = Set(wrong.map { $0 / 4 }).sorted().prefix(8).map { at in
            let place = "(\(at % Int(image.width)), \(at / Int(image.width)))"
            return "\(place) \(shown[(at * 4)..<(at * 4 + 4)]) for "
                + "\(expected[(at * 4)..<(at * 4 + 4)])"
        }
        let drawn = PresentationWalk.lower(
            tree: snapshot.tree, target: target, frame: FrameInfo(outputId: 1)
        ).ops.filter {
            $0.footprint?.intersection(RegionRect(x: x, y: y, width: 1, height: 1)) != nil
        }
        Issue.record(
            """
            \(name): \(wrong.count) channels differ, by \(largest) at most: \
            \(pixels.joined(separator: ", ")). The first is drawn by \(drawn)
            """, sourceLocation: sourceLocation)
        return false
    }
}
