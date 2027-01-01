import FrameExecution
import RenderModel
import SkiaGraphiteBridge

/// The steps that `FinalPassParameters` describes, as a program of Skia's: what
/// the native composer's conversion is compared with.
@safe struct FinalPass {
    private let recorder: bitmeadow.skia.Recorder
    private let effect: bitmeadow.skia.RuntimeEffect
    private let parameters: FinalPassParameters

    /// Nil when Skia cannot make the program.
    init?(recorder: bitmeadow.skia.Recorder, pipeline: OutputColorPipeline) {
        unsafe self.recorder = recorder
        let source = Array(Self.source.utf8)
        effect = bitmeadow.skia.makeRuntimeEffect(source.span)
        parameters = FinalPassParameters(pipeline)
        guard effect.isValid() else { return nil }
    }

    /// Draw in absolute output coordinates so both sampling and dither
    /// stay aligned on partial repairs. A nil repair covers the entire target.
    func draw(
        _ source: bitmeadow.skia.Image, onto target: bitmeadow.skia.Surface, repair: Region? = nil
    ) -> Bool {
        let canvas = unsafe target.getCanvas()
        guard unsafe source.isValid(), unsafe canvas.isValid() else { return false }
        var children = bitmeadow.skia.RuntimeChildren()
        unsafe children.addImage(source, false, false)
        let tables = parameters.makeTables()
        for (table, isSmooth, repeats) in [
            (tables.curve, true, false), (tables.cube, false, false), (tables.ramp, true, false),
            (.noise, false, true),
        ] {
            // Where nothing looks a table up, one pixel stands in for it.
            unsafe children.addImage(
                Self.image(of: table.size > 0 ? table : .unused, on: recorder), isSmooth, repeats)
        }
        let (encoding, exponent) = parameters.program
        let uniforms: [Float] =
            parameters.matrix + [
                Float(encoding.rawValue), exponent, Float(tables.curve.size),
                Float(tables.cube.size), Float(tables.ramp.size), parameters.levels,
                parameters.headroom, parameters.knee,
            ]
        let shader = unsafe effect.makeShaderWithChildren(uniforms.span, children)
        guard unsafe shader.isValid() else { return false }
        let areas =
            unsafe repair?.rectangles
            ?? [RegionRect(x: 0, y: 0, width: target.width(), height: target.height())]
        var paint = bitmeadow.skia.Paint()
        paint.alpha = 1
        paint.blend = bitmeadow.skia.BlendMode.src
        for area in areas {
            var rect = bitmeadow.skia.RectF()
            rect.x = Float(area.x)
            rect.y = Float(area.y)
            rect.width = Float(area.width)
            rect.height = Float(area.height)
            unsafe canvas.drawShaderRect(rect, shader, paint)
        }
        return true
    }

    /// Upload `table` with the recording being made.
    static func image(
        of table: FinalPassParameters.Table, on recorder: bitmeadow.skia.Recorder
    ) -> bitmeadow.skia.Image {
        unsafe recorder.makeTextureImage(
            bitmeadow.skia.makeRasterImageRGBAHalf(
                Int32(table.width), Int32(table.height), table.halves.span))
    }

