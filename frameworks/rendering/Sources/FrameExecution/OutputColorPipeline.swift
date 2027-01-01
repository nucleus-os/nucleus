package import BitmeadowGraphics
#if os(Android)
import Android
#elseif os(Linux)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import CRT
#elseif arch(wasm32)
import WasmLibc
#endif

/// Everything one output's final pass converts its composition with: the
/// display's color, night light, any gamma-control ramp, and the depth of
/// the buffer it writes.
package struct OutputColorPipeline: Sendable, Hashable {
    package var color: OutputColorState
    /// The color temperature night light shifts white to, in kelvin; nil
    /// when night light is off.
    package var nightLightKelvin: Double?
    package var gammaRamp: OutputGammaRamp?
    /// The bits per component of the buffer the pass writes.
    package var targetBits: Int

    package init(
        color: OutputColorState, nightLightKelvin: Double? = nil,
        gammaRamp: OutputGammaRamp? = nil, targetBits: Int
    ) {
        self.color = color
        self.nightLightKelvin = nightLightKelvin
        self.gammaRamp = gammaRamp
        self.targetBits = targetBits
    }

    /// Whether the pass leaves sRGB content as it is, but for dithering: an
    /// sRGB client buffer may then go to the screen without composition.
    package var preservesSRGB: Bool {
        FinalPassParameters(self).isIdentity
    }

    /// The color space whose client buffers the display shows as they are,
    /// but for dithering: what a buffer must be in to go to the screen without
    /// composition. Night light and a gamma ramp adjust every color, and leave
    /// none.
    package var scanoutSpace: SurfaceColorSpace? {
        if preservesSRGB { return .sRGB }
        return nightLightKelvin == nil && gammaRamp == nil ? color.encoding : nil
    }
}

