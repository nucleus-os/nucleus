package import BitmeadowGraphics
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
        let transfer: SurfaceTransfer
        switch color.transferKind() {
        case .parametric:
            transfer = .curve(
                ParametricCurve(
                    g: values[0], a: values[1], b: values[2], c: values[3], d: values[4],
                    e: values[5], f: values[6]))
        case .perceptualQuantizer: transfer = .perceptualQuantizer(referenceWhite: values[0])
        case .hybridLogGamma:
            transfer = .hybridLogGamma(
                referenceWhite: values[0], peak: values[1], systemGamma: values[2])
        default: return nil
        }
        let result = SurfaceColorSpace.calibrated(
            transfer: transfer, toXYZ: Array(values.dropFirst(7)))
        return result.isConvertible ? result : nil
    }

    /// Whether the renderer can convert from this space.
    package var isConvertible: Bool { skiaColorSpace() != nil }

    /// The Skia color space the renderer samples a buffer in this space
    /// with; nil when Skia cannot convert from it.
    package func skiaColorSpace() -> bitmeadow.skia.ColorSpace? {
        let space: bitmeadow.skia.ColorSpace
        switch self {
        case .parametric(let primaries, let transfer):
            let xy: [Float] = [
                primaries.red.x, primaries.red.y, primaries.green.x, primaries.green.y,
                primaries.blue.x, primaries.blue.y, primaries.white.x, primaries.white.y,
            ].map(Float.init)
            let (kind, parameters) = transfer.skiaParameters
            space = bitmeadow.skia.makeColorSpace(kind, parameters.span, xy.span)
        case .calibrated(let transfer, let matrix):
            let (kind, parameters) = transfer.skiaParameters
            space = bitmeadow.skia.makeCalibratedColorSpace(kind, parameters.span, matrix.span)
        case .icc(let bytes):
            space = bitmeadow.skia.makeColorSpaceFromICC(bytes.span)
        }
        return space.isValid() ? space : nil
    }
}

extension SurfaceTransfer {
    var skiaParameters: (bitmeadow.skia.TransferKind, [Float]) {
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
