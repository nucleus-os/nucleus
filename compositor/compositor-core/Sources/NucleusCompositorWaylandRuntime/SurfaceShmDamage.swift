import NucleusRenderModel
import WaylandServer

/// Bound both the pending lists and repeated synchronized child merges.
/// A positive rectangle with an unrepresentable edge still damages pixels.
enum SurfaceDamage {
    static let limit = 16
    static let whole = WlRect(x: 0, y: 0, width: .max, height: .max)

    static func append(_ rect: WlRect, to list: inout [WlRect]) {
        guard !rect.isEmpty, list.first != whole else { return }
        guard list.count < limit,
            !rect.x.addingReportingOverflow(rect.width).overflow,
            !rect.y.addingReportingOverflow(rect.height).overflow
        else {
            list = [whole]
            return
        }
        list.append(rect)
    }

    static func merging(_ first: [WlRect], _ second: [WlRect]) -> [WlRect] {
        first.count + second.count > limit ? [whole] : first + second
    }
}

/// Pending scale, transform and viewport values persist across captures,
/// even when an older commit is still queued. Resolve damage before merging.
struct SurfaceShmMapping: Equatable {
    let scale: Int32
    let transform: Int32
    let source: WlFRect?
    let destination: WlSize?

    /// Read whole scanlines. Only the surface axis that maps to the
    /// buffer's y axis matters. Empty or ambiguous coverage forces a full read.
    func rows(
        _ metadata: WaylandShmMetadata, surface: [WlRect], buffer: [WlRect]
    ) -> [Range<Int>] {
        guard scale > 0, (0...7).contains(transform),
            surface.count + buffer.count <= SurfaceDamage.limit,
            !surface.contains(SurfaceDamage.whole), !buffer.contains(SurfaceDamage.whole)
        else { return [] }
        let height = metadata.height
        var result: [Range<Int>] = []
        for rect in buffer where !rect.isEmpty {
            guard Int(rect.x) < metadata.width, Int(rect.x) + Int(rect.width) > 0 else { continue }
            let start = max(0, Int(rect.y))
            let end = min(height, Int(rect.y) + Int(rect.height))
            if start < end { result.append(start..<end) }
        }
        guard !surface.isEmpty else { return result }
        let horizontal = transform % 2 == 1
        // The client flips about the vertical axis before rotating CCW.
        let reversed = transform == 1 || transform == 2 || transform == 6 || transform == 7
        let origin = (horizontal ? source?.x : source?.y) ?? 0
        let length = (horizontal ? source?.width : source?.height) ?? Double(height) / Double(scale)
        let extent = horizontal ? destination?.width : destination?.height
        let size = extent.map(Double.init) ?? length
        let crossExtent = horizontal ? destination?.height : destination?.width
        let crossLength = horizontal ? source?.height : source?.width
        let crossSize =
            crossExtent.map(Double.init) ?? crossLength
            ?? Double(metadata.width) / Double(scale)
        guard origin >= 0, length > 0, size > 0,
            origin + length <= Double(height) / Double(scale)
        else { return [] }
        for rect in surface where !rect.isEmpty {
            let cross = Double(horizontal ? rect.y : rect.x)
            guard cross < crossSize, cross + Double(horizontal ? rect.height : rect.width) > 0
            else { continue }
            let start = Double(horizontal ? rect.x : rect.y)
            let end = start + Double(horizontal ? rect.width : rect.height)
            guard end > 0, start < size else { continue }
            let lo = (origin + max(0, start) * length / size) * Double(scale)
            let hi = (origin + min(size, end) * length / size) * Double(scale)
            let first = max(0, Int(lo.rounded(.down)))
            let last = min(height, Int(hi.rounded(.up)))
            guard first < last else { return [] }
            result.append(reversed ? (height - last)..<(height - first) : first..<last)
        }
        return result
    }
}
