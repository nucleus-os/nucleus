/// A cursor's picture, with its size and hot spot in points. Every display
/// shows it at that size, whatever its scale and the picture's own density.
package struct CursorImage: Sendable {
    /// Premultiplied ARGB8888, rows packed.
    package let pixels: [UInt8]
    package let width: UInt32
    package let height: UInt32
    package let pointWidth: Double
    package let pointHeight: Double
    package let hotSpotX: Double
    package let hotSpotY: Double

    package init(
        pixels: [UInt8], width: UInt32, height: UInt32, pointWidth: Double, pointHeight: Double,
        hotSpotX: Double, hotSpotY: Double
    ) {
        self.pixels = pixels
        self.width = width
        self.height = height
        self.pointWidth = pointWidth
        self.pointHeight = pointHeight
        self.hotSpotX = hotSpotX
        self.hotSpotY = hotSpotY
    }

    /// A picture drawn for a display of `scale`, its hot spot in its own pixels.
    package init(
        pixels: [UInt8], width: UInt32, height: UInt32, hotPixelX: UInt32, hotPixelY: UInt32,
        scale: Double
    ) {
        self.init(
            pixels: pixels, width: width, height: height, pointWidth: Double(width) / scale,
            pointHeight: Double(height) / scale, hotSpotX: Double(hotPixelX) / scale,
            hotSpotY: Double(hotPixelY) / scale)
    }

    /// Its pixels per point.
    var density: Double { pointWidth > 0 ? Double(width) / pointWidth : 1 }

    /// The picture for a display of `scale`. One within an eighth of the size
    /// it should show at stays as it was drawn: a sharp cursor a pixel or two
    /// off is better than a blurred one. The hot spot is the pixel its tip
    /// covers most.
    func drawn(at scale: Double) -> DrawnCursor {
        let columns = pointWidth > 0 ? pointWidth * scale / Double(width) : 1
        let rows = pointHeight > 0 ? pointHeight * scale / Double(height) : 1
        let kept = abs(columns - 1) <= 0.125 && abs(rows - 1) <= 0.125
        let across = kept ? Int(width) : max(1, Int((Double(width) * columns).rounded()))
        let down = kept ? Int(height) : max(1, Int((Double(height) * rows).rounded()))
        return DrawnCursor(
            pixels: kept ? pixels : resampled(width: across, height: down),
            width: across, height: down,
            hotX: (hotSpotX * Double(across) / max(pointWidth, 1e-9)).rounded(),
            hotY: (hotSpotY * Double(down) / max(pointHeight, 1e-9)).rounded())
    }

    /// The pixel that holds `position`, which division by a scale can leave
    /// just short of a whole one.
    static func pixel(at position: Double) -> Double { (position + 1e-6).rounded(.down) }

    private func resampled(width across: Int, height down: Int) -> [UInt8] {
        let (width, height) = (Int(width), Int(height))
        guard pixels.count >= width * height * 4 else { return pixels }
        let columns = Self.weights(from: width, to: across)
        let rows = Self.weights(from: height, to: down)
        var stretched = [Float](repeating: 0, count: across * height * 4)
        for y in 0..<height {
            for x in 0..<across {
                for (source, weight) in columns[x] {
                    for channel in 0..<4 {
                        stretched[(y * across + x) * 4 + channel] +=
                            weight * Float(pixels[(y * width + source) * 4 + channel])
                    }
                }
            }
        }
        var result = [UInt8](repeating: 0, count: across * down * 4)
        for y in 0..<down {
            for index in 0..<across * 4 {
                var sum: Float = 0
                for (source, weight) in rows[y] {
                    sum += weight * stretched[source * across * 4 + index]
                }
                result[y * across * 4 + index] = UInt8(min(255, max(0, sum.rounded())))
            }
        }
        return result
    }

    /// What each of `target` pixels takes from `source` pixels, through a
    /// linear filter as wide as the larger of the two pixels.
    private static func weights(from source: Int, to target: Int) -> [[(Int, Float)]] {
        let step = Double(source) / Double(target)
        let reach = max(1, step)
        return (0..<target).map { index in
            let center = (Double(index) + 0.5) * step - 0.5
            let first = max(0, Int((center - reach).rounded(.up)))
            let last = min(source - 1, Int((center + reach).rounded(.down)))
            let parts = (first...max(first, last)).map {
                ($0, max(0, 1 - abs(Double($0) - center) / reach))
            }
            let total = parts.reduce(0) { $0 + $1.1 }
            return parts.map { ($0.0, Float($0.1 / total)) }
        }
    }
}

/// A cursor's picture at one display's scale, in that display's pixels.
struct DrawnCursor {
    let pixels: [UInt8]
    let width: Int
    let height: Int
    let hotX: Double
    let hotY: Double
    var generation: UInt64 = 0
}

/// The cursor every display shows, and its picture at each display's scale.
@MainActor
package final class CursorServer {
    /// The cursor's pictures, one for each scale its source drew it for.
    /// None hides the cursor.
    private var images: [CursorImage] = []
    /// `images` as displays show them, by display scale.
    private var drawn: [Double: DrawnCursor] = [:]
    /// Bumps on every picture a display has not shown before. Each picture has
    /// its own, so a cursor plane uploads one only once.
    package private(set) var generation: UInt64 = 0
    /// The theme name of the current cursor, or nil when it is a client's or
    /// hidden. The theme path skips a name already applied.
    package private(set) var themeName: String?

    package init() {}

    /// The first picture, as its source drew it.
    package var image: CursorImage? { images.first }
    package var pixels: [UInt8] { image?.pixels ?? [] }

    /// Replace the cursor with a client's picture.
    package func setImage(_ image: CursorImage) { replace([image], name: nil) }

    /// Show the theme's cursor `name`, which it drew as `images`.
    package func applyTheme(name: String, images: [CursorImage]) { replace(images, name: name) }

    package func hide() { replace([], name: nil) }
    package func reset() { hide() }

    private func replace(_ images: [CursorImage], name: String?) {
        self.images = images
        drawn.removeAll(keepingCapacity: true)
        themeName = name
        generation &+= 1
    }

    /// The cursor for a display of `scale`, from the picture nearest to it.
    func picture(at scale: Double) -> DrawnCursor? {
        if let made = drawn[scale] { return made }
        guard
            let image = images.min(by: { abs($0.density - scale) < abs($1.density - scale) }),
            image.width > 0, image.height > 0,
            Int(image.width) * Int(image.height) <= image.pixels.count / 4
        else { return nil }
        var picture = image.drawn(at: scale)
        if !drawn.isEmpty { generation &+= 1 }
        picture.generation = generation
        drawn[scale] = picture
        return picture
    }
}
