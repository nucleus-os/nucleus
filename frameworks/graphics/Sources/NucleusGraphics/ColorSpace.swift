import Swift

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#elseif canImport(WASILibc)
import WASILibc
#elseif os(Windows)
import CRT
#endif

/// The meaning of a color's components: the primaries and white point they
/// mix, and the transfer function that encodes them.
///
/// Nucleus works in ``extendedSRGB``: a ``Color`` given in any other space is
/// converted into it once, when it is made. A bounded space clamps the
/// components given in it to `0...1`; an extended space accepts values beyond
/// that range, which carry colors outside the sRGB gamut and brightness above
/// standard white.
public struct ColorSpace: Swift.Hashable, Swift.Sendable, Swift.CustomStringConvertible {
    fileprivate enum Primaries: Swift.Hashable, Swift.Sendable {
        case sRGB, displayP3, rec2020
    }

    fileprivate enum Transfer: Swift.Hashable, Swift.Sendable {
        case sRGB, linear, rec2020
    }

    private let primaries: Primaries
    private let transfer: Transfer
    /// Whether components given in this space are clamped to `0...1`.
    public let isBounded: Swift.Bool
    public let description: Swift.String

    private init(
        _ description: Swift.String, primaries: Primaries, transfer: Transfer,
        bounded: Swift.Bool
    ) {
        self.description = description
        self.primaries = primaries
        self.transfer = transfer
        self.isBounded = bounded
    }

    /// sRGB, the space of every untagged color and image, with components in
    /// `0...1`.
    public static let sRGB = ColorSpace(
        "sRGB", primaries: .sRGB, transfer: .sRGB, bounded: true)

    /// Display P3: the DCI-P3 primaries with a D65 white point and the sRGB
    /// transfer function, the space of Apple displays and most wide-gamut
    /// monitors, with components in `0...1`.
    public static let displayP3 = ColorSpace(
        "Display P3", primaries: .displayP3, transfer: .sRGB, bounded: true)

    /// sRGB extended sign-symmetrically beyond `0...1`: Nucleus's working
    /// space. Negative components and components above one carry colors
    /// outside the sRGB gamut; values above one also carry brightness above
    /// standard white.
    public static let extendedSRGB = ColorSpace(
        "extended sRGB", primaries: .sRGB, transfer: .sRGB, bounded: false)

    /// Extended sRGB with linear components: the sRGB primaries in linear
    /// light, unbounded.
    public static let extendedLinearSRGB = ColorSpace(
        "extended linear sRGB", primaries: .sRGB, transfer: .linear, bounded: false)

    /// ITU-R BT.2020: the Rec. 2020 primaries with a D65 white point and the
    /// BT.2020 transfer function, with components in `0...1`.
    public static let rec2020 = ColorSpace(
        "Rec. 2020", primaries: .rec2020, transfer: .rec2020, bounded: true)

    /// `components`, given in this space, in extended sRGB.
    func extendedSRGB(_ components: SIMD3<Swift.Double>) -> SIMD3<Swift.Double> {
        if primaries == .sRGB && transfer == .sRGB { return components }
        let linear = SIMD3(
            transfer.decode(components.x), transfer.decode(components.y),
            transfer.decode(components.z))
        let converted =
            primaries == .sRGB
            ? linear : Self.matrix(from: primaries, to: .sRGB).applied(to: linear)
        return SIMD3(
            Transfer.sRGB.encode(converted.x), Transfer.sRGB.encode(converted.y),
            Transfer.sRGB.encode(converted.z))
    }

    /// `components`, given in extended sRGB, in this space, unclamped.
    func components(fromExtendedSRGB components: SIMD3<Swift.Double>) -> SIMD3<Swift.Double> {
        if primaries == .sRGB && transfer == .sRGB { return components }
        let linear = SIMD3(
            Transfer.sRGB.decode(components.x), Transfer.sRGB.decode(components.y),
            Transfer.sRGB.decode(components.z))
        let converted =
            primaries == .sRGB
            ? linear : Self.matrix(from: .sRGB, to: primaries).applied(to: linear)
        return SIMD3(
            transfer.encode(converted.x), transfer.encode(converted.y),
            transfer.encode(converted.z))
    }

    // MARK: Primaries

    /// The CIE 1931 xy chromaticities of each primary. Every space here shares
    /// the D65 white point, so converting between them needs no chromatic
    /// adaptation.
    private static func chromaticities(_ primaries: Primaries) -> [(Swift.Double, Swift.Double)] {
        switch primaries {
        case .sRGB: [(0.640, 0.330), (0.300, 0.600), (0.150, 0.060)]
        case .displayP3: [(0.680, 0.320), (0.265, 0.690), (0.150, 0.060)]
        case .rec2020: [(0.708, 0.292), (0.170, 0.797), (0.131, 0.046)]
        }
    }

