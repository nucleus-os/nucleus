import Foundation
import NucleusSkiaGraphiteBridge

/// How a client surface's pixel values decode to color: the image
/// description an application declares for its buffers, reduced to what the
/// renderer converts from. The working space's linear one is the
/// description's reference white, so content anchors to SDR white whatever
/// its encoding. A surface without one is `sRGB`.
package enum SurfaceColorSpace: Sendable, Hashable {
    /// Primaries with their white point, and a transfer function.
    case parametric(primaries: DisplayPrimaries, transfer: SurfaceTransfer)
    /// A three-channel RGB ICC profile, its bytes as the client gave them.
    case icc([UInt8])

    /// The working space: what an untagged surface is.
    package static let sRGB = SurfaceColorSpace.parametric(
        primaries: .sRGB, transfer: .curve(.sRGB))

    /// Whether a surface in this space needs no conversion: its values are
    /// the working space's.
    package var isSRGB: Bool { self == .sRGB }

    /// Whether the renderer can convert from this space.
    package var isConvertible: Bool { skiaColorSpace() != nil }

    /// The Skia color space the renderer samples a buffer in this space
    /// with; nil when Skia cannot convert from it.
    package func skiaColorSpace() -> nucleus.skia.ColorSpace? {
        let space: nucleus.skia.ColorSpace
        switch self {
        case .parametric(let primaries, let transfer):
            let xy: [Float] = [
                primaries.red.x, primaries.red.y, primaries.green.x, primaries.green.y,
                primaries.blue.x, primaries.blue.y, primaries.white.x, primaries.white.y,
            ].map(Float.init)
            let (kind, parameters) = transfer.skiaParameters
            space = nucleus.skia.makeColorSpace(kind, parameters.span, xy.span)
        case .icc(let bytes):
            space = nucleus.skia.makeColorSpaceFromICC(bytes.span)
        }
        return space.isValid() ? space : nil
    }
}

/// How a surface's encoded values decode to linear light, the reference
/// white decoding to one.
package enum SurfaceTransfer: Sendable, Hashable {
    /// A parametric curve.
    case curve(ParametricCurve)
    /// SMPTE ST 2084, linear one at `referenceWhite` cd/m².
    case perceptualQuantizer(referenceWhite: Float)
    /// ARIB STD-B67 on a display of `peak` cd/m², linear one at
    /// `referenceWhite` cd/m², with the OOTF's `systemGamma`.
    case hybridLogGamma(referenceWhite: Float, peak: Float, systemGamma: Float)

    var skiaParameters: (nucleus.skia.TransferKind, [Float]) {
        switch self {
        case .curve(let curve):
            (.parametric, [curve.g, curve.a, curve.b, curve.c, curve.d, curve.e, curve.f])
        case .perceptualQuantizer(let referenceWhite):
            (.perceptualQuantizer, [referenceWhite])
        case .hybridLogGamma(let referenceWhite, let peak, let systemGamma):
            (.hybridLogGamma, [referenceWhite, peak, systemGamma])
        }
    }
}

/// The skcms parametric curve: `(a·x + b)^g + e` from `d` up and `c·x + f`
/// below, mirrored through the origin for negative values.
package struct ParametricCurve: Sendable, Hashable {
    package var g: Float
    package var a: Float
    package var b: Float
    package var c: Float
    package var d: Float
    package var e: Float
    package var f: Float

    package init(
        g: Float, a: Float, b: Float = 0, c: Float = 0, d: Float = 0, e: Float = 0, f: Float = 0
    ) {
        self.g = g
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.e = e
        self.f = f
    }

    /// The IEC 61966-2-1 sRGB curve.
    package static let sRGB = ParametricCurve(
        g: 2.4, a: 1 / 1.055, b: 0.055 / 1.055, c: 1 / 12.92, d: 0.04045)
    /// Linear light.
    package static let linear = ParametricCurve(g: 1, a: 1)

    /// A pure power law.
    package static func power(_ exponent: Float) -> ParametricCurve {
        ParametricCurve(g: exponent, a: 1)
    }

    /// The inverse of an OETF `V = α·L^p − (α − 1)` above `β`, `V = slope·L`
    /// below: ITU-R BT.709's, SMPTE ST 240's.
    package static func inverseCameraCurve(
        alpha: Float, power: Float, slope: Float, beta: Float
    ) -> ParametricCurve {
        ParametricCurve(
            g: 1 / power, a: 1 / alpha, b: (alpha - 1) / alpha, c: 1 / slope, d: slope * beta)
    }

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

extension OutputColorState {
    /// The space whose values this output shows as they are: what a client
    /// buffer must be in to go to its screen without conversion, and the
    /// image description the output advertises. The final pass maps the
    /// working space's one to an SDR output's signal one.
    package var encoding: SurfaceColorSpace {
        if let iccProfile { return .icc(iccProfile) }
        let transfer: SurfaceTransfer
        switch self.transfer {
        case .sRGB: transfer = .curve(.sRGB)
        case .gamma(let exponent): transfer = .curve(.power(Float(exponent)))
        case .perceptualQuantizer:
            transfer = .perceptualQuantizer(referenceWhite: Float(luminance.referenceWhite))
        case .hybridLogGamma:
            transfer = .hybridLogGamma(
                referenceWhite: Float(luminance.referenceWhite), peak: 1000, systemGamma: 1.2)
        case .toneCurves:
            // Tone curves only come from a profile, which `iccProfile` holds.
            transfer = .curve(.sRGB)
        }
        return .parametric(primaries: primaries, transfer: transfer)
    }
}
