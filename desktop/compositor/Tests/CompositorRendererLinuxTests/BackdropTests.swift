@testable import FramePlanning
import RenderModel
import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import Renderer

// Converted from BackdropFixture: vibrancy-strength
// derivation and the chroma-preserving vibrancy runtime shader (hardware-
// independent via a raster content image) assert directly; backdrop-band
// execution (capture → blur+saturate → tint, .behindWindow vs .withinWindow
// source) runs in the mandatory headless Graphite lane.
@Suite struct BackdropTests {
    static func spec(blending: BackdropBlendingMode, shape: EffectShape) -> ExecSpec {
        ExecSpec(
            layerId: 1, groupId: 7,
            blendingMode: blending,
            region: PlanRect(x: 10, y: 10, w: 80, h: 60),
            shape: shape, mask: .none,
            tintRgba: (0.2, 0.2, 0.3, 1), tintBlend: 0.25,
            alpha: 1, enabled: true, materialSigma: 12, saturation: 1.5, noise: 0.02)
    }

    @Test func pureDerivationsAndVibrancyShader() {
        // --- Pure derivations ---
        #expect(
            Backdrop.vibrancyStrength(.light) < Backdrop.vibrancyStrength(.dark),
            "vibrancy-light-lt-dark")

        // --- Vibrancy shader compiles over a raster content image ---
        let contentSurface = unsafe nucleus.skia.makeRasterSurface(2, 2)
        var contentColor = nucleus.skia.Color()
        contentColor.r = 0.2
        contentColor.g = 0.4
        contentColor.b = 0.6
        contentColor.a = 1
        unsafe contentSurface.getCanvas().clear(contentColor)
        let content = unsafe contentSurface.snapshotImage()
        let contentIsValid = unsafe content.isValid()
        #expect(contentIsValid, "vibrancy-content-image")
        let lightShaderExists =
            unsafe Backdrop.makeVibrancyShader(
                variant: .light, content: content) != nil
        let darkShaderExists =
            unsafe Backdrop.makeVibrancyShader(
                variant: .dark, content: content) != nil
        #expect(lightShaderExists, "vibrancy-shader-light")
        #expect(darkShaderExists, "vibrancy-shader-dark")
        // A child-less SkSL fails the with-image binding (needs exactly one child).
        let emptyUniforms: [Float] = []
        let source = Array("half4 main(float2 c) { return half4(1,0,0,1); }".utf8)
        let bad = unsafe nucleus.skia.makeRuntimeShaderWithImage(
            source.span,
            emptyUniforms.span,
            content)
        let badIsValid = unsafe bad.isValid()
        #expect(!badIsValid, "vibrancy-no-child-fails")
    }

    @Test func gpuHeadless_fractionalBackdropScratchPreservesPixels() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "BackdropScratch"
        ) { device, context, cold in
            try unsafe Self.checkCopies(device, context, cold)
        }
    }

    @Test func gpuDRM_backdropMatchesFullCopy() throws {
        try unsafe ScanoutBufferTests.withScanoutDevice { _, device, context, recorder in
            try unsafe Self.checkCopies(device, context, recorder)
        }
    }

    private static func checkCopies(
        _ device: VulkanDeviceLifetime, _ context: nucleus.skia.GraphiteContext,
        _ cold: nucleus.skia.Recorder
    ) throws {
        enum Variant: String { case full, cold, primed }
        func render(
            _ recorder: nucleus.skia.Recorder, region: PlanRect, serial: UInt64, variant: Variant,
            minimumBlur: Bool = false
        ) throws -> [UInt8] {
            let surface = unsafe recorder.makeOffscreenSurface(1024, 160, .extended)
            try requireTrue(unsafe surface.isValid(), "backdrop target")
            let canvas = unsafe surface.getCanvas()
            unsafe canvas.clear(nucleus.skia.Color())
            var white = nucleus.skia.Paint()
            white.color = nucleus.skia.Color(r: 1, g: 1, b: 1, a: 1)
            unsafe canvas.drawRect(
                nucleus.skia.RectF(x: 512, y: 0, width: 512, height: 160), white)
            var spec = ExecSpec(
                layerId: 1, groupId: 1, region: region,
                shape: .rrect(
                    rect: (region.x, region.y, region.w, region.h), radii: (8, 8, 0, 0)),
                mask: .none)
            if minimumBlur {
                // No fractional edges or color filter to force a separate pass.
                spec.materialSigma = 1
                spec.saturation = 1
            }
            func draw(_ effect: ExecSpec) {
                let draws: Int
                if variant != .full {
                    draws = unsafe Backdrop.draw(effect, on: surface, onto: canvas)
                } else {
                    let prefix = unsafe surface.imageCopy()
                    draws = unsafe Backdrop.execute(
                        effect, liveSnapshot: prefix, prefix: prefix, onto: canvas)
                }
                #expect(draws == 1)
            }
            draw(spec)
            // The second effect reads the first across a damage clip.
            unsafe canvas.clipRect(nucleus.skia.RectF(x: 8, y: 96, width: 980, height: 64), false)
            var overlap = Self.spec(
                blending: .withinWindow, shape: .rect((-4.5, 107.25, 600, 64)))
            overlap.region = PlanRect(x: -4.5, y: 107.25, w: 600, h: 64)
            if minimumBlur { overlap.materialSigma = 0 }
            draw(overlap)
            try VulkanFrameCapture.record("backdrop-\(variant.rawValue)-\(serial)", device: device)
            {
                try requireTrue(
                    unsafe submitGraphiteAndWait(
                        context: context, recording: recorder.snapRecording(), serial: serial),
                    "backdrop submission")
            }
            return try requireValue(
                unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                "backdrop readback")
        }

        // Adjacent opening frames cover 28, 29 and 28 rows. The blur
        // crosses the black/white boundary in each one.
        let regions = [
            PlanRect(x: 121.660, y: 91.583, w: 780.680, h: 27.324),
            PlanRect(x: 119.256, y: 89.696, w: 785.488, h: 27.492),
            PlanRect(x: 115.885, y: 87.050, w: 792.230, h: 27.728),
        ]
        var reference: [[UInt8]] = []
        for (index, region) in regions.enumerated() {
            let pixels = try unsafe render(
                cold, region: region, serial: UInt64(index + 1), variant: .full)
            let edge = pixels[(100 * 1024 + 511) * 4]
            #expect(edge > 0 && edge < 255)
            reference.append(pixels)
        }
        for (index, region) in regions.enumerated() {
            let pixels = try unsafe render(
                cold, region: region, serial: UInt64(index + 4), variant: .cold)
            #expect(pixels.elementsEqual(reference[index]), "cold region \(index)")
        }
        let warm = unsafe context.makeRecorder()
        try requireTrue(unsafe warm.warmBackdropScratch(), "prime backdrop scratch")
        for (index, region) in regions.enumerated() {
            let pixels = try unsafe render(
                warm, region: region, serial: UInt64(index + 7), variant: .primed)
            #expect(pixels.elementsEqual(reference[index]), "warm region \(index)")
        }
        // The first blur needs scratch. The second can disappear entirely,
        // leaving the saturation draw to read an independent prefix.
        let integral = PlanRect(x: 480, y: 90, w: 64, h: 40)
        let full = try unsafe render(
            cold, region: integral, serial: 10, variant: .full, minimumBlur: true)
        let edge = full[(100 * 1024 + 511) * 4]
        #expect(edge > 0 && edge < 255)
        let actual = try unsafe render(
            cold, region: integral, serial: 11, variant: .cold, minimumBlur: true)
        #expect(actual.elementsEqual(full))
    }

    @Test func gpuHeadless_bandExecution() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "BackdropTests"
        ) { _, context, recorder in
            let surface = unsafe recorder.makeOffscreenSurface(200, 120, .standard)
            let surfaceIsValid = unsafe surface.isValid()
            try requireTrue(
                surfaceIsValid,
                "could not create the backdrop output surface")

            // Compose a background, snapshot the prefix (the .behindWindow source).
            let canvas = unsafe surface.getCanvas()
            var bg = nucleus.skia.Color()
            bg.r = 0.3
            bg.g = 0.5
            bg.b = 0.7
            bg.a = 1
            unsafe canvas.clear(bg)
            let prefix = unsafe surface.snapshotImage()
            let live = unsafe surface.snapshotImage()

            // A .behindWindow rrect command draws once.
            let command1 = Self.spec(
                blending: .behindWindow,
                shape: .rrect(rect: (10, 10, 80, 60), radii: (8, 8, 8, 8)))
            let behindDraws = unsafe Backdrop.execute(
                command1, liveSnapshot: live, prefix: prefix, onto: canvas)

            // A .withinWindow rect command samples the live accumulator.
            let command2 = Self.spec(
                blending: .withinWindow, shape: .rect((100, 40, 60, 60)))
            let withinDraws = unsafe Backdrop.execute(
                command2, liveSnapshot: live, prefix: nil, onto: canvas)

            // A disabled draw is skipped.
            var disabled = Self.spec(blending: .behindWindow, shape: .rect((0, 0, 10, 10)))
            disabled.enabled = false
            let disabledDraws = unsafe Backdrop.execute(
                disabled, liveSnapshot: live, prefix: prefix, onto: canvas)

            let recording = unsafe recorder.snapRecording()
            let submissionCompleted = unsafe submitGraphiteAndWait(
                context: context, recording: recording, serial: 1)
            try requireTrue(
                submissionCompleted,
                "backdrop Graphite submission did not complete")
            #expect(behindDraws == 1)
            #expect(withinDraws == 1)
            #expect(disabledDraws == 0)
        }
    }
}
