internal import NucleusGraphics
import NucleusSkiaGraphiteBridge

extension SurfaceColorSpace {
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

extension SurfaceTransfer {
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
