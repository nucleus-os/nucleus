package import BitmeadowGraphics

/// How a shader takes a client's colors to the working space: premultiplied,
/// in extended sRGB. The shaders read it as it lies here.
///
/// Each linear sample blends what the client encoded and is decoded then. The
/// average of a shrunk image is one of decoded samples.
@frozen package struct ColorDecoding: BitwiseCopyable, Equatable, Sendable {
    package struct Steps: OptionSet, Sendable {
        package let rawValue: UInt32

        package init(rawValue: UInt32) { self.rawValue = rawValue }

        /// Divide the color by its alpha, which it was multiplied by.
        package static let dividesColor = Steps(rawValue: 1)
        /// Decode the color to light, which the matrix takes to the working
        /// space's, and encode that.
        package static let converts = Steps(rawValue: 2)
        /// Divide the light by alpha, which it was multiplied by.
        package static let dividesLight = Steps(rawValue: 4)
        /// SMPTE ST 2084 decodes it, not the curve.
        package static let perceptualQuantizer = Steps(rawValue: 8)
        /// ARIB STD-B67 does, and then its OOTF.
        package static let hybridLogGamma = Steps(rawValue: 16)
    }

    /// `g`, `a`, `b` and `c` of a parametric curve. For HLG, the first is by how
    /// much the system gamma exceeds one.
    package private(set) var curve = SIMD4<Float>()
    /// `d`, `e` and `f` of the curve, and the `Steps`.
    package private(set) var rest = SIMD4<Float>()
    /// A row for each channel of the working space's light, whose one is the
    /// reference white. The last components are what each channel of the
    /// client's light gives to its luminance.
    package private(set) var red = SIMD4<Float>(1, 0, 0, 0)
    package private(set) var green = SIMD4<Float>(0, 1, 0, 0)
    package private(set) var blue = SIMD4<Float>(0, 0, 1, 0)

    package var steps: Steps { Steps(rawValue: UInt32(rest.w)) }

    /// Takes colors as they are, for an image whose own reading differs.
    package static let asHeld = ColorDecoding()

    private init() {}

    /// Whether an image that holds `color` is not the working space's already.
    package static func isNeeded(for color: SurfaceColor, isOpaque: Bool) -> Bool {
        !color.space.isSRGB || !(isOpaque || color.alpha == .premultiplied)
    }

    /// Nil for an ICC profile, which is prepared before it is drawn from.
    package init?(_ color: SurfaceColor) {
        var steps: Steps =
            switch color.alpha {
            case .premultiplied: .dividesColor
            case .premultipliedLight: .dividesLight
            case .straight: []
            }
        guard !color.space.isSRGB || color.alpha == .premultipliedLight else {
            rest.w = Float(steps.rawValue)
            return
        }
        steps.insert(.converts)
        let toXYZ: Matrix3
        let transfer: SurfaceTransfer
        switch color.space {
        case .icc: return nil
        case .parametric(let primaries, let encoding):
            transfer = encoding
            toXYZ = ColorMath.toAdaptedXYZ(primaries)
        case .calibrated(let encoding, let matrix):
            guard matrix.count == 9 else { return nil }
            transfer = encoding
            toXYZ =
                ColorMath.bradford(from: ColorMath.profileWhite, to: ColorMath.xyz(.d65))
                * Matrix3(
                    rows: (0..<3).map { row in
                        SIMD3(
                            Double(matrix[row * 3]), Double(matrix[row * 3 + 1]),
                            Double(matrix[row * 3 + 2]))
                    })
        }
        var peak = 1.0
        switch transfer {
        case .curve(let curve):
            self.curve = SIMD4(curve.g, curve.a, curve.b, curve.c)
            rest = SIMD4(curve.d, curve.e, curve.f, 0)
        case .perceptualQuantizer(let white):
            steps.insert(.perceptualQuantizer)
            peak = 10_000 / Double(white)
        case .hybridLogGamma(let white, let brightest, let systemGamma):
            steps.insert(.hybridLogGamma)
            curve.x = systemGamma - 1
            peak = Double(brightest) / Double(white)
        }
        rest.w = Float(steps.rawValue)
        let rows = (Matrix3.scale(peak) * ColorMath.toXYZ(.sRGB).inverse * toXYZ).rows
        let luminance = SIMD3<Float>(toXYZ.rows[1])
        red = SIMD4(SIMD3<Float>(rows[0]), luminance.x)
        green = SIMD4(SIMD3<Float>(rows[1]), luminance.y)
        blue = SIMD4(SIMD3<Float>(rows[2]), luminance.z)
    }
}
