import NucleusSkiaGraphiteBridge

/// The colors a frame draws, which decide the format of the surfaces that hold
/// it. Both ranges are in the extended sRGB working space.
package enum ContentRange: Sendable {
    /// Every color lies inside sRGB at SDR brightness: 8-bit storage holds the
    /// frame exactly.
    case standard
    /// Some color lies beyond sRGB, as a negative or above-one component: the
    /// frame needs half-float storage.
    case extended

    var surfaceRange: nucleus.skia.SurfaceRange {
        switch self {
        case .standard: .standard
        case .extended: .extended
        }
    }
}
