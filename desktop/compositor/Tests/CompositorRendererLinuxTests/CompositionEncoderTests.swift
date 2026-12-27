import FrameExecution
import RenderModel
import RendererVulkan
import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import FramePlanning
@testable import Renderer

@Suite struct CompositionEncoderTests {
    static let output = RegionRect(x: 0, y: 0, width: 96, height: 64)
    static let client = PlanTextureReference(role: .content, handle: .init(raw: 7))
    static let other = PlanTextureReference(role: .content, handle: .init(raw: 8))
    static let shadow = PlanTextureReference(role: .shadow, handle: .init(raw: 7))
    static let background: Float4 = (0.0625, 0.125, 0.25, 1)

    static func window(_ x: Float, _ y: Float) -> TextureQuad {
        TextureQuad(
            role: client.role, texture: client.handle,
            dst: PlanRect(x: x, y: y, w: 60, h: 42),
            src: PlanRect(x: 2, y: 5, w: 60, h: 42), alpha: 0.75)
    }

    @Test func nativeCompositionRejectsUnsupportedWorkBeforeRecording() {
        let window = Self.window(4, 4)
        func accepts(_ quad: TextureQuad, over fill: PlanRect) -> Bool {
            var plan = FramePlan()
            plan.appendFillQuad(.init(dst: fill, color: Self.background))
            plan.appendTextureQuad(quad)
            let composition = FrameComposition(plan, output: Self.output, repair: nil)
            return VulkanComposition(
                composition, of: plan, background: Self.background,
                sources: [Self.client: Self.output]) != nil
        }
        #expect(accepts(window, over: window.dst))
        for index in 0..<6 {
            var quad = window
            switch index {
            case 0: quad.dst.x = 0.5
            case 1: quad.src?.w += 1
            case 2: quad.src?.x = 40
            case 3: quad.src = nil
            case 4: quad.maskRRect = .init(rect: quad.dst, radii: (2, 2, 2, 2))
            default: quad.texture = .init(raw: 8)
            }
            #expect(!accepts(quad, over: window.dst), "case \(index)")
        }
        // An edge just off a pixel's takes in a pixel the source has none for.
        for off: Float in [0.005, -0.005] {
            for index in 0..<4 {
                var quad = window
                switch index {
                case 0: quad.dst.x += off
                case 1: quad.dst.h += off
                case 2: quad.src?.y += off
                default: quad.src?.w += off
                }
                #expect(!accepts(quad, over: window.dst), "case \(index) off by \(off)")
            }
            var fill = window.dst
            fill.x += off
            #expect(!accepts(window, over: fill), "a fill off by \(off)")
        }
    }

