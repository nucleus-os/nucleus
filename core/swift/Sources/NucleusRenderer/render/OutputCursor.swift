package import NucleusFramePlanning

/// Authorized pointer image at one output's pixel position. Capture,
/// composition and plane upload use the same premultiplied BGRA source.
package struct OutputCursor: Equatable, Sendable {
    package let pixels: [UInt8]
    package let width: Int32
    package let height: Int32
    package let x: Int32
    package let y: Int32
    package let generation: UInt64

    package init(
        pixels: [UInt8], width: Int32, height: Int32, x: Int32, y: Int32, generation: UInt64
    ) {
        self.pixels = pixels
        self.width = width
        self.height = height
        self.x = x
        self.y = y
        self.generation = generation
    }

    package var overlay: CaptureOverlay {
        var rgba = pixels
        for i in stride(from: 0, to: rgba.count - 3, by: 4) { rgba.swapAt(i, i + 2) }
        return CaptureOverlay(rgbaPixels: rgba, width: width, height: height, x: x, y: y)
    }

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
