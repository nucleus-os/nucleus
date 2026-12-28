// Draws one backdrop at its place in the operation stream, from exactly what
// was composited before it: a material through `MaterialPass`, and a clear blur
// through Skia's own Gaussian, whose sigma an application chose. The
// foreground-vibrancy material samples the backdrop content through a
// chroma-preserving runtime shader.

internal import FramePlanning
internal import RenderModel
import SkiaGraphiteBridge

enum Backdrop {
    /// The chroma-preserving foreground-vibrancy SkSL: blend the sampled backdrop
    /// toward its luminance by `strength`, preserving alpha.
    static let vibrancySksl = """
        uniform shader content;
        uniform half strength;
        half4 main(float2 coord) {
            half4 px = content.eval(coord);
            half l = dot(px.rgb, half3(0.2126, 0.7152, 0.0722));
            return half4(mix(px.rgb, half3(l), strength), px.a);
        }
        """

    /// The luminance-blend strength for a vibrancy variant (dark mutes chroma more).
    static func vibrancyStrength(_ variant: ForegroundVibrancyVariant) -> Float {
        switch variant {
        case .light: return 0.15
        case .dark: return 0.35
        }
    }

    /// Build the foreground-vibrancy shader sampling `content` (the resolved
    /// backdrop-group image). Returns nil if the runtime effect fails to bind.
    static func makeVibrancyShader(
        variant: ForegroundVibrancyVariant, content: nucleus.skia.Image
    ) -> nucleus.skia.Shader? {
        let uniforms: [Float] = [vibrancyStrength(variant)]
        let source = Array(vibrancySksl.utf8)
        let shader = unsafe nucleus.skia.makeRuntimeShaderWithImage(
            source.span, uniforms.span, content)
        return unsafe shader.isValid() ? shader : nil
    }

    /// Clip `canvas` to `shape` (caller has already `save`d).
    private static func clip(to shape: EffectShape, on canvas: nucleus.skia.Canvas) {
        func rectF(_ f: Float4) -> nucleus.skia.RectF {
            nucleus.skia.RectF(x: f.0, y: f.1, width: f.2, height: f.3)
        }
        switch shape {
        case .rect(let r):
            unsafe canvas.clipRect(rectF(r), true)
        case .rrect(let r, let radii):
            let rr = nucleus.skia.RRectRadii(
                topLeft: radii.0, topRight: radii.1, bottomRight: radii.2, bottomLeft: radii.3)
            unsafe canvas.clipRRect(rectF(r), rr, true)
        }
    }

    /// Draw `spec`, which takes `backdrop`, onto what `surface` holds. A
    /// material goes through `filtered`, the half size its output keeps.
    /// Returns the backdrops drawn.
    static func draw(
        _ spec: ExecSpec, as backdrop: FrameComposition.Backdrop,
        onto surface: nucleus.skia.Surface, with materials: MaterialPass?,
        through filtered: CompositionSurface? = nil
    ) -> Int {
        if backdrop.filter.blur != nil {
            guard let materials else { preconditionFailure("nothing to draw materials with") }
            return unsafe materials.draw(spec, as: backdrop, through: filtered, onto: surface)
                ? 1 : 0
        }
        guard let sigma = spec.clearBlurSigma else { return 0 }
        let canvas = unsafe surface.getCanvas()
        unsafe canvas.save()
        unsafe clip(to: spec.shape, on: canvas)
        unsafe canvas.blurBackdrop(sigma, spec.alpha)
        unsafe canvas.restore()
        return 1
    }
}