/// The values the final-pass shader runs on, derived from an
/// `OutputColorPipeline`, and a reference evaluation of the same steps.
///
/// 1. Decode extended sRGB to linear light, sign-preserving.
/// 2. Convert to the display's primaries, adapting D65 to its white with
///    Bradford; night light then scales each of the display's linear
///    channels, balancing its white to the black body's, as a display's own
///    white balance does, so no color gains a negative component.
/// 3. Clip negative components to zero, and fit the display's headroom: a
///    color whose largest component passes the knee, three quarters of the
///    headroom and never below one, has that component rolled off
///    exponentially toward the headroom, the others scaled with it so its hue
///    stays. In SDR the headroom is one, and a color above one is scaled down
///    by its largest component.
/// 4. Encode with the display's transfer function, or for a LUT profile with
///    the sRGB curve and the profile's cube.
/// 5. Apply the gamma-control ramp.
/// 6. Dither to the target's depth; the target quantizes.
package struct FinalPassParameters: Hashable {
    package enum Encoding: Hashable {
        case sRGB
        /// A power law with this exponent.
        case gamma(Float)
        /// SMPTE ST 2084, with linear one at `referenceWhite` cd/m².
        case perceptualQuantizer(referenceWhite: Float)
        /// BT.2100 HLG, with linear one at `referenceWhite` cd/m² of a
        /// 1000 cd/m² display.
        case hybridLogGamma(referenceWhite: Float)
        /// Per-channel tables, interleaved RGB, sampled evenly over `0...1`.
        case toneCurves([Float])
        /// The sRGB curve, then this cube.
        case cube(OutputColorLUT)
    }

    /// Row-major, from linear sRGB to the display's linear values.
    package let matrix: [Float]
    package let encoding: Encoding
    /// Interleaved RGB over `0...1`; nil without a ramp.
    package let ramp: [Float]?
    /// The target's largest code value: 255 for eight bits.
    package let levels: Float
    /// The largest working-space value the display shows: one in SDR.
    package let headroom: Float

    package init(_ pipeline: OutputColorPipeline) {
        let color = pipeline.color
        let shift = pipeline.nightLightKelvin.map(ColorMath.nightLightShift) ?? .identity
        let sRGB = ColorMath.toXYZ(.sRGB)
        let unshifted: Matrix3
        if let lut = color.lut {
            // The cube takes sRGB values: night light balances white within
            // sRGB.
            unshifted = .identity
            encoding = .cube(lut)
        } else {
            unshifted =
                ColorMath.toXYZ(color.primaries).inverse
                * ColorMath.bradford(from: Chromaticity.d65, to: color.primaries.white) * sRGB
            switch color.transfer {
            case .sRGB: encoding = .sRGB
            case .gamma(let exponent): encoding = .gamma(Float(exponent))
            case .perceptualQuantizer:
                encoding = .perceptualQuantizer(
                    referenceWhite: Float(color.luminance.referenceWhite))
            case .hybridLogGamma:
                encoding = .hybridLogGamma(referenceWhite: Float(color.luminance.referenceWhite))
            case .toneCurves(let red, let green, let blue):
                encoding = .toneCurves(Self.interleave(red, green, blue))
            }
        }
        // Night light's gains are the display's linear values of the black
        // body's white.
        let gains =
            (unshifted * sRGB.inverse * shift * sRGB).applied(to: SIMD3(1, 1, 1))
            / unshifted.applied(to: SIMD3(1, 1, 1))
        let toDisplay = Matrix3.diagonal(gains) * unshifted
        // Night light's white is the brightest the display shows.
        let white = toDisplay.applied(to: SIMD3(1, 1, 1))
        let brightest = max(white.x, white.y, white.z)
        matrix = (toDisplay * Matrix3.scale(1 / brightest)).rowMajor.map(Float.init)
        ramp = pipeline.gammaRamp.map { ramp in
            Self.interleave(
                ramp.red.map { Float($0) / 65535 }, ramp.green.map { Float($0) / 65535 },
                ramp.blue.map { Float($0) / 65535 })
        }
        levels = Float((1 << max(1, pipeline.targetBits)) - 1)
        headroom = Float(color.headroom)
    }

    /// Where the roll-off toward `headroom` begins.
    package var knee: Float { headroom <= 1 ? 1 : max(1, 0.75 * headroom) }

    /// The linear value the largest signal value stands for: past the
    /// headroom where the encoding is absolute.
    var signalPeak: Double {
        switch encoding {
        case .perceptualQuantizer(let white): 10_000 / Double(white)
        case .hybridLogGamma(let white): 1_000 / Double(white)
        default: 1
        }
    }

    /// The value the largest component `largest` maps to.
    func toneMapped(_ largest: Float) -> Float {
        guard largest > knee else { return largest }
        guard headroom > knee else { return headroom }
        let span = headroom - knee
        return knee + span * (1 - Float(exp(-Double((largest - knee) / span))))
    }

    /// Whether sRGB content comes out as it went in.
    var isIdentity: Bool {
        guard ramp == nil, encoding == .sRGB else { return false }
        let identity: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        return zip(matrix, identity).allSatisfy { abs($0 - $1) < 1e-4 }
    }

    /// Steps 1 to 5 for one extended-sRGB color: what the shader writes
    /// before dithering.
    func evaluate(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let linear = SIMD3(
            ColorMath.decodeSRGB(color.x), ColorMath.decodeSRGB(color.y),
            ColorMath.decodeSRGB(color.z))
        var converted = SIMD3(
            matrix[0] * linear.x + matrix[1] * linear.y + matrix[2] * linear.z,
            matrix[3] * linear.x + matrix[4] * linear.y + matrix[5] * linear.z,
            matrix[6] * linear.x + matrix[7] * linear.y + matrix[8] * linear.z)
        converted = converted.map { max($0, 0) }
        let largest = max(converted.x, converted.y, converted.z)
        if largest > knee { converted *= toneMapped(largest) / largest }
        if case .cube(let lut) = encoding {
            let encoded = ColorMath.tetrahedral(lut, converted.map(ColorMath.encodeSRGB))
            guard ramp != nil else { return encoded }
            return SIMD3(
                ramped(encoded.x, channel: 0), ramped(encoded.y, channel: 1),
                ramped(encoded.z, channel: 2))
        }
        return SIMD3(
            encode(converted.x, channel: 0), encode(converted.y, channel: 1),
            encode(converted.z, channel: 2))
    }

    /// Steps 4 and 5 for one component of a display-linear color: its
    /// encoding and the gamma ramp. Every encoding but a LUT profile's cube
    /// is per channel.
    func encode(_ value: Float, channel: Int) -> Float {
        let encoded: Float
        switch encoding {
        case .sRGB: encoded = ColorMath.encodeSRGB(value)
        case .gamma(let exponent): encoded = ColorMath.power(value, 1 / exponent)
        case .perceptualQuantizer(let white): encoded = ColorMath.encodePQ(value * white / 10_000)
        case .hybridLogGamma(let white): encoded = ColorMath.encodeHLG(value * white / 1_000)
        case .toneCurves(let curves): encoded = Self.sample(curves, channel: channel, at: value)
        case .cube: preconditionFailure("a LUT profile's encoding is not per channel")
        }
        return ramped(encoded, channel: channel)
    }

    private func ramped(_ value: Float, channel: Int) -> Float {
        guard let ramp else { return value }
        return Self.sample(ramp, channel: channel, at: value)
    }

    private static func interleave(_ red: [Float], _ green: [Float], _ blue: [Float]) -> [Float] {
        var values: [Float] = []
        values.reserveCapacity(red.count * 3)
        for index in red.indices {
            values += [red[index], green[index], blue[index]]
        }
        return values
    }

    /// Linear interpolation of an interleaved table at `x` over `0...1`.
    private static func sample(_ table: [Float], channel: Int, at x: Float) -> Float {
        let count = table.count / 3
        let position = min(max(x, 0), 1) * Float(count - 1)
        let lower = min(Int(position), count - 2)
        let fraction = position - Float(lower)
        return table[lower * 3 + channel] * (1 - fraction)
            + table[(lower + 1) * 3 + channel] * fraction
    }
}

