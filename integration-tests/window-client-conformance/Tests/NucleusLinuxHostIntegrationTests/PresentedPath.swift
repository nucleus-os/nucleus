#if os(Linux)
import NucleusCompositorServer
import NucleusRenderer

/// Pixel bounds in an output capture.
struct ContentBox {
    var x, y, width, height: Double
}

/// A window's content rect as one refresh showed it: where its presented
/// frame puts the content, where the capture shows content pixels, and how
/// many content pixels fall outside the rect.
struct ShownFrame: CustomStringConvertible {
    var x, y, width, height: Double
    /// When the refresh presented, from the start of the path.
    var at: UInt64 = 0
    var content: ContentBox?
    var stray = 0

    init(x: Double, y: Double, width: Double, height: Double) {
        (self.x, self.y, self.width, self.height) = (x, y, width, height)
    }

    var description: String {
        let rect = "\(Int(x)),\(Int(y)) \(Int(width))x\(Int(height))"
        let shows = content.map {
            "\(Int($0.x)),\(Int($0.y)) \(Int($0.width))x\(Int($0.height))"
        }
        return "\(at / 1_000_000)ms frame \(rect) content \(shows ?? "none") stray \(stray)"
    }

    /// Whether the capture's content fills the content rect, within the
    /// rounded, filtered edge, with nothing outside it.
    var contentFillsRect: Bool {
        guard let content else { return false }
        return abs(content.x - x) <= 3 && abs(content.y - y) <= 3
            && abs(content.width - width) <= 4 && abs(content.height - height) <= 4
            && stray == 0
    }
}

/// The bounds of the pixels in `capture` that `isContent` accepts, given
/// each pixel's blue, green, and red bytes, and how many lie outside `rect`
/// grown by two pixels for the rounded, filtered edge.
func contentPixels(
    _ capture: RenderCorePixelCapture, within rect: ShownFrame,
    isContent: (UInt8, UInt8, UInt8) -> Bool
) -> (ContentBox?, Int) {
    var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, stray = 0
    let left = Int((rect.x - 2).rounded(.down)), top = Int((rect.y - 2).rounded(.down))
    let right = Int((rect.x + rect.width + 2).rounded(.up))
    let bottom = Int((rect.y + rect.height + 2).rounded(.up))
    let width = capture.width
    capture.pixels.withUnsafeBufferPointer { pixels in
        for y in 0..<capture.height {
            var offset = y * width * 4
            for x in 0..<width {
                defer { offset += 4 }
                guard unsafe isContent(pixels[offset], pixels[offset + 1], pixels[offset + 2])
                else {
                    continue
                }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
                if x < left || y < top || x > right || y > bottom { stray += 1 }
            }
        }
    }
    guard maxX >= 0 else { return (nil, stray) }
    return (
        ContentBox(
            x: Double(minX), y: Double(minY), width: Double(maxX - minX + 1),
            height: Double(maxY - minY + 1)), stray
    )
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
