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
    /// A prepared RGB profile: its transfer function, and the nine entries of
    /// the row-major matrix from its linear values to CIE XYZ at D50.
    case calibrated(transfer: SurfaceTransfer, toXYZ: [Float])

    /// The working space: what an untagged surface is.
    package static let sRGB = SurfaceColorSpace.parametric(
        primaries: .sRGB, transfer: .curve(.sRGB))

    /// Whether a surface in this space needs no conversion: its values are
    /// the working space's.
    package var isSRGB: Bool { self == .sRGB }
}

/// The colors a client declares its surface's buffers hold.
package struct SurfaceColor: Sendable, Hashable {
    package var space: SurfaceColorSpace
    /// The content's brightest component over the reference white, as its
    /// client declared it; nil when it declared none.
    package var peak: Float?
    package var alpha: SurfaceAlpha

    package init(
        space: SurfaceColorSpace, peak: Float? = nil, alpha: SurfaceAlpha = .premultiplied
    ) {
        self.space = space
        self.peak = peak
        self.alpha = alpha
    }

    package static let sRGB = SurfaceColor(space: .sRGB)
}

/// What a translucent buffer's color channels hold.
package enum SurfaceAlpha: Sendable, Hashable, CaseIterable {
    /// The encoded color times alpha, as the working space holds it.
    case premultiplied
    /// The encoding of linear light times alpha.
    case premultipliedLight
    /// The color alone.
    case straight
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