extension SIMD3 where Scalar == Float {
    func map(_ transform: (Float) -> Float) -> SIMD3<Float> {
        SIMD3(transform(x), transform(y), transform(z))
    }
}

/// A 3×3 matrix of doubles, stored by row.
struct Matrix3: Hashable {
    var rows: [SIMD3<Double>]

    static let identity = Matrix3(rows: [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)])

    static func scale(_ factor: Double) -> Matrix3 {
        Matrix3(rows: identity.rows.map { $0 * factor })
    }

    static func diagonal(_ values: SIMD3<Double>) -> Matrix3 {
        Matrix3(rows: [SIMD3(values.x, 0, 0), SIMD3(0, values.y, 0), SIMD3(0, 0, values.z)])
    }

    var rowMajor: [Double] { rows.flatMap { [$0.x, $0.y, $0.z] } }

    func applied(to vector: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(
            (rows[0] * vector).sum(), (rows[1] * vector).sum(), (rows[2] * vector).sum())
    }

    static func * (lhs: Matrix3, rhs: Matrix3) -> Matrix3 {
        let columns = (0..<3).map { column in
            SIMD3(rhs.rows[0][column], rhs.rows[1][column], rhs.rows[2][column])
        }
        return Matrix3(
            rows: lhs.rows.map { row in
                SIMD3((row * columns[0]).sum(), (row * columns[1]).sum(), (row * columns[2]).sum())
            })
    }

    var inverse: Matrix3 {
        let (a, b, c) = (rows[0], rows[1], rows[2])
        let cofactors = [cross(b, c), cross(c, a), cross(a, b)]
        let determinant = (a * cofactors[0]).sum()
        // The cofactor rows are the inverse's columns.
        return Matrix3(
            rows: (0..<3).map { row in
                SIMD3(cofactors[0][row], cofactors[1][row], cofactors[2][row]) / determinant
            })
    }

    private func cross(_ u: SIMD3<Double>, _ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
    }
}

