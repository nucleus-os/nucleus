import Layers
import NucleusGraphics
import NucleusWindowing
import WaylandServer

/// Where a commit's damage falls on its surface, in the surface's own logical
/// coordinates, whole points outward with the neighbouring pixel that
/// filtering blends into each edge. Nil when all of it may have changed: the client named none
/// or too much, or shows its buffer in a way this does not follow.
func surfaceContentDamage(
    surface: [WlRect], buffer: [WlRect], pixels: BufferPixelSize, logical: SurfaceLogicalSize,
    bufferScale: Int32, bufferTransform: Int32, viewportSource: WlFRect?
) -> [GeometryRect]? {
    guard !(surface.isEmpty && buffer.isEmpty), !surface.contains(SurfaceDamage.whole),
        !buffer.contains(SurfaceDamage.whole), bufferTransform == 0, pixels.width > 0,
        pixels.height > 0, logical.width > 0, logical.height > 0
    else { return nil }
    // The part of the buffer the surface shows, in buffer pixels.
    var shown = WlFRect(x: 0, y: 0, width: Double(pixels.width), height: Double(pixels.height))
    if surfaceRemapsBuffer(
        pixels: pixels, bufferScale: bufferScale, bufferTransform: bufferTransform,
        viewportSource: viewportSource), let viewportSource
    {
        guard bufferScale == 1 else { return nil }
        shown = viewportSource
    }
    guard shown.width > 0, shown.height > 0 else { return nil }
    let perColumn = logical.width / shown.width
    let perRow = logical.height / shown.height

    // Filtering reaches one buffer pixel, which an enlarged buffer spreads
    // over several points.
    let marginX = max(1, perColumn.rounded(.up))
    let marginY = max(1, perRow.rounded(.up))

    var result: [GeometryRect] = []
    func add(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) {
        let x = max(0, left.rounded(.down) - marginX)
        let y = max(0, top.rounded(.down) - marginY)
        let maxX = min(logical.width, right.rounded(.up) + marginX)
        let maxY = min(logical.height, bottom.rounded(.up) + marginY)
        guard maxX > x, maxY > y else { return }
        result.append(GeometryRect(x: x, y: y, width: maxX - x, height: maxY - y))
    }
    for rect in surface where !rect.isEmpty {
        add(
            Double(rect.x), Double(rect.y), Double(rect.x) + Double(rect.width),
            Double(rect.y) + Double(rect.height))
    }
    for rect in buffer where !rect.isEmpty {
        add(
            (Double(rect.x) - shown.x) * perColumn, (Double(rect.y) - shown.y) * perRow,
            (Double(rect.x) + Double(rect.width) - shown.x) * perColumn,
            (Double(rect.y) + Double(rect.height) - shown.y) * perRow)
    }
    // Damage that misses the surface proves nothing about what it shows.
    return result.isEmpty ? nil : result
}
