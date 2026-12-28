import Foundation
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import FramePlanning
@testable import Renderer

/// Vibrancy, and the clear blurs that applications ask for by their sigma.
/// `MaterialPixelTests` has the materials.
@Suite struct BackdropTests {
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

    /// Beneath a clear blur lies the edge between black and white. It comes out
    /// as the Gaussian of that sigma, which reads past the blur's own edges.
    @Test func gpuHeadless_aClearBlurIsItsGaussian() throws {
        let (width, height, edge) = (96, 64, 50)
        let region = PlanRect(x: 24, y: 10, w: 40, h: 44)
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "BackdropTests"
        ) { _, context, recorder in
            var serial: UInt64 = 0
            for (sigma, alpha, enabled) in [
                (Float(2), Float(1), true), (5, 1, true), (5, 0.5, true), (5, 1, false),
            ] {
                let surface = unsafe recorder.makeOffscreenSurface(
                    Int32(width), Int32(height), .standard)
                try requireTrue(unsafe surface.isValid(), "backdrop target")
                let canvas = unsafe surface.getCanvas()
                unsafe canvas.clear(nucleus.skia.Color(r: 0, g: 0, b: 0, a: 1))
                var white = nucleus.skia.Paint()
                white.color = nucleus.skia.Color(r: 1, g: 1, b: 1, a: 1)
                unsafe canvas.drawRect(
                    nucleus.skia.RectF(
                        x: Float(edge), y: 0, width: Float(width - edge), height: Float(height)),
                    white)
                let spec = ExecSpec(
                    clearBlurSigma: sigma, layerId: 1, groupId: 1, region: region,
                    shape: .rect((region.x, region.y, region.w, region.h)), mask: .none,
                    alpha: alpha, enabled: enabled)
                let drawn = unsafe FramePlanRenderer.composite(
                    ops: [.backdrop(spec)], onto: surface, resolveTexture: { _ in nil })
                #expect(drawn.backdropDraws == (enabled ? 1 : 0))
                serial += 1
                try requireTrue(
                    unsafe submitGraphiteAndWait(
                        context: context, recording: recorder.snapRecording(), serial: serial),
                    "backdrop submission")
                let pixels = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                    "backdrop readback")
                for y in [2, 12, 30, 52, 60] {
                    for x in 0..<width {
                        let sharp = x < edge ? 0.0 : 255.0
                        var wanted = sharp
                        if enabled, (10..<54).contains(y), (24..<64).contains(x) {
                            let away = (Double(x) + 0.5 - Double(edge)) / Double(sigma)
                            let blurred = 127.5 * (1 + erf(away / 2.0.squareRoot()))
                            wanted += (blurred - sharp) * Double(alpha)
                        }
                        let shown = Double(pixels[(y * width + x) * 4])
                        #expect(
                            abs(shown - wanted) <= 3,
                            "\(shown) for \(wanted) at \(x), \(y) with a sigma of \(sigma)")
                    }
                }
            }
        }
    }
}
