import CompositionVulkan
import FrameExecution
import NucleusGraphics
import RenderModel
import RendererVulkan
import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import FramePlanning
@testable import Renderer

/// Draws the same plans with Graphite and with the native composer, from the
/// same images, on one device and queue. Graphite reads every result back.
@safe final class EncoderComparison {
    static let output = RegionRect(x: 0, y: 0, width: 96, height: 64)
    /// What an image shows before a repair, and must still show around it.
    static let before: Float4 = (0.25, 0.125, 0.5, 1)
    static let background: Float4 = (0.0625, 0.125, 0.25, 1)

    static let client = PlanTextureReference(role: .content, handle: .init(raw: 7))
    static let other = PlanTextureReference(role: .content, handle: .init(raw: 8))
    /// The same number in another role is another image.
    static let shadow = PlanTextureReference(role: .shadow, handle: .init(raw: 7))
    /// What paintings draw: the client's picture, and one whose alpha varies.
    static let picture: UInt64 = 77
    static let shade: UInt64 = 78

    typealias Paints = [PaintContentHandle: PaintContentStore.Content]

    enum Encoder: String, CaseIterable { case graphite, vulkan }

    /// How composed colors reach the display.
    enum Route: Equatable {
        /// The display's own 8-bit image is drawn into.
        case direct
        /// They are composed with more range, and then converted.
        case converted(OutputColorPipeline)
    }

    let composer: Composer
    let gpu: VulkanDeviceLifetime
    private let context: nucleus.skia.GraphiteContext
    private let recorder: nucleus.skia.Recorder
    private var native: [FrameComposition.Content: CompositionImage] = [:]
    private var resources = FrameResources()
    /// What Graphite draws the images of paintings from.
    private var pictures: [UInt64: nucleus.skia.Image] = unsafe [:]
    private var serial: UInt64 = 0

    init(
        _ gpu: VulkanDeviceLifetime, _ context: nucleus.skia.GraphiteContext,
        _ recorder: nucleus.skia.Recorder
    ) throws {
        self.gpu = gpu
        unsafe self.context = context
        unsafe self.recorder = recorder
        composer = try Composer(gpu)
        try requireTrue(composer.labelPasses(), "no Vulkan capture labels")
        for (reference, plan) in [
            Self.client: Self.pattern(1, alpha: 0.75), Self.other: Self.pattern(2, alpha: 1),
            Self.shadow: Self.gradient(),
        ] {
            let image = try ComparisonImage(
                gpu, extent: Self.extent, format: VK_FORMAT_B8G8R8A8_UNORM)
            let adopted = try adopt(image, home: .sampled, isSampled: true)
            try submit(plan, into: adopted)
            native[.texture(reference)] = adopted
            let wrapped = unsafe recorder.wrapBackendImage(
                ScanoutSurface.descriptor(
                    image.params(layout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)))
            try requireTrue(unsafe wrapped.isValid(), "Graphite rejected \(reference)")
            unsafe resources.textures[reference] = wrapped
        }
        for (id, reference) in [Self.picture: Self.client, Self.shade: Self.shadow] {
            native[.image(id)] = native[.texture(reference)]
            unsafe pictures[id] = resources.textures[reference]
        }
    }

    /// What `plan` shows, a red, green, blue and alpha byte per pixel. A
    /// `repair` is drawn alone, into an image of `before`.
    func pixels(
        of plan: FramePlan, paints: Paints = [:], by encoder: Encoder, repair: Region? = nil,
        route: Route = .direct, named name: String? = nil
    ) throws -> [UInt8] {
        let display = try ComparisonImage(
            gpu, extent: Self.extent, format: VK_FORMAT_B8G8R8A8_UNORM)
        let composition =
            route == .direct
            ? display
            : try ComparisonImage(
                gpu, extent: Self.extent, format: VK_FORMAT_R16G16B16A16_SFLOAT)
        defer { withExtendedLifetime((display, composition)) {} }
        // Both encoders start from what the composer clears to.
        var ground = FramePlan()
        ground.appendFillQuad(.init(dst: PlanRect(Self.output), color: Self.before))
        let target = try adopt(display, home: Self.shared, isSampled: false)
        try submit(ground, into: target)
        let composed: CompositionImage
        if route == .direct {
            composed = target
        } else {
            composed = try adopt(composition, home: Self.shared, isSampled: true)
            try submit(ground, into: composed)
        }
        let title = name.map { "encoder-\($0)-\(encoder.rawValue)" }
        return try VulkanFrameCapture.record(
            title, device: gpu, target: ("display", display.image.borrowed)
        ) {
            let shown = unsafe wrap(display)
            let before = composer.work
            switch encoder {
            case .vulkan:
                try drawNative(plan, paints, repair, route, composed: composed, target: target)
            case .graphite:
                try unsafe drawGraphite(
                    plan, paints, repair, route, composition: composition, onto: shown)
            }
            let pixels = try requireValue(
                unsafe readGraphiteSurfaceRGBA(context: context, surface: shown),
                "readback failed")
            try requireTrue(
                pixels.count == Int(Self.output.width * Self.output.height) * 4,
                "unexpected readback size")
            if let title {
                try VulkanFrameCapture.save(
                    title, shown: pixels, repair: repair ?? Region(Self.output), written: repair,
                    work: encoder == .vulkan ? composer.work.since(before) : [:])
            }
            return pixels
        }
    }

    // MARK: - Native

    /// Leaves an image for Graphite, which does anything next.
    static let shared = ImageUse(
        layout: VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, stages: .allCommandsBit,
        access: [.memoryReadBit, .memoryWriteBit])

