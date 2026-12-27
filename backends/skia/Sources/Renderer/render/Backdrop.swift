// backdrop bands. For each backdrop draw, sample the accumulator source (the
// prefix snapshot for `.behindWindow`, the live accumulator for `.withinWindow`),
// blur + saturate it, composite it back into the draw's region clipped to its
// shape, then apply the tint. The foreground-vibrancy material samples the
// backdrop content through a chroma-preserving runtime shader.

internal import FramePlanning
internal import RenderModel
import SkiaGraphiteBridge
import Tracy

enum Backdrop {
    static func rectF(_ r: PlanRect) -> nucleus.skia.RectF {
        var out = nucleus.skia.RectF()
        out.x = r.x
        out.y = r.y
        out.width = r.w
        out.height = r.h
        return out
    }

    static func rectF(_ f: Float4) -> nucleus.skia.RectF {
        var out = nucleus.skia.RectF()
        out.x = f.0
        out.y = f.1
        out.width = f.2
        out.height = f.3
        return out
    }

    static func color(_ c: Float4) -> nucleus.skia.Color {
        var out = nucleus.skia.Color()
        out.r = c.0
        out.g = c.1
        out.b = c.2
        out.a = c.3
        return out
    }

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
    static func clip(to shape: EffectShape, on canvas: nucleus.skia.Canvas) {
        switch shape {
        case .rect(let r):
            unsafe canvas.clipRect(rectF(r), true)
        case .rrect(let r, let radii):
            let rr = nucleus.skia.RRectRadii(
                topLeft: radii.0, topRight: radii.1, bottomRight: radii.2, bottomLeft: radii.3)
            unsafe canvas.clipRRect(rectF(r), rr, true)
        }
    }

    /// Draw `spec` on a surface that no composition planned, reading what of it
    /// lies inside.
    static func draw(
        _ spec: ExecSpec, on surface: nucleus.skia.Surface, onto canvas: nucleus.skia.Canvas
    ) -> Int {
        let whole = RegionRect(
            x: 0, y: 0, width: unsafe surface.width(), height: unsafe surface.height())
        guard let reads = spec.reads?.intersection(whole) else { return 0 }
        return unsafe draw(spec, reading: reads, on: surface, onto: canvas)
    }

    /// Draw `spec`, whose filter reads `area` of what `surface` holds. The area
    /// is whole pixels, and bounds storage alone: sampling and clipping stay in
    /// phase with the fractional region, which strict image sampling confines
    /// a material's input to.
    static func draw(
        _ spec: ExecSpec, reading area: RegionRect, on surface: nucleus.skia.Surface,
        onto canvas: nucleus.skia.Canvas
    ) -> Int {
        if let sigma = spec.clearBlurSigma {
            guard spec.alpha > 0 else { return 0 }
            unsafe canvas.save()
            unsafe clip(to: spec.shape, on: canvas)
            unsafe canvas.blurBackdrop(sigma, spec.alpha)
            unsafe canvas.restore()
            return 1
        }
        // A nontrivial Gaussian reads the prefix into filter scratch before
        // drawing the filtered result back to the surface. A near-identity
        // filter can fold into the final draw and needs independent storage.
        let sigma = spec.materialSigma
        if sigma.isFinite && sigma >= 1 {
            let view = unsafe surface.imageView()
            return unsafe execute(spec, liveSnapshot: view, prefix: view, onto: canvas)
        }
        let source = unsafe Trace.zone("renderer.backdrop_snapshot") {
            if Trace.enabled {
                Trace.plot("swift.renderer.backdrop_copy_pixels", area.pixelCount)
            }
            return unsafe surface.imageCopy(area.x, area.y, area.width, area.height)
        }
        return unsafe execute(
            spec, liveSnapshot: source, prefix: source, originX: area.x, originY: area.y,
            onto: canvas)
    }

    /// Execute one backdrop command at its exact position in the frame stream.
    /// `liveSnapshot` is the accumulator immediately before this command;
    /// `prefix` is an optional explicit behind-window source.
    static func execute(
        _ spec: ExecSpec, liveSnapshot: nucleus.skia.Image, prefix: nucleus.skia.Image?,
        originX: Int32 = 0, originY: Int32 = 0,
        onto canvas: nucleus.skia.Canvas
    ) -> Int {
        guard spec.enabled else { return 0 }
        let source =
            unsafe spec.blendingMode == .behindWindow
            ? (prefix ?? liveSnapshot)
            : liveSnapshot
        guard unsafe source.isValid() else { return 0 }
        let region = rectF(spec.region)

        unsafe canvas.save()
        unsafe clip(to: spec.shape, on: canvas)

        var blurPaint = nucleus.skia.Paint()
        blurPaint.blurSigma = spec.materialSigma
        blurPaint.saturation = spec.saturation
        blurPaint.alpha = spec.alpha
        // Sample the same region of the source and composite it back blurred.
        var sample = region
        // SkRect constructs its far edges in Float. Translate both edges
        // after that rounding so the draw remains an exact translation.
        sample.width = (region.x + region.width) - region.x
        sample.height = (region.y + region.height) - region.y
        sample.x -= Float(originX)
        sample.y -= Float(originY)
        unsafe canvas.drawImageRect(source, sample, region, blurPaint)

        if spec.tintBlend > 0 {
            var tint = nucleus.skia.Paint()
            tint.color = color(spec.tintRgba)
            tint.alpha = spec.tintBlend
            unsafe canvas.drawRect(region, tint)
        }
        unsafe canvas.restore()
        return 1
    }
}
