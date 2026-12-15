package import NucleusFramePlanning

package import NucleusRendering

extension OutputCursor {
    package var bounds: FrameCopyRegion {
        FrameCopyRegion(x: x, y: y, width: width, height: height)
    }
}

/// The previous accepted bounds survive a failed replacement. Capture
/// reads the clean accumulator and opts into its own cursor separately.
package struct CursorComposition: Sendable {
    package let image: OutputCursor?
    package let damage: [FrameCopyRegion]

    package init(previous: OutputCursor? = nil, image: OutputCursor? = nil) {
        self.image = image
        self.damage = previous == image ? [] : [previous?.bounds, image?.bounds].compactMap { $0 }
    }
}
