internal import FrameExecution
internal import RenderModel
import SkiaGraphiteBridge

/// The final pass: one shader per output that converts its composition, in
/// extended sRGB, into the values its display is sent, and dithers them to
/// the depth of the buffer it writes. `FinalPassParameters` describes the
/// steps; this draws them.
///
/// Owned by the frame driver, on its recorder. It keeps each output's lookup
/// tables until that output's parameters change.
@safe final class FinalPass {
    private let recorder: nucleus.skia.Recorder
    private let storage: ImageStorage
    private let effect: nucleus.skia.RuntimeEffect
    private let noise: Table
    /// A one-pixel table bound where a parameter set needs none.
    private let unused: Table
    private var outputs:
        [UInt64: (pipeline: OutputColorPipeline, parameters: FinalPassParameters, tables: Tables)] =
            [:]

    @safe struct Table {
        let image: nucleus.skia.Image
        /// The entries along each axis; 0 when nothing looks it up.
        let size: Int
        let hold: ImageStorage.Hold
    }

    private struct Tables {
        let curve: Table
        let cube: Table
        let ramp: Table
    }

    /// Nil when the GPU cannot make the pass's program or its threshold map.
    init?(recorder: nucleus.skia.Recorder, storage: ImageStorage) {
        unsafe self.recorder = recorder
        self.storage = storage
        let source = Array(Self.source.utf8)
        let effect = nucleus.skia.makeRuntimeEffect(source.span)
        guard effect.isValid() else { return nil }
        self.effect = effect
        guard let noise = unsafe Self.table(recorder, storage, .noise),
            let unused = unsafe Self.table(recorder, storage, .unused)
        else { return nil }
        self.noise = noise
        self.unused = unused
    }

    /// Forget `outputID`'s tables.
    func forget(_ outputID: UInt64) {
        outputs[outputID] = nil
    }

    /// Draw in absolute output coordinates so both sampling and dither
    /// stay aligned on partial repairs. A nil repair covers the entire target.
    /// `source` holds the output's pixels from `origin` on.
    func draw(
        _ source: nucleus.skia.Image, at origin: (x: Int32, y: Int32) = (0, 0),
        onto target: nucleus.skia.Surface,
        outputID: UInt64, pipeline: OutputColorPipeline, repair: Region? = nil
    ) -> Bool {
        guard unsafe target.isValid(), unsafe source.isValid(),
            let (parameters, tables) = prepared(outputID, pipeline)
        else { return false }
        let canvas = unsafe target.getCanvas()
        guard unsafe canvas.isValid() else { return false }
        var children = nucleus.skia.RuntimeChildren()
        unsafe children.addImage(source, false, false)
        unsafe children.addImage(tables.curve.image, true, false)
        unsafe children.addImage(tables.cube.image, false, false)
        unsafe children.addImage(tables.ramp.image, true, false)
        unsafe children.addImage(noise.image, false, true)
        for table in [tables.curve, tables.cube, tables.ramp, noise] { table.hold.read() }
        let m = parameters.matrix
        let (encoding, exponent) = parameters.program
        let uniforms: [Float] =
            m + [
                Float(encoding.rawValue), exponent, Float(tables.curve.size),
                Float(tables.cube.size), Float(tables.ramp.size), parameters.levels,
                parameters.headroom, parameters.knee, Float(origin.x), Float(origin.y),
            ]
        let shader = unsafe effect.makeShaderWithChildren(uniforms.span, children)
        guard unsafe shader.isValid() else { return false }
        let areas =
            unsafe repair?.rectangles
            ?? [RegionRect(x: 0, y: 0, width: target.width(), height: target.height())]
        var paint = nucleus.skia.Paint()
        paint.alpha = 1
        paint.blend = nucleus.skia.BlendMode.src
        for area in areas {
            var rect = nucleus.skia.RectF()
            rect.x = Float(area.x)
            rect.y = Float(area.y)
            rect.width = Float(area.width)
            rect.height = Float(area.height)
            unsafe canvas.drawShaderRect(rect, shader, paint)
        }
        return true
    }

    private func prepared(
        _ outputID: UInt64, _ pipeline: OutputColorPipeline
    ) -> (FinalPassParameters, Tables)? {
        if let cached = outputs[outputID], cached.pipeline == pipeline {
            return (cached.parameters, cached.tables)
        }
        let parameters = FinalPassParameters(pipeline)
        func table(_ table: FinalPassParameters.Table) -> Table? {
            guard table.size > 0 else { return unused }
            return unsafe Self.table(recorder, storage, table)
        }
        let tables = parameters.makeTables()
        guard let curve = table(tables.curve), let cube = table(tables.cube),
            let ramp = table(tables.ramp)
        else { return nil }
        let made = Tables(curve: curve, cube: cube, ramp: ramp)
        outputs[outputID] = (pipeline, parameters, made)
        return (parameters, made)
    }

    /// Upload `table` with the recording being made.
    static func table(
        _ recorder: nucleus.skia.Recorder, _ storage: ImageStorage,
        _ table: FinalPassParameters.Table
    ) -> Table? {
        let raster = nucleus.skia.makeRasterImageRGBAHalf(
            Int32(table.width), Int32(table.height), table.halves.span)
        let made = unsafe storage.make(
            .table, bytes: table.bytes, need: .required
        ) { unsafe recorder.texture(of: raster) }
        guard case .made(let (image, lease)) = unsafe made else { return nil }
        return unsafe Table(
            image: image, size: table.size, hold: ImageStorage.Hold(lease, in: storage))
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
        uniform float originX; uniform float originY;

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
            float3 c = float3(source.eval(p - float2(originX, originY)).rgb);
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
