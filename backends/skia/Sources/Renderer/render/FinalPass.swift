import SkiaGraphiteBridge
internal import FramePlanning
internal import RenderModel

/// What each image of an output's pool lacks of its composition, as a bounded
/// region, however long the image stays reserved. An absent slot needs a full
/// draw.
package final class FinalPassHistory {
    /// How the pixels the images hold were made from the composition.
    private enum Conversion: Equatable {
        case none
        case pipeline(OutputColorPipeline)
    }

    private var conversion: Conversion?
    private var pending: [ObjectIdentifier: Region] = [:]

    package init() {}

    package struct Target {
        fileprivate let history: FinalPassHistory
        fileprivate let slot: ObjectIdentifier

        /// Consume the old contents before recording. Only a successful
        /// submission makes the new contents reusable.
        func begin(pipeline: OutputColorPipeline?, damage: Region?) -> Region? {
            let conversion = pipeline.map(Conversion.pipeline) ?? .none
            guard conversion == history.conversion, let damage else {
                history.invalidate()
                history.conversion = conversion
                return nil
            }
            if !damage.isEmpty {
                for id in history.pending.keys {
                    history.pending[id] = history.pending[id]?.union(damage).bounded(
                        to: FrameDamage.maximumRectangles)
                }
            }
            guard let repair = history.pending.removeValue(forKey: slot) else { return nil }
            // A forced present still needs a real render submission to
            // signal the display fence, even on an already current image.
            return repair.isEmpty
                ? Region(RegionRect(x: 0, y: 0, width: 1, height: 1)) : repair
        }

        /// Draw only `area` into the image, whatever it held. What the pool's
        /// images hold is not known afterwards.
        func beginCover(_ area: Region) -> Region {
            history.invalidate()
            return area
        }

        func submitted() {
            if history.conversion != nil { history.pending[slot] = Region() }
        }
    }

    package func target(for slot: AnyObject) -> Target {
        Target(history: self, slot: ObjectIdentifier(slot))
    }

    package func invalidate() {
        conversion = nil
        pending.removeAll(keepingCapacity: true)
    }

    /// Forget an image that leaves the pool, before another can take its
    /// identity.
    package func forget(_ slot: AnyObject) { pending[ObjectIdentifier(slot)] = nil }
}

/// The final pass: one shader per output that converts its composition, in
/// extended sRGB, into the values its display is sent, and dithers them to
/// the depth of the buffer it writes. `FinalPassParameters` describes the
/// steps; this draws them.
///
/// Owned by the frame driver, on its recorder. It keeps each output's lookup
/// tables until that output's parameters change.
@safe final class FinalPass {
    private let recorder: nucleus.skia.Recorder
    private let effect: nucleus.skia.RuntimeEffect
    private let noise: nucleus.skia.Image
    /// A one-pixel table bound where a parameter set needs none.
    private let unused: nucleus.skia.Image
    private var outputs:
        [UInt64: (pipeline: OutputColorPipeline, parameters: FinalPassParameters, tables: Tables)] =
            [:]

    @safe private struct Tables {
        var curve: nucleus.skia.Image
        var curveSize: Int
        var cube: nucleus.skia.Image
        var cubeSize: Int
        var ramp: nucleus.skia.Image
        var rampSize: Int
    }

    /// Nil when the GPU cannot make the pass's program or its threshold map.
    init?(recorder: nucleus.skia.Recorder) {
        unsafe self.recorder = recorder
        let source = Array(Self.source.utf8)
        let effect = nucleus.skia.makeRuntimeEffect(source.span)
        guard effect.isValid() else { return nil }
        self.effect = effect
        var thresholds: [Float] = []
        for threshold in BlueNoise.thresholds {
            thresholds += [threshold, threshold, threshold, 1]
        }
        guard
            let noise = unsafe Self.image(
                recorder: recorder, width: BlueNoise.size, height: BlueNoise.size,
                rgba: thresholds),
            let unused = unsafe Self.image(
                recorder: recorder, width: 1, height: 1, rgba: [0, 0, 0, 1])
        else { return nil }
        unsafe self.noise = noise
        unsafe self.unused = unused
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
        unsafe children.addImage(tables.curve, true, false)
        unsafe children.addImage(tables.cube, false, false)
        unsafe children.addImage(tables.ramp, true, false)
        unsafe children.addImage(noise, false, true)
        let m = parameters.matrix
        let (encoding, exponent): (Float, Float) =
            switch parameters.encoding {
            case .sRGB: (0, 1)
            case .gamma(let value): (1, value)
            case .perceptualQuantizer(let white): (2, white / 10_000)
            case .hybridLogGamma(let white): (3, white / 1_000)
            case .toneCurves: (4, 1)
            case .cube: (5, 1)
            }
        let uniforms: [Float] =
            m + [
                encoding, exponent, Float(tables.curveSize), Float(tables.cubeSize),
                Float(tables.rampSize), parameters.levels, parameters.headroom,
                parameters.knee, Float(origin.x), Float(origin.y),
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
        var made = unsafe Tables(
            curve: unused, curveSize: 0, cube: unused, cubeSize: 0, ramp: unused, rampSize: 0)
        switch parameters.encoding {
        case .toneCurves(let curves):
            guard let curve = unsafe table(curves) else { return nil }
            unsafe made.curve = curve
            made.curveSize = curves.count / 3
        case .cube(let lut):
            // Red along each row, a row per green, blue in successive blocks.
            var rgba = [Float](repeating: 1, count: lut.size * lut.size * lut.size * 4)
            for b in 0..<lut.size {
                for g in 0..<lut.size {
                    for r in 0..<lut.size {
                        let value = lut.value(r: r, g: g, b: b)
                        let pixel = (g * lut.size * lut.size + b * lut.size + r) * 4
                        rgba[pixel] = value.x
                        rgba[pixel + 1] = value.y
                        rgba[pixel + 2] = value.z
                    }
                }
            }
            guard
                let cube = unsafe Self.image(
                    recorder: recorder, width: lut.size * lut.size, height: lut.size, rgba: rgba)
            else { return nil }
            unsafe made.cube = cube
            made.cubeSize = lut.size
        default:
            break
        }
        if let ramp = parameters.ramp {
            guard let image = unsafe table(ramp) else { return nil }
            unsafe made.ramp = image
            made.rampSize = ramp.count / 3
        }
        outputs[outputID] = (pipeline, parameters, made)
        return (parameters, made)
    }

    /// A one-row image of an interleaved RGB table.
    private func table(_ values: [Float]) -> nucleus.skia.Image? {
        var rgba: [Float] = []
        rgba.reserveCapacity(values.count / 3 * 4)
        for index in stride(from: 0, to: values.count, by: 3) {
            rgba += [values[index], values[index + 1], values[index + 2], 1]
        }
        return unsafe Self.image(recorder: recorder, width: values.count / 3, height: 1, rgba: rgba)
    }

    private static func image(
        recorder: nucleus.skia.Recorder, width: Int, height: Int, rgba: [Float]
    ) -> nucleus.skia.Image? {
        let halves = rgba.map { Float16($0).bitPattern }
        let raster = nucleus.skia.makeRasterImageRGBAHalf(
            Int32(width), Int32(height), halves.span)
        guard raster.isValid() else { return nil }
        let image = unsafe recorder.makeTextureImage(raster)
        return unsafe image.isValid() ? image : nil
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