/// Colorimetry the final pass derives its matrix from.
enum ColorMath {
    static func xyz(_ chromaticity: Chromaticity) -> SIMD3<Double> {
        SIMD3(
            chromaticity.x / chromaticity.y, 1,
            (1 - chromaticity.x - chromaticity.y) / chromaticity.y)
    }

    /// The matrix from linear `primaries` to CIE XYZ, white at luminance one.
    static func toXYZ(_ primaries: DisplayPrimaries) -> Matrix3 {
        let red = xyz(primaries.red)
        let green = xyz(primaries.green)
        let blue = xyz(primaries.blue)
        let columns = Matrix3(
            rows: [
                SIMD3(red.x, green.x, blue.x), SIMD3(red.y, green.y, blue.y),
                SIMD3(red.z, green.z, blue.z),
            ])
        let scale = columns.inverse.applied(to: xyz(primaries.white))
        return columns * Matrix3.diagonal(scale)
    }

    /// The matrix from linear `primaries` to CIE XYZ, their white shown as D65,
    /// which is the working space's.
    static func toAdaptedXYZ(_ primaries: DisplayPrimaries) -> Matrix3 {
        bradford(from: primaries.white, to: .d65) * toXYZ(primaries)
    }

    /// The white of the XYZ that ICC profiles map to: D50, as ICC.1 rounds it.
    static let profileWhite = SIMD3(0.9642, 1.0, 0.8249)

    private static let bradfordCone = Matrix3(
        rows: [
            SIMD3(0.8951, 0.2664, -0.1614), SIMD3(-0.7502, 1.7135, 0.0367),
            SIMD3(0.0389, -0.0685, 1.0296),
        ])

    /// Bradford adaptation of XYZ from white `source` to white `destination`.
    static func bradford(from source: Chromaticity, to destination: Chromaticity) -> Matrix3 {
        bradford(from: xyz(source), to: xyz(destination))
    }

    static func bradford(from source: SIMD3<Double>, to destination: SIMD3<Double>) -> Matrix3 {
        let from = bradfordCone.applied(to: source)
        let to = bradfordCone.applied(to: destination)
        return bradfordCone.inverse * Matrix3.diagonal(to / from) * bradfordCone
    }

    /// The chromaticity of a black body at `kelvin`, after Kim et al.'s
    /// cubic fit to the Planckian locus over 1667–25000 K.
    static func planckian(_ kelvin: Double) -> Chromaticity {
        let t = min(max(kelvin, 1667), 25_000)
        let (t1, t2, t3) = (1e3 / t, 1e6 / (t * t), 1e9 / (t * t * t))
        let x =
            t <= 4000
            ? -0.2661239 * t3 - 0.2343589 * t2 + 0.8776956 * t1 + 0.179910
            : -3.0258469 * t3 + 2.1070379 * t2 + 0.2226347 * t1 + 0.240390
        let y: Double
        if t <= 2222 {
            y = -1.1063814 * x * x * x - 1.34811020 * x * x + 2.18555832 * x - 0.20219683
        } else if t <= 4000 {
            y = -0.9549476 * x * x * x - 1.37418593 * x * x + 2.09137015 * x - 0.16748867
        } else {
            y = 3.0817580 * x * x * x - 5.87338670 * x * x + 3.75112997 * x - 0.37001483
        }
        return Chromaticity(x: x, y: y)
    }

    /// The temperature night light measures its shift from: daylight, whose
    /// shift to itself is none.
    static let daylightKelvin = 6500.0

    /// Night light's shift of white, in XYZ: the adaptation from a black body
    /// at daylight to one at `kelvin`.
    static func nightLightShift(_ kelvin: Double) -> Matrix3 {
        bradford(from: planckian(daylightKelvin), to: planckian(kelvin))
    }