    private static let whitePoint = (x: 0.3127, y: 0.3290)

    /// The matrix from linear `primaries` to CIE XYZ, scaled so that equal
    /// components are the white point at luminance one.
    private static func toXYZ(_ primaries: Primaries) -> Matrix3 {
        let xyz = chromaticities(primaries).map { x, y in SIMD3(x / y, 1, (1 - x - y) / y) }
        let unscaled = Matrix3(columns: (xyz[0], xyz[1], xyz[2]))
        let white = SIMD3(
            whitePoint.x / whitePoint.y, 1, (1 - whitePoint.x - whitePoint.y) / whitePoint.y)
        let scale = unscaled.inverse.applied(to: white)
        return Matrix3(columns: (xyz[0] * scale.x, xyz[1] * scale.y, xyz[2] * scale.z))
    }

    private static func matrix(from source: Primaries, to destination: Primaries) -> Matrix3 {
        toXYZ(destination).inverse * toXYZ(source)
    }
}

extension ColorSpace.Transfer {
    /// The linear value an encoded component stands for, extended
    /// sign-symmetrically below zero.
    fileprivate func decode(_ encoded: Swift.Double) -> Swift.Double {
        let magnitude = Swift.abs(encoded)
        let linear: Swift.Double
        switch self {
        case .linear:
            return encoded
        case .sRGB:
            linear =
                magnitude <= 0.04045
                ? magnitude / 12.92 : pow((magnitude + 0.055) / 1.055, 2.4)
        case .rec2020:
            let alpha = 1.09929682680944
            let beta = 0.018053968510807
            linear =
                magnitude < 4.5 * beta
                ? magnitude / 4.5 : pow((magnitude + alpha - 1) / alpha, 1 / 0.45)
        }
        return encoded < 0 ? -linear : linear
    }

    /// The encoded component for a linear value, extended sign-symmetrically
    /// below zero.
    fileprivate func encode(_ linear: Swift.Double) -> Swift.Double {
        let magnitude = Swift.abs(linear)
        let encoded: Swift.Double
        switch self {
        case .linear:
            return linear
        case .sRGB:
            encoded =
                magnitude <= 0.0031308
                ? magnitude * 12.92 : 1.055 * pow(magnitude, 1 / 2.4) - 0.055
        case .rec2020:
            let alpha = 1.09929682680944
            let beta = 0.018053968510807
            encoded =
                magnitude < beta ? magnitude * 4.5 : alpha * pow(magnitude, 0.45) - (alpha - 1)
        }
        return linear < 0 ? -encoded : encoded
    }
}

/// A 3×3 matrix of doubles, stored by column.
private struct Matrix3 {
    var columns: (SIMD3<Swift.Double>, SIMD3<Swift.Double>, SIMD3<Swift.Double>)

    func applied(to vector: SIMD3<Swift.Double>) -> SIMD3<Swift.Double> {
        columns.0 * vector.x + columns.1 * vector.y + columns.2 * vector.z
    }

    static func * (lhs: Matrix3, rhs: Matrix3) -> Matrix3 {
        Matrix3(
            columns: (
                lhs.applied(to: rhs.columns.0), lhs.applied(to: rhs.columns.1),
                lhs.applied(to: rhs.columns.2)
            ))
    }

    var inverse: Matrix3 {
        let (a, b, c) = columns
        let rows = (cross(b, c), cross(c, a), cross(a, b))
        let determinant = dot(a, rows.0)
        // The transpose of the cofactor rows, divided by the determinant.
        let r0 = rows.0 / determinant
        let r1 = rows.1 / determinant
        let r2 = rows.2 / determinant
        return Matrix3(
            columns: (SIMD3(r0.x, r1.x, r2.x), SIMD3(r0.y, r1.y, r2.y), SIMD3(r0.z, r1.z, r2.z)))
    }

    private func cross(_ u: SIMD3<Swift.Double>, _ v: SIMD3<Swift.Double>) -> SIMD3<Swift.Double> {
        SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
    }

    private func dot(_ u: SIMD3<Swift.Double>, _ v: SIMD3<Swift.Double>) -> Swift.Double {
        (u * v).sum()
    }
}

extension ParametricCurve {
    /// The linear value `encoded` decodes to, mirrored through the origin.
    package func decode(_ encoded: Float) -> Float {
        let magnitude = abs(encoded)
        let linear =
            magnitude < d
            ? c * magnitude + f
            : Float(pow(Double(max(a * magnitude + b, 0)), Double(g))) + e
        return encoded < 0 ? -linear : linear
    }

    /// The same curve with its decoded values multiplied by `k`.
    package func scaled(by k: Float) -> ParametricCurve {
        guard k != 1 else { return self }
        let root = Float(pow(Double(k), 1 / Double(g)))
        return ParametricCurve(g: g, a: a * root, b: b * root, c: c * k, d: d, e: e * k, f: f * k)
    }
}
