import CompositionVulkan
import NucleusGraphics
internal import NucleusRendering
import RenderModel
import RendererVulkan
import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import FrameExecution
@testable import FramePlanning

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

/// The images a scene's content is shown by.
final class NativeInputs: FrameInputs, FrameContentSource {
    var images: [FrameComposition.Content: CompositionImage] = [:]
    var acquires: [UInt64: Composer.SemaphorePoint] = [:]
    /// What the paintings draw where they need no image.
    var paints = RepairPixelTests.paintings

    func image(of content: FrameComposition.Content) -> CompositionImage? { images[content] }

    func acquire(ofClientSurfaceID id: UInt64) -> Composer.SemaphorePoint? { acquires[id] }

    func paintContent(for handle: PaintContentHandle) -> PaintContentStore.Content? {
        paints[handle]
    }

    func runtimeEffect(for handle: UInt64) -> RuntimeEffectSource? { nil }
}

/// Draws one output of a scene with the native renderer, and the same scene
/// again with nothing decided about it.
@MainActor @safe final class NativeFrames {
    nonisolated static let client = FrameComposition.Content.texture(
        .init(role: .content, handle: .init(raw: UInt64(RepairPixelTests.client))))
    /// The pointer, where it is drawn as one more operation of a scene.
    private nonisolated static let pointer = PlanTextureHandle(raw: 999)

    let renderer: FrameRenderer
    let gpu: VulkanDeviceLifetime
    let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
    let inputs = NativeInputs()
    private(set) var target: RenderTarget
    private(set) var output: RegionRect
    private let scale: Double
    /// What the display's images take their colors through.
    var pipeline: OutputColorPipeline?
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
    private var shadows: [ShadowKey: CompositionImage] = [:]
    private let context: nucleus.skia.GraphiteContext
    private let recorder: nucleus.skia.Recorder

    init(
        _ gpu: VulkanDeviceLifetime, _ context: nucleus.skia.GraphiteContext,
        _ recorder: nucleus.skia.Recorder, showing scene: Transaction, side: UInt32,
        scale: Double = 1, limits: ImageStorage.Limits = .init(deviceBytes: 0, stackSaving: 1)
    ) throws {
        self.gpu = gpu
        unsafe self.context = context
        unsafe self.recorder = recorder
        self.scale = scale
        renderer = try FrameRenderer(gpu, limits: limits)
        try requireTrue(renderer.composer.labelPasses(), "no Vulkan capture labels")
        (target, output) = Self.output(side, scale)
        try store.ingest(scene).get()
        snapshot = try requireValue(store.publish(), "no scene")
        store.markPresented()
        for raw: UInt64 in [6, 10] {
            let shades = (0..<58 * 50).flatMap { index -> [UInt8] in
                let alpha = 128 + index % 58
                return [
                    UInt8(index / 58 * 2), UInt8(index % 7 * 16), UInt8(alpha / 2), UInt8(alpha),
                ]
            }
            inputs.images[.texture(.init(role: .paint, handle: .init(raw: raw)))] =
                try composer.makeImage(
                    width: 58, height: 50, format: VK_FORMAT_B8G8R8A8_UNORM, pixels: shades)
        }
    }

    private static func output(_ side: UInt32, _ scale: Double) -> (RenderTarget, RegionRect) {
        let target = RenderTargetAssembly.make(
            .init(
                outputId: 1,
                logicalRect: .init(width: Double(side) / scale, height: Double(side) / scale),
                pixelSize: .init(width: side, height: side), fractionalScale: scale))
        return (target, RegionRect(x: 0, y: 0, width: Int32(side), height: Int32(side)))
    }

    /// Have the display be `side` pixels wide and high from now on.
    func resize(to side: UInt32) { (target, output) = Self.output(side, scale) }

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

    // MARK: - Frames

