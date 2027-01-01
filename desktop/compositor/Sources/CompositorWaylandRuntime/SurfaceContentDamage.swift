import Layers
import BitmeadowGraphics
import BitmeadowWindowing
import WaylandServer

/// Where a commit's damage falls on its surface, in the surface's own logical
/// coordinates, whole points outward with the neighbouring pixel that
/// filtering blends into each edge. Nil when all of it may have changed: the client named none
/// or too much.
func surfaceContentDamage(
    surface: [WlRect], buffer: [WlRect], mapping: SurfaceBufferMapping,
    logical: SurfaceLogicalSize
) -> [GeometryRect]? {
    guard !(surface.isEmpty && buffer.isEmpty), !surface.contains(SurfaceDamage.whole),
        !buffer.contains(SurfaceDamage.whole), logical.width > 0, logical.height > 0
    else { return nil }
    let shown = mapping.shownUpright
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
    let scale = mapping.clientScale
    for rect in surface where !rect.isEmpty {
        add(
            Double(rect.x) / scale, Double(rect.y) / scale,
            (Double(rect.x) + Double(rect.width)) / scale,
            (Double(rect.y) + Double(rect.height)) / scale)
    }
    for rect in buffer where !rect.isEmpty {
        let rect = mapping.uprightRect(
            ofStored: WlFRect(
                x: Double(rect.x), y: Double(rect.y), width: Double(rect.width),
                height: Double(rect.height)))
        add(
            (rect.x - shown.x) * perColumn, (rect.y - shown.y) * perRow,
            (rect.x + rect.width - shown.x) * perColumn,
            (rect.y + rect.height - shown.y) * perRow)
    }
    // Damage that misses the surface proves nothing about what it shows.
    return result.isEmpty ? nil : result
}