    static func decodeSRGB(_ value: Float) -> Float {
        let magnitude = abs(value)
        let linear =
            magnitude <= 0.04045 ? magnitude / 12.92 : power((magnitude + 0.055) / 1.055, 2.4)
        return value < 0 ? -linear : linear
    }

    static func encodeSRGB(_ value: Float) -> Float {
        value <= 0.0031308 ? value * 12.92 : 1.055 * power(value, 1 / 2.4) - 0.055
    }

    static func encodePQ(_ value: Float) -> Float {
        let (m1, m2): (Float, Float) = (0.1593017578125, 78.84375)
        let (c1, c2, c3): (Float, Float, Float) = (0.8359375, 18.8515625, 18.6875)
        let raised = power(max(value, 0), m1)
        return power((c1 + c2 * raised) / (1 + c3 * raised), m2)
    }

    static func decodePQ(_ value: Float) -> Float {
        let (m1, m2) = (0.1593017578125, 78.84375)
        let (c1, c2, c3) = (0.8359375, 18.8515625, 18.6875)
        let root = pow(Double(min(max(value, 0), 1)), 1 / m2)
        return Float(pow(max(root - c1, 0) / (c2 - c3 * root), 1 / m1))
    }

    static func encodeHLG(_ value: Float) -> Float {
        let (a, b, c): (Float, Float, Float) = (0.17883277, 0.28466892, 0.55991073)
        let scene = max(value, 0)
        return scene <= 1 / 12
            ? (3 * scene).squareRoot() : a * Float(log(Double(12 * scene - b))) + c
    }

    /// `base` raised to `exponent`, through `Double`: the `Float` overloads
    /// are not on every platform's C library.
    static func power(_ base: Float, _ exponent: Float) -> Float {
        Float(pow(Double(base), Double(exponent)))
    }

    /// `lut` at `value`, interpolated tetrahedrally.
    static func tetrahedral(_ lut: OutputColorLUT, _ value: SIMD3<Float>) -> SIMD3<Float> {
        let scale = Float(lut.size - 1)
        let point: SIMD3<Float> = value.map { min(max($0, 0), 1) * scale }
        let base: SIMD3<Float> = point.map { min($0.rounded(.down), scale - 1) }
        let f: SIMD3<Float> = point - base
        let (r, g, b) = (Int(base.x), Int(base.y), Int(base.z))
        func corner(_ dr: Int, _ dg: Int, _ db: Int) -> SIMD3<Float> {
            lut.value(r: r + dr, g: g + dg, b: b + db)
        }
        // The tetrahedron containing `f`: its corners from (0,0,0) to
        // (1,1,1), stepping along the largest fraction first.
        let order: [(Int, Int, Int)]
        let weights: [Float]
        if f.x > f.y {
            if f.y > f.z {
                order = [(1, 0, 0), (1, 1, 0)]
                weights = [1 - f.x, f.x - f.y, f.y - f.z, f.z]
            } else if f.x > f.z {
                order = [(1, 0, 0), (1, 0, 1)]
                weights = [1 - f.x, f.x - f.z, f.z - f.y, f.y]
            } else {
                order = [(0, 0, 1), (1, 0, 1)]
                weights = [1 - f.z, f.z - f.x, f.x - f.y, f.y]
            }
        } else if f.z > f.y {
            order = [(0, 0, 1), (0, 1, 1)]
            weights = [1 - f.z, f.z - f.y, f.y - f.x, f.x]
        } else if f.z > f.x {
            order = [(0, 1, 0), (0, 1, 1)]
            weights = [1 - f.y, f.y - f.z, f.z - f.x, f.x]
        } else {
            order = [(0, 1, 0), (1, 1, 0)]
            weights = [1 - f.y, f.y - f.x, f.x - f.z, f.z]
        }
        var result: SIMD3<Float> = corner(0, 0, 0) * weights[0]
        result += corner(order[0].0, order[0].1, order[0].2) * weights[1]
        result += corner(order[1].0, order[1].1, order[1].2) * weights[2]
        result += corner(1, 1, 1) * weights[3]
        return result
    }
}
