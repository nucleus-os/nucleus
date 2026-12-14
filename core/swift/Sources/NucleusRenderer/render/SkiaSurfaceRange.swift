internal import NucleusGraphics
import NucleusSkiaGraphiteBridge

extension ContentRange {
    var surfaceRange: nucleus.skia.SurfaceRange {
        switch self {
        case .standard: .standard
        case .extended: .extended
        }
    }
}