    func makeImage(width: Int32? = nil, height: Int32? = nil) throws -> CompositionImage {
        try composer.makeImage(
            width: width ?? output.width, height: height ?? output.height,
            format: VK_FORMAT_B8G8R8A8_UNORM)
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
            drawsTextInPlace: false)
    }

    func draft(isWhole: Bool = false, cursor: OutputCursor? = nil) throws -> FrameDraft {
        let draft = FrameDraft(
            request(
                cursor: CursorComposition(previous: shownCursor, image: cursor), isWhole: isWhole),
            scene: scene.view, content: inputs)
        try makeShadows(of: draft.plan)
        return draft
    }

    func prepare(
        cursor: OutputCursor? = nil, isCopied: Bool = false, isWhole: Bool = false
    ) throws -> PreparedFrame {
        offeredCursor = cursor
        return try draft(isWhole: isWhole, cursor: cursor).prepared(
            with: FrameDraft.Facts(
                generations: FrameGenerations(
                    clients: [UInt64(RepairPixelTests.client): clientRevision]),
                contentRange: .standard, colorPipeline: pipeline, copies: isCopied ? [1] : [],
                targetHoldsComposition: isDirect))
    }

    /// Draw `frame`, whose passes must keep every rule of their graph and
    /// scene, in one submission. Where captures are taken, one named `name`
    /// comes with the pixels it shows and copies, and the work it counts.
    /// `reading` gives the image that an image drawn into is read through.
    func render(
        _ frame: PreparedFrame, into image: CompositionImage, history: FinalPassHistory? = nil,
        copies: [FrameRenderer.CopyTarget] = [], waits: [Composer.SemaphorePoint] = [],
        signals: [Composer.SemaphorePoint] = [], named name: String? = nil,
        reading: (CompositionImage) -> CompositionImage = { $0 }
    ) throws -> FrameRenderer.Rendered {
        if let name, VulkanFrameCapture.enabled {
            return try VulkanFrameCapture.record(name, device: gpu) {
                let rendered = try render(
                    frame, into: image, history: history, copies: copies, waits: waits,
                    signals: signals)
                let work = counted
                try composer.wait(for: serial)
                try VulkanFrameCapture.save(
                    name, shown: pixels(of: reading(image)),
                    copied: copies.first.map { try pixels(of: reading($0.image)) } ?? [],
                    repair: frame.damage.repair, written: rendered.written, work: work)
                return rendered
            }
        }
        let before = composer.work
        let rendered = try renderer.render(
            frame, as: nextSerial(), into: .init(image, waits: waits, signals: signals),
            history: history?.target(for: image), copies: copies, inputs: inputs)
        counted = composer.work.since(before)
        #expect(counted["submissions"] == 1)
        #expect(rendered.graph.violation == nil)
        #expect(rendered.scene.composition.violation(in: frame.plan) == nil)
        #expect(rendered.scene.group?.materialize.violation(in: frame.plan) == nil)
        return rendered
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
        try composer.wait(for: serial)
        renderer.stores.storage.finished(through: serial)
    }

    /// A shadow that grows denser from its raster's edge inward, and is one
    /// color where the planner takes it to be.
    private func makeShadows(of plan: FramePlan) throws {
        for case .shadowQuad(let quad) in plan.ops {
            guard let material = quad.material else { continue }
            let key = ShadowKey(material)
            if shadows[key] == nil {
                let reach = 2 * key.blurSigma
                func share(_ position: Int32, _ start: Float, _ length: Float) -> Float {
                    let at = Float(position) + 0.5 - start
                    return min(max((min(at, length - at) + reach) / (2 * reach), 0), 1)
                }
                var pixels: [UInt8] = []
                for y in 0..<key.height {
                    for x in 0..<key.width {
                        let alpha =
                            share(x, key.shape.x, key.shape.z) * share(y, key.shape.y, key.shape.w)
                            * key.color.w
                        pixels += [key.color.z, key.color.y, key.color.x, 1].map {
                            UInt8(($0 * alpha * 255).rounded())
                        }
                    }
                }
                shadows[key] = try composer.makeImage(
                    width: key.width, height: key.height, format: VK_FORMAT_B8G8R8A8_UNORM,
                    pixels: pixels)
            }
            inputs.images[.shadow(layer: material.layerId)] = shadows[key]
        }
    }

    // MARK: - With nothing decided

    /// What the scene looks like when every operation its layers lower to is
    /// drawn whole and alone, in order, over `ground`. No culling, damage,
    /// pieces, retained stack, batch or image kept from an earlier frame takes
    /// part. It shares with a frame how each operation lies on the output and
    /// how it is drawn, which other tests check.
    func redraw(
        with cursor: OutputCursor? = nil, over ground: Float4 = (0, 0, 0, 1)
    ) throws -> CompositionImage {
        var plan = PresentationWalk.lower(
            tree: snapshot.tree, target: target, frame: FrameInfo(outputId: 1))
        try makeShadows(of: plan)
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
        for index in plan.ops.indices {
            guard let area = plan.ops[index].footprint?.intersection(output) else { continue }
            let region = Region(area)
            // Commands and an image of them cover an edge's pixels differently,
            // so this takes the way a frame does.
            var inPlace = false
            if case .textureQuad(let quad) = plan.ops[index], quad.role == .paint,
                let handle = quad.texture,
                let painting = inputs.paints[PaintContentHandle(raw: handle.raw)]?.direct
            {
                inPlace = quad.draws(painting)
            }
            try submit(
                .init(
                    .scene(.draw([.init(operation: index, area: area, inPlace: inPlace)])),
                    reads: [.init(.init(.composition, 0), region, .blend)],
                    write: .init(.init(.composition, 1), region)),
                of: plan, over: ground, into: composed)
        }
        return composed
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

    private func submit(
        _ pass: FrameGraph.Pass, of plan: FramePlan, over ground: Float4 = (0, 0, 0, 1),
        from source: CompositionImage? = nil, into image: CompositionImage,
        conversion: OutputConversion? = nil, signals: [Composer.SemaphorePoint] = []
    ) throws {
        let bounds = RegionRect(x: 0, y: 0, width: image.width, height: image.height)
        let storage = FrameGraph.Storage(bounds: bounds, held: Region(bounds))
        var draws = FrameDraws()
        try draws.draw(
            FrameGraph(storage: [.composition: storage, .target: storage], passes: [pass]),
            of: plan, paints: inputs.paints, scale: target.fractionalScale, over: ground
        ) { content in
            inputs.image(of: content).map { .init(width: $0.width, height: $0.height) }
        }
        try composer.submit(
            draws, as: nextSerial(), conversion: conversion, signals: signals
        ) { wanted in
            switch wanted {
            case .content(let content, tile: _): inputs.image(of: content)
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

    /// Record an issue where `image` shows other than `wanted`, and say where.
    /// Returns whether they are the same to the byte.
    func compare(
        _ image: CompositionImage, _ wanted: CompositionImage, _ name: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> Bool {
        let shown = try pixels(of: image)
        let expected = try pixels(of: wanted)
        guard shown != expected else { return true }
        let wrong = shown.indices.filter { shown[$0] != expected[$0] }
        let first = wrong[0]
        let (x, y) = (Int32(first / 4) % image.width, Int32(first / 4) / image.width)
        let largest = wrong.map { abs(Int(shown[$0]) - Int(expected[$0])) }.max() ?? 0
        let drawn = PresentationWalk.lower(
            tree: snapshot.tree, target: target, frame: FrameInfo(outputId: 1)
        ).ops.filter {
            $0.footprint?.intersection(RegionRect(x: x, y: y, width: 1, height: 1)) != nil
        }
        Issue.record(
            """
            \(name): \(wrong.count) channels differ, by \(largest) at most, first at \
            (\(x), \(y)): \(shown[first]) for \(expected[first]), drawn by \(drawn)
            """, sourceLocation: sourceLocation)
        return false
    }
}