    /// The program. Children, in order: the composition, the tone curves,
    /// the cube, the gamma ramp, and the threshold map; tables are sampled
    /// at texel centers in pixel coordinates.
    static let source = """
        uniform shader source;
        uniform shader curve;
        uniform shader cube;
        uniform shader ramp;
        uniform shader noise;
        uniform float m00; uniform float m01; uniform float m02;
        uniform float m10; uniform float m11; uniform float m12;
        uniform float m20; uniform float m21; uniform float m22;
        uniform float encoding;
        uniform float exponent;
        uniform float curveSize;
        uniform float cubeSize;
        uniform float rampSize;
        uniform float levels;
        uniform float headroom;
        uniform float knee;

        float decodeSRGB(float v) {
            float a = abs(v);
            float l = a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4);
            return v < 0 ? -l : l;
        }
        float encodeSRGB(float v) {
            return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1.0 / 2.4) - 0.055;
        }
        float encodePQ(float v) {
            float p = pow(max(v, 0.0), 0.1593017578125);
            return pow((0.8359375 + 18.8515625 * p) / (1.0 + 18.6875 * p), 78.84375);
        }
        float encodeHLG(float v) {
            v = max(v, 0.0);
            return v <= 1.0 / 12.0
                ? sqrt(3.0 * v) : 0.17883277 * log(12.0 * v - 0.28466892) + 0.55991073;
        }
        float3 curves(float3 v) {
            float3 x = clamp(v, 0.0, 1.0) * (curveSize - 1.0) + 0.5;
            return float3(
                curve.eval(float2(x.r, 0.5)).r, curve.eval(float2(x.g, 0.5)).g,
                curve.eval(float2(x.b, 0.5)).b);
        }
        float3 ramped(float3 v) {
            float3 x = clamp(v, 0.0, 1.0) * (rampSize - 1.0) + 0.5;
            return float3(
                ramp.eval(float2(x.r, 0.5)).r, ramp.eval(float2(x.g, 0.5)).g,
                ramp.eval(float2(x.b, 0.5)).b);
        }
        float3 corner(float3 i) {
            return float3(cube.eval(float2(i.r + i.b * cubeSize + 0.5, i.g + 0.5)).rgb);
        }
        float3 tetrahedral(float3 v) {
            float3 p = clamp(v, 0.0, 1.0) * (cubeSize - 1.0);
            float3 i = min(floor(p), float3(cubeSize - 2.0));
            float3 f = p - i;
            float3 c000 = corner(i);
            float3 c111 = corner(i + float3(1.0));
            if (f.r > f.g) {
                if (f.g > f.b) {
                    return c000 * (1.0 - f.r) + corner(i + float3(1, 0, 0)) * (f.r - f.g)
                        + corner(i + float3(1, 1, 0)) * (f.g - f.b) + c111 * f.b;
                } else if (f.r > f.b) {
                    return c000 * (1.0 - f.r) + corner(i + float3(1, 0, 0)) * (f.r - f.b)
                        + corner(i + float3(1, 0, 1)) * (f.b - f.g) + c111 * f.g;
                }
                return c000 * (1.0 - f.b) + corner(i + float3(0, 0, 1)) * (f.b - f.r)
                    + corner(i + float3(1, 0, 1)) * (f.r - f.g) + c111 * f.g;
            }
            if (f.b > f.g) {
                return c000 * (1.0 - f.b) + corner(i + float3(0, 0, 1)) * (f.b - f.g)
                    + corner(i + float3(0, 1, 1)) * (f.g - f.r) + c111 * f.r;
            } else if (f.b > f.r) {
                return c000 * (1.0 - f.g) + corner(i + float3(0, 1, 0)) * (f.g - f.b)
                    + corner(i + float3(0, 1, 1)) * (f.b - f.r) + c111 * f.r;
            }
            return c000 * (1.0 - f.g) + corner(i + float3(0, 1, 0)) * (f.g - f.r)
                + corner(i + float3(1, 1, 0)) * (f.r - f.b) + c111 * f.b;
        }

        half4 main(float2 p) {
            float3 c = float3(source.eval(p).rgb);
            float3 l = float3(decodeSRGB(c.r), decodeSRGB(c.g), decodeSRGB(c.b));
            float3 d = float3(
                m00 * l.r + m01 * l.g + m02 * l.b,
                m10 * l.r + m11 * l.g + m12 * l.b,
                m20 * l.r + m21 * l.g + m22 * l.b);
            d = max(d, float3(0.0));
            float largest = max(d.r, max(d.g, d.b));
            if (largest > knee) {
                float span = headroom - knee;
                float mapped = span > 0.0
                    ? knee + span * (1.0 - exp(-(largest - knee) / span)) : headroom;
                d *= mapped / largest;
            }
            float3 e;
            if (encoding < 0.5) {
                e = float3(encodeSRGB(d.r), encodeSRGB(d.g), encodeSRGB(d.b));
            } else if (encoding < 1.5) {
                e = pow(d, float3(1.0 / exponent));
            } else if (encoding < 2.5) {
                e = float3(
                    encodePQ(d.r * exponent), encodePQ(d.g * exponent), encodePQ(d.b * exponent));
            } else if (encoding < 3.5) {
                e = float3(
                    encodeHLG(d.r * exponent), encodeHLG(d.g * exponent),
                    encodeHLG(d.b * exponent));
            } else if (encoding < 4.5) {
                e = curves(d);
            } else {
                e = tetrahedral(float3(encodeSRGB(d.r), encodeSRGB(d.g), encodeSRGB(d.b)));
            }
            if (rampSize > 0.5) { e = ramped(e); }
            float3 threshold = float3(
                noise.eval(p).r, noise.eval(p + float2(21.0, 37.0)).r,
                noise.eval(p + float2(43.0, 11.0)).r);
            e += (threshold - 0.5) / levels;
            return half4(half3(e), 1.0);
        }
        """
}
