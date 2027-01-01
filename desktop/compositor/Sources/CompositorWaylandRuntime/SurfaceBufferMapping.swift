import BitmeadowGraphics
import BitmeadowWindowing

/// How a surface shows its buffer: turned upright, then divided by its scale,
/// then cropped to its viewport's source.
struct SurfaceBufferMapping: Equatable {
    var pixels: BufferPixelSize
    var scale: Int32
    var transform: BufferTransform
    /// In surface coordinates before the viewport sizes it.
    var viewportSource: WlFRect?
    /// How many of the client's own units make one point: more than one for
    /// the X server, which counts in X pixels.
    var clientScale = 1.0

    private var pointScale: Double { Double(max(1, scale)) }

    /// The whole picture, upright, in buffer pixels.
    private var upright: WlFRect {
        WlFRect(
            x: 0, y: 0, width: Double(transform.swapsAxes ? pixels.height : pixels.width),
            height: Double(transform.swapsAxes ? pixels.width : pixels.height))
    }

    /// The part of the upright picture the surface shows, in buffer pixels.
    var shownUpright: WlFRect {
        guard let source = viewportSource else { return upright }
        return WlFRect(
            x: source.x * pointScale, y: source.y * pointScale,
            width: source.width * pointScale, height: source.height * pointScale)
    }

    /// The same part where the buffer stores it.
    var shown: WlFRect {
        transform.apply(to: shownUpright, width: upright.width, height: upright.height)
    }

    /// Whether the surface shows its buffer other than whole and upright.
    /// Sizing the surface through its viewport does not count.
    var remapsBuffer: Bool { transform != .none || shownUpright != upright }

    /// Where `rect` of the buffer lies in the upright picture.
    func uprightRect(ofStored rect: WlFRect) -> WlFRect {
        transform.inverse.apply(
            to: rect, width: Double(pixels.width), height: Double(pixels.height))
    }

    /// The surface's size in points, with `destination` what its viewport
    /// asks for.
    func logicalSize(destination: WlSize?) -> SurfaceLogicalSize {
        let shown = shownUpright
        let size =
            destination?.surfaceLogicalSize
            ?? SurfaceLogicalSize(
                width: shown.width / pointScale, height: shown.height / pointScale)
        return SurfaceLogicalSize(
            width: size.width / clientScale, height: size.height / clientScale)
    }

    /// What the surface shows of the buffer's four-byte `pixels`, upright.
    func uprightPixels(
        _ stored: [UInt8]
    ) -> (pixels: [UInt8], width: UInt32, height: UInt32) {
        let whole = (stored, pixels.width, pixels.height)
        let left = Int(max(0, shownUpright.x.rounded(.down)))
        let top = Int(max(0, shownUpright.y.rounded(.down)))
        let right = Int(
            min(upright.width, (shownUpright.x + shownUpright.width).rounded(.up)))
        let bottom = Int(
            min(upright.height, (shownUpright.y + shownUpright.height).rounded(.up)))
        guard remapsBuffer, right > left, bottom > top,
            stored.count >= Int(pixels.width) * Int(pixels.height) * 4
        else { return whole }
        var result: [UInt8] = []
        result.reserveCapacity((right - left) * (bottom - top) * 4)
        for y in top..<bottom {
            for x in left..<right {
                // The pixel's center, which lands on a pixel's center.
                let from = transform.apply(
                    x: Double(x) + 0.5, y: Double(y) + 0.5, width: upright.width,
                    height: upright.height)
                let offset = (Int(from.y) * Int(pixels.width) + Int(from.x)) * 4
                result.append(contentsOf: stored[offset..<offset + 4])
            }
        }
        return (result, UInt32(right - left), UInt32(bottom - top))
    }
}
