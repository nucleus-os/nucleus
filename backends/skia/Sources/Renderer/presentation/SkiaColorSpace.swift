package import NucleusGraphics
import SkiaGraphiteBridge

extension SurfaceColorSpace {
    /// Resolve client ICC bytes once on the parsing worker. Only the small
    /// numeric transform survives in a surface or render snapshot.
    package func preparedForRendering() -> SurfaceColorSpace? {
        guard let color = skiaColorSpace() else { return nil }
        guard case .icc = self else { return self }
        var values = [Float](repeating: 0, count: 16)
        var destination = values.mutableSpan
        guard color.copyCalibration(&destination), values.allSatisfy({ $0.isFinite }) else {
            return nil
        }
        let result = SurfaceColorSpace.calibratedRGB(values)
        return result.isConvertible ? result : nil
    }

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
        case .calibratedRGB(let values):
            space = nucleus.skia.makeCalibratedRGB(values.span)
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
