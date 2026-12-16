package import NucleusGraphics
import Foundation

/// A client buffer's conversion to an output's signal in the three stages a
/// display plane's color pipeline can take: decode the buffer's transfer
/// function, one matrix from its linear values to the display's, and encode
/// each channel for the display, the gamma ramp included.
///
/// It is the final pass's conversion of that buffer composed alone, and
/// exists only where the matrix maps every buffer color into the display's
/// unit cube: no component comes out above one, so none needs the headroom
/// fit, which scales a color by its largest component, and none below zero,
/// which the shader clips and a plane need not.
package struct PlaneColorConversion: Sendable, Hashable {
    /// The buffer's decoding to linear light.
    package let decoding: Decoding
    /// Row-major, from the buffer's linear values to the display's.
    package let matrix: [Double]
    /// The display's encoding, as the final pass computes it.
    let finalPass: FinalPassParameters
    /// The client's linear values to linear sRGB: how the renderer brings the
    /// buffer into the working space.
    private let toWorkingSpace: Matrix3

    /// How a buffer's values decode to linear light.
    package enum Decoding: Sendable, Hashable {
        /// The IEC 61966-2-1 sRGB curve.
        case sRGB
        /// Another parametric curve.
        case curve(ParametricCurve)
    }

    /// How the display's values encode, where a plane's curve can do it alone.
    package enum NamedEncoding: Sendable, Hashable {
        case sRGB
    }

    /// The conversion of a buffer in `space` to the output `pipeline`
    /// converts for, or nil when a plane cannot take it: the buffer is an ICC
    /// profile or not a parametric curve, decodes past one, or comes out of
    /// the display's unit cube; or the output has a LUT profile.
    package init?(from space: SurfaceColorSpace, to pipeline: OutputColorPipeline) {
        guard case .parametric(let primaries, .curve(let curve)) = space,
            curve.decode(1) <= 1 + 1e-6
        else { return nil }
        let finalPass = FinalPassParameters(pipeline)
        if case .cube = finalPass.encoding { return nil }
        let toWorkingSpace =
            ColorMath.toXYZ(.sRGB).inverse
            * ColorMath.bradford(from: primaries.white, to: Chromaticity.d65)
            * ColorMath.toXYZ(primaries)
        let display = Matrix3(
            rows: (0..<3).map { row in
                SIMD3(
                    Double(finalPass.matrix[row * 3]), Double(finalPass.matrix[row * 3 + 1]),
                    Double(finalPass.matrix[row * 3 + 2]))
            })
        // Every buffer color stays in the unit cube: no entry is negative,
        // and no row sums past one. An entry within rounding of zero is zero.
        let tolerance = 1e-4
        let rows = (display * toWorkingSpace).rows
        guard
            rows.allSatisfy({ row in
                min(row.x, row.y, row.z) >= -tolerance && row.sum() <= 1 + tolerance
            })
        else { return nil }
        let matrix = rows.map { row in
            SIMD3(max(row.x, 0), max(row.y, 0), max(row.z, 0))
        }
        self.decoding = curve == .sRGB ? .sRGB : .curve(curve)
        self.matrix = matrix.flatMap { [$0.x, $0.y, $0.z] }
        self.finalPass = finalPass
        self.toWorkingSpace = toWorkingSpace
    }

    /// The display's encoding when a plane's named curve does it exactly:
    /// the sRGB curve with no gamma ramp.
    package var namedEncoding: NamedEncoding? {
        finalPass.encoding == .sRGB && finalPass.ramp == nil ? .sRGB : nil
    }

    /// The linear value of one encoded component.
    package func decode(_ value: Double) -> Double {
        switch decoding {
        case .sRGB: Double(ColorMath.decodeSRGB(Float(value)))
        case .curve(let curve): Double(curve.decode(Float(value)))
        }
    }

    /// The signal value of one display-linear component, in `0...1`.
    package func encode(_ value: Double, channel: Int) -> Double {
        Double(finalPass.encode(Float(max(value, 0)), channel: channel))
    }

    /// The conversion of one buffer color by its stages.
    package func evaluate(_ color: SIMD3<Double>) -> SIMD3<Double> {
        let linear = SIMD3(decode(color.x), decode(color.y), decode(color.z))
        let converted = SIMD3(
            matrix[0] * linear.x + matrix[1] * linear.y + matrix[2] * linear.z,
            matrix[3] * linear.x + matrix[4] * linear.y + matrix[5] * linear.z,
            matrix[6] * linear.x + matrix[7] * linear.y + matrix[8] * linear.z)
        return SIMD3(
            encode(converted.x, channel: 0), encode(converted.y, channel: 1),
            encode(converted.z, channel: 2))
    }

    /// What composing the buffer alone writes, but for dithering: the
    /// renderer's conversion into the working space, then the final pass.
    package func composed(_ color: SIMD3<Double>) -> SIMD3<Double> {
        let linear = SIMD3(decode(color.x), decode(color.y), decode(color.z))
        let working = toWorkingSpace.applied(to: linear)
        // The working space is extended sRGB, its curve mirrored through the
        // origin.
        func encode(_ value: Double) -> Float {
            let magnitude = ColorMath.encodeSRGB(Float(abs(value)))
            return value < 0 ? -magnitude : magnitude
        }
        let encoded = SIMD3<Float>(encode(working.x), encode(working.y), encode(working.z))
        let result = finalPass.evaluate(encoded)
        return SIMD3(Double(result.x), Double(result.y), Double(result.z))
    }
}
