#if os(Linux)
import CompositorServer
import Renderer
import Testing

/// Pixel bounds in an output capture.
struct ContentBox {
    var x, y, width, height: Double

    func union(_ other: ContentBox) -> ContentBox {
        let left = min(x, other.x), top = min(y, other.y)
        let right = max(x + width, other.x + other.width)
        let bottom = max(y + height, other.y + other.height)
        return ContentBox(x: left, y: top, width: right - left, height: bottom - top)
    }
}

/// A window's content rect as one refresh showed it: where its presented
/// frame puts the content, where the capture shows content pixels, and how
/// many content pixels fall outside the rect.
struct ShownFrame: CustomStringConvertible {
    var x, y, width, height: Double
    /// When the refresh presented, from the start of the path.
    var at: UInt64 = 0
    var content: ContentBox?
    /// Where the capture shows a feature the client draws along the bottom
    /// edge of its buffer, when the test asks.
    var marker: ContentBox?
    var stray = 0

    init(x: Double, y: Double, width: Double, height: Double) {
        (self.x, self.y, self.width, self.height) = (x, y, width, height)
    }

    var description: String {
        let rect = "\(Int(x)),\(Int(y)) \(Int(width))x\(Int(height))"
        let shows = content.map {
            "\(Int($0.x)),\(Int($0.y)) \(Int($0.width))x\(Int($0.height))"
        }
        let marked = marker.map {
            " marker \(Int($0.x)),\(Int($0.y)) \(Int($0.width))x\(Int($0.height))"
        }
        return
            "\(at / 1_000_000)ms frame \(rect) content \(shows ?? "none")\(marked ?? "") stray \(stray)"
    }

    /// Whether the marker spans the content rect's bottom edge: the client's
    /// whole buffer, bottom edge included, fills the rect, scaled with it
    /// rather than cropped by it.
    var markerSpansBottomEdge: Bool {
        guard let marker else { return false }
        return abs(marker.x - x) <= 3 && abs(marker.width - width) <= 4
            && abs(marker.y + marker.height - (y + height)) <= 3
    }

    /// Whether the marker, in a frame that shows one, spans the bottom edge.
    /// A crossfade between two buffers drawn at different scales blends
    /// their markers into neither color for a few refreshes; a buffer
    /// cropped or drawn at its own size shows its marker away from the edge.
    /// A marker narrower than half the rect is a fleck of that blend, not the
    /// feature.
    var markerAtBottomEdgeWhereShown: Bool {
        guard let marker, marker.width >= width / 2 else { return true }
        return markerSpansBottomEdge
    }

    /// Whether the capture's content fills the content rect, within the
    /// rounded, filtered edge, with nothing outside it.
    var contentFillsRect: Bool { contentFillsRect(exceptBottom: 0) }

    /// Whether the content fills the rect down to a band along its bottom
    /// edge at most `band` tall, with nothing outside the rect: the band a
    /// crossfade blends the client's bottom-edge feature in.
    func contentFillsRect(exceptBottom band: Double) -> Bool {
        guard let content else { return false }
        let missing = y + height - (content.y + content.height)
        return abs(content.x - x) <= 3 && abs(content.y - y) <= 3
            && abs(content.width - width) <= 4 && missing >= -4 && missing <= band + 4
            && stray == 0
    }
}

private struct PixelBounds {
    var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1

    mutating func include(_ first: Int, _ last: Int, _ y: Int) {
        minX = min(minX, first)
        minY = min(minY, y)
        maxX = max(maxX, last)
        maxY = max(maxY, y)
    }

    var box: ContentBox? {
        guard maxX >= 0 else { return nil }
        return ContentBox(
            x: Double(minX), y: Double(minY), width: Double(maxX - minX + 1),
            height: Double(maxY - minY + 1))
    }
}

/// Scan the whole output once. Both predicates read only BGR, so a run of
/// equal colors on one row needs just one classification. Count each match
/// outside the two-pixel allowance, even if both predicates accept it.
func contentPixels(
    _ capture: RenderCorePixelCapture, within rect: ShownFrame,
    isContent: (UInt8, UInt8, UInt8) -> Bool,
    isMarker: (UInt8, UInt8, UInt8) -> Bool = { _, _, _ in false }
) -> (content: ContentBox?, marker: ContentBox?, stray: Int) {
    var content = PixelBounds(), marker = PixelBounds(), stray = 0
    let left = Int((rect.x - 2).rounded(.down)), top = Int((rect.y - 2).rounded(.down))
    let right = Int((rect.x + rect.width + 2).rounded(.up))
    let bottom = Int((rect.y + rect.height + 2).rounded(.up))
    let width = capture.width
    let pixels = capture.pixels
    for y in 0..<capture.height {
        var x = 0
        while x < width {
            let first = x
            var offset = (y * width + x) * 4
            let b = pixels[offset], g = pixels[offset + 1], r = pixels[offset + 2]
            repeat {
                x += 1
                offset += 4
            } while x < width && pixels[offset] == b && pixels[offset + 1] == g
                && pixels[offset + 2] == r
            let body = isContent(b, g, r), mark = isMarker(b, g, r)
            guard body || mark else { continue }
            if body { content.include(first, x - 1, y) }
            if mark { marker.include(first, x - 1, y) }
            let inside =
                y < top || y > bottom ? 0 : max(0, min(x - 1, right) - max(first, left) + 1)
            stray += (x - first - inside) * (body && mark ? 2 : 1)
        }
    }
    return (content.box, marker.box, stray)
}

@Test func aColorRunCountsEveryStrayPixelAndKeepsTheMarkerSeparate() {
    let row: [UInt8] = [1, 1, 1, 1, 1, 1, 1, 1, 1, 1]
    let colors = row + [0, 2, 2, 0, 0, 0, 0, 0, 0, 3]
    let capture = RenderCorePixelCapture(
        pixels: colors.flatMap { [$0, 0, 0, 255] }, width: 10, height: 2)
    let frame = ShownFrame(x: 4, y: 0, width: 1, height: 1)
    let pixels = contentPixels(
        capture, within: frame, isContent: { b, _, _ in b == 1 || b == 3 },
        isMarker: { b, _, _ in b == 2 || b == 3 })
    #expect(pixels.content?.width == 10)
    #expect(pixels.content?.height == 2)
    #expect(pixels.marker?.x == 1)
    #expect(pixels.marker?.width == 9)
    #expect(pixels.marker?.y == 1)
    #expect(pixels.stray == 7)
}

/// Whether `path` eases from `from` to `to` without a jump: every refresh
/// moves the content rect by less than a third of the way.
func easesSmoothly(_ path: [ShownFrame], from: WindowRect, to: WindowRect) -> Bool {
    let span = max(
        abs(Double(to.x) - from.x), abs(to.y - from.y),
        abs(Double(to.width) - Double(from.width)),
        abs(Double(to.height) - Double(from.height)), 1)
    return zip(path, path.dropFirst()).allSatisfy { a, b in
        max(abs(b.x - a.x), abs(b.y - a.y), abs(b.width - a.width), abs(b.height - a.height))
            < span / 3
    }
}
#endif
