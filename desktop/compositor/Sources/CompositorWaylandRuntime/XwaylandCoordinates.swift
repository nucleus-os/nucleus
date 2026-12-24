internal import CompositorServer
import WaylandServer

/// The X server's own coordinates. X clients know no scale but the one they
/// are told to draw at, so an X pixel is one pixel of the output with the
/// largest scale: `1 / scale` points of the desktop. Everything the X server
/// is told, and everything it says, crosses here. The desktop itself keeps to
/// points.
@MainActor
final class XwaylandCoordinates {
    /// The Wayland client the X server connected as, while it runs.
    weak var client: WaylandManagedClient?

    /// How far two lengths in points that stand for the same X pixels differ
    /// at most, from rounding on the way through points.
    nonisolated static let tolerance = 0.001

    /// X pixels in one point of the desktop.
    private(set) var scale = 1.0

    /// Take the largest of the outputs' `scales`, or keep the last without an
    /// output. Returns whether the scale changed.
    func follow(_ scales: [Double]) -> Bool {
        guard let largest = scales.max(), largest > 0, largest != scale else { return false }
        scale = largest
        return true
    }

    /// The scale of `client`'s coordinates where it is the X server, else nil.
    func scale(for client: WaylandClientID?) -> Double? {
        guard let client, client == self.client?.identity else { return nil }
        return scale
    }

    /// The X pixel nearest to `points`.
    func pixels(_ points: Double) -> Int { Int((points * scale).rounded()) }

    /// The whole X pixels that fit in `points`.
    func pixelsWithin(_ points: Double) -> Int {
        Int(((points + Self.tolerance) * scale).rounded(.down))
    }

    func points(_ pixels: Int) -> Double { Double(pixels) / scale }

    /// The whole X pixels nearest to `rect`.
    func pixels(_ rect: WindowRect) -> XPixelRect {
        XPixelRect(
            x: pixels(rect.x), y: pixels(rect.y), width: max(1, pixels(rect.width)),
            height: max(1, pixels(rect.height)))
    }

    func points(_ rect: XPixelRect) -> WindowRect {
        WindowRect(
            x: points(rect.x), y: points(rect.y), width: points(rect.width),
            height: points(rect.height))
    }
}

/// A rectangle on the X server's screen.
struct XPixelRect: Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int
}