    @Test func gpuHeadless_nativeCompositionMatchesGraphite() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "Composition encoders", labelPasses: true
        ) { gpu, context, recorder in
            let report = try requireValue(gpu.instance.validation, "no Vulkan validation")
            var serial: UInt64 = 0
            try unsafe Self.compare(gpu, context, recorder, serial: &serial, convert: false)
            try unsafe Self.compare(gpu, context, recorder, serial: &serial, convert: true)
            #expect(report.errorCount == 0)
        }
    }

    /// Keep all wrappers inside the allocation owners' scope. Neither encoder
    /// can mutate an input. Each target borrow starts after the previous
    /// readback completes and the fixture resets the image.
    private static func compare(
        _ gpu: VulkanDeviceLifetime, _ context: nucleus.skia.GraphiteContext,
        _ recorder: nucleus.skia.Recorder, serial: inout UInt64, convert: Bool
    ) throws {
        let fixture = try ComparisonCommands(
            gpu, extent: VkExtent2D(width: UInt32(output.width), height: UInt32(output.height)),
            textures: [client, other, shadow],
            format: convert ? VK_FORMAT_R16G16B16A16_SFLOAT : VK_FORMAT_B8G8R8A8_UNORM)
        let display =
            convert
            ? try ComparisonImage(
                gpu, extent: fixture.target.extent, format: VK_FORMAT_B8G8R8A8_UNORM)
            : fixture.target
        defer { withExtendedLifetime((fixture, display)) {} }
        var resources = FrameResources()
        for (reference, image) in fixture.sources {
            let descriptor = unsafe ScanoutSurface.descriptor(
                image.params(layout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL))
            let wrapped = unsafe recorder.wrapBackendImage(descriptor)
            try requireTrue(unsafe wrapped.isValid(), "Graphite rejected \(reference)")
            unsafe resources.textures[reference] = wrapped
        }
        func compare(_ name: String, _ plan: FramePlan, repair: Region? = nil, bar: Bool = false)
            throws
        {
            let composition = FrameComposition(plan, output: output, repair: repair)
            let commands = try requireValue(
                VulkanComposition(
                    composition, of: plan, background: background,
                    sources: fixture.sources.mapValues { _ in output }),
                "unsupported \(name)")
            func render(native: Bool) throws -> [UInt8] {
                try fixture.resetTarget()
                let variant = native ? "vulkan" : "graphite"
                let title = "encoder-\(name)-\(variant)"
                // Each encoder gets a cold final pass, including table uploads.
                let finalPass =
                    convert
                    ? unsafe FinalPass(
                        recorder: recorder, storage: ImageStorage(limits: .init(deviceBytes: 0)))
                    : nil
                return try VulkanFrameCapture.record(
                    title, device: gpu, target: ("display", display.image.borrowed)
                ) {
                    if native {
                        try fixture.render(commands, label: "Nucleus native \(title)")
                    }
                    let surface = unsafe ScanoutSurface.wrap(
                        recorder: recorder,
                        params: fixture.target.params(
                            layout: VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL))
                    try requireTrue(unsafe surface.isValid(), "target wrap failed")
                    if !native {
                        let recorded = unsafe FramePlanRenderer.draw(
                            composition, of: plan, onto: surface,
                            background: FramePlanRenderer.color(background), resources: resources)
                        try requireTrue(recorded.drawn > 0, "empty reference")
                    }
                    let shown: nucleus.skia.Surface
                    if convert {
                        if bar {
                            let effect = ExecSpec(
                                layerId: 1, groupId: 1, region: PlanRect(x: 0, y: 0, w: 96, h: 19),
                                shape: .rect((0, 0, 96, 19)), mask: .none,
                                tintRgba: (0.2, 0.2, 0.3, 1), tintBlend: 0.25,
                                materialSigma: 3, saturation: 1.25)
                            let drawn = unsafe Backdrop.draw(
                                effect, on: surface, onto: surface.getCanvas())
                            try requireTrue(drawn == 1, "bar did not draw")
                        }
                        unsafe shown = ScanoutSurface.wrap(
                            recorder: recorder,
                            params: display.params(layout: VK_IMAGE_LAYOUT_UNDEFINED))
                        let converted = unsafe finalPass?.draw(
                            surface.imageView(), onto: shown, outputID: 1,
                            pipeline: .init(
                                color: .sRGBDefault, nightLightKelvin: 3400, targetBits: 8))
                        try requireTrue(converted == true, "color conversion failed")
                    } else {
                        unsafe shown = surface
                    }
                    if !native || convert {
                        serial += 1
                        let recording = unsafe recorder.snapRecording()
                        if convert {
                            let scene = unsafe recording.bindAttachment(.composition, surface)
                            try requireTrue(scene != 0, "unbound composition")
                        }
                        let resource = unsafe recording.bindAttachment(.target, shown)
                        try requireTrue(resource != 0, "unbound reference target")
                        let complete = unsafe submitGraphiteAndWait(
                            context: context, recording: recording, serial: serial)
                        try requireTrue(complete, "reference did not retire")
                    }
                    let rgba = try requireValue(
                        unsafe readGraphiteSurfaceRGBA(context: context, surface: shown),
                        "readback failed")
                    try VulkanFrameCapture.save(
                        title, shown: rgba, repair: repair ?? Region(output), written: repair)
                    return rgba
                }
            }
            // The transfer clear and shader conversion can round a half
            // channel differently. Check untouched bytes against the
            // actual initialization on this device.
            var initial: [UInt8] = []
            if repair != nil {
                try fixture.resetTarget()
                let surface = unsafe ScanoutSurface.wrap(
                    recorder: recorder,
                    params: fixture.target.params(layout: VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL))
                initial = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "missing initial pixels")
            }
            // Alternate which encoder gets the first borrow.
            let first = serial.isMultiple(of: 2) != bar
            let a = try render(native: first)
            let b = try render(native: !first)
            try requireTrue(
                a.count == Int(output.width * output.height) * 4 && a.count == b.count,
                "unexpected readback size")
            for i in a.indices where abs(Int(a[i]) - Int(b[i])) > 1 {
                throw VulkanLaneTestFailure.requirement(
                    "\(name) pixel \(i / 4 % 96),\(i / 4 / 96) channel \(i % 4): \(a[i]) vs \(b[i])"
                )
            }
            if let repair {
                try requireTrue(initial.count == a.count, "initial readback size")
                let gaps = Region(output).subtracting(repair)
                for rect in gaps.rectangles {
                    for y in rect.y..<(rect.y + rect.height) {
                        let start = Int(y * output.width + rect.x) * 4
                        let row = start..<(start + Int(rect.width) * 4)
                        try requireTrue(
                            a[row] == initial[row] && b[row] == initial[row],
                            "overwrote a gap in the repair at row \(y)")
                    }
                }
            }
        }

        var blend = FramePlan()
        blend.appendTextureQuad(window(11, 8))
        if !convert { try compare("blend", blend) }
        var stack = FramePlan()
        stack.appendFillQuad(
            .init(
                dst: PlanRect(x: 0, y: 0, w: 96, h: 64), color: (0.25, 0.125, 0.375, 1),
                blendMode: .src))
        stack.appendTextureQuad(window(-12, 3))
        stack.appendFillQuad(
            .init(
                dst: PlanRect(x: 14, y: 12, w: 24, h: 21), color: (0.75, 0.25, 0.125, 1)))
        stack.appendTextureQuad(window(32, 24))
        if !convert {
            try compare("overlap", stack)
            var clients = stack
            var front = window(14, 18)
            front.texture = other.handle
            clients.appendTextureQuad(front)
            try compare("clients", clients)
            front.blendMode = .src
            clients.appendTextureQuad(front)
            try compare("replace", clients)
        }
        stack.appendShadowQuad(
            .init(
                texture: shadow.handle, dst: PlanRect(x: 19, y: 5, w: 72, h: 56),
                src: PlanRect(x: 0, y: 0, w: 72, h: 56), alpha: 0.625))
        stack.appendTextureQuad(window(24, 10))
        if convert {
            try compare("convert", stack)
            try compare("bar", stack, bar: true)
            return
        }
        try compare("shadow", stack)
        try compare(
            "repair", stack,
            repair: Region(rectangles: [
                RegionRect(x: 4, y: 6, width: 36, height: 34),
                RegionRect(x: 52, y: 16, width: 40, height: 43),
            ]))
    }
}