    private static let extent = VkExtent2D(
        width: UInt32(output.width), height: UInt32(output.height))

    private func adopt(
        _ image: ComparisonImage, home: ImageUse, isSampled: Bool
    ) throws -> CompositionImage {
        try composer.adopt(
            image.image.borrowed, of: image, width: Self.output.width,
            height: Self.output.height, format: image.format, use: .untouched, home: home,
            isSampled: isSampled)
    }

    static func graph(
        _ plan: FramePlan, paints: Paints = [:], repair: Region? = nil, converts: Bool = false
    ) -> FrameGraph {
        FrameGraph(
            .init(
                .replayed(FrameComposition(plan, output: output, repair: repair, paints: paints)),
                range: converts ? .extended : .standard,
                route: converts
                    ? .composed(repair: repair, converts: true, copies: []) : .direct,
                target: output),
            of: plan)
    }

    func draws(
        _ graph: FrameGraph, of plan: FramePlan, paints: Paints = [:]
    ) throws -> FrameDraws {
        try requireTrue(graph.violation == nil, "invalid graph")
        var draws = FrameDraws()
        try draws.draw(graph, of: plan, paints: paints, scale: 1, over: Self.background) {
            native[$0].map { .init(width: $0.width, height: $0.height) }
        }
        return draws
    }

    func image(_ source: FrameDraws.Source) -> CompositionImage? {
        guard case .content(let content, tile: _) = source else { return nil }
        return native[content]
    }

    /// Draw `plan` into `image`.
    func submit(_ plan: FramePlan, into image: CompositionImage) throws {
        let draws = try draws(Self.graph(plan), of: plan)
        try composer.submit(draws, as: nextSerial()) {
            $0 == .image(.target) ? image : self.image($0)
        }
    }

    /// For the next submission, of either encoder.
    func nextSerial() -> UInt64 {
        serial += 1
        return serial
    }

    private func drawNative(
        _ plan: FramePlan, _ paints: Paints, _ repair: Region?, _ route: Route,
        composed: CompositionImage, target: CompositionImage
    ) throws {
        var conversion: OutputConversion?
        if case .converted(let pipeline) = route {
            let parameters = FinalPassParameters(pipeline)
            conversion = try composer.makeConversion(parameters, parameters.makeTables())
        }
        let draws = try draws(
            Self.graph(plan, paints: paints, repair: repair, converts: conversion != nil),
            of: plan, paints: paints)
        try composer.submit(draws, as: nextSerial(), conversion: conversion) {
            switch $0 {
            case .image(.composition): composed
            case .image(.target): target
            default: image($0)
            }
        }
    }

    // MARK: - Graphite

    @unsafe private func wrap(_ image: ComparisonImage) -> nucleus.skia.Surface {
        unsafe ScanoutSurface.wrap(
            recorder: recorder,
            params: image.params(layout: VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL))
    }

    private func drawGraphite(
        _ plan: FramePlan, _ paints: Paints, _ repair: Region?, _ route: Route,
        composition: ComparisonImage, onto shown: nucleus.skia.Surface
    ) throws {
        for (handle, content) in paints {
            unsafe resources.paintings[handle] = .init(content: content, images: pictures)
        }
        let composed = unsafe route == .direct ? shown : wrap(composition)
        try requireTrue(unsafe shown.isValid() && composed.isValid(), "target wrap failed")
        let recorded = unsafe FramePlanRenderer.draw(
            FrameComposition(plan, output: Self.output, repair: repair, paints: paints), of: plan,
            onto: composed, background: FramePlanRenderer.color(Self.background),
            resources: resources)
        try requireTrue(recorded.drawn > 0, "empty reference")
        if case .converted(let pipeline) = route {
            let pass = unsafe FinalPass(
                recorder: recorder, storage: ImageStorage(limits: .init(deviceBytes: 0)))
            let converted = unsafe pass?.draw(
                composed.imageView(), onto: shown, outputID: 1, pipeline: pipeline, repair: repair)
            try requireTrue(converted == true, "color conversion failed")
        }
        let serial = nextSerial()
        let recording = unsafe recorder.snapRecording()
        // Captures name what each pass draws into.
        let isNamed =
            unsafe recording.bindAttachment(.target, shown) != 0
            && (route == .direct || recording.bindAttachment(.composition, composed) != 0)
        try requireTrue(isNamed, "no attachment identity")
        try requireTrue(
            unsafe submitGraphiteAndWait(context: context, recording: recording, serial: serial),
            "reference did not retire")
    }

    // MARK: - Images

    /// Squares of colors that differ from all beside them, so that a pixel read
    /// from the wrong place shows.
    private static func pattern(_ seed: UInt64, alpha: Float) -> FramePlan {
        var state = seed
        func channel() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(state >> 56) / 255
        }
        var plan = FramePlan()
        for y in stride(from: Int32(0), to: output.height, by: 4) {
            for x in stride(from: Int32(0), to: output.width, by: 4) {
                plan.appendFillQuad(
                    .init(
                        dst: PlanRect(RegionRect(x: x, y: y, width: 4, height: 4)),
                        color: (channel(), channel(), channel(), alpha), blendMode: .src))
            }
        }
        return plan
    }

    /// Black that grows denser toward the right.
    private static func gradient() -> FramePlan {
        var plan = FramePlan()
        for x in stride(from: Int32(0), to: output.width, by: 2) {
            plan.appendFillQuad(
                .init(
                    dst: PlanRect(RegionRect(x: x, y: 0, width: 2, height: output.height)),
                    color: (0, 0, 0, Float(x) / Float(output.width)), blendMode: .src))
        }
        return plan
    }
}
