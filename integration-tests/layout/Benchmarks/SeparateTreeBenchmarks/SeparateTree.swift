import Aufbau
import NucleusGeometry
import NucleusUI
import ViewBenchmarkSupport

@main
private struct SeparateTree: ViewStorage {
    static let direct = false
    let tree = LayoutTree()
    var nodes: [LayoutNode] = []
    var indices: [LayoutNode: Int] = [:]
    var previousSize: Size?
    var dirty = true

    mutating func insert(_ view: View, parent: Int, measured: Bool) throws {
        let measure: LayoutTree.Measure? =
            measured
            ? { _ in
                let size = view.intrinsicContentSize
                return LayoutMetrics(size: LayoutSize(width: size.width, height: size.height))
            } : nil
        let node = tree.create(style: view.layoutStyle, measure: measure)
        if !nodes.isEmpty { try tree.insert(node, into: nodes[parent]) }
        indices[node] = nodes.count
        nodes.append(node)
    }

    mutating func move(_ action: Int) throws {
        dirty = true
        switch action {
        case 3: try tree.insert(nodes.last!, into: nodes[0], at: 0)
        case 4: try tree.detach(nodes.last!)
        default: try tree.insert(nodes.last!, into: nodes[0])
        }
    }

    mutating func update(_ index: Int, _ view: View, measured: Bool) throws {
        dirty = true
        if measured {
            try tree.invalidateMeasurement(of: nodes[index])
        } else {
            try tree.setStyle(view.layoutStyle, for: nodes[index])
        }
    }

    mutating func arrange(_ views: [View]) throws {
        let size = views[0].frame.size
        if dirty || previousSize != size {
            dirty = false
            previousSize = size
            let proposal = LayoutProposal(
                width: LayoutAxis(definite: size.width),
                height: LayoutAxis(definite: size.height))
            for node in try tree.layout(nodes[0], proposal: proposal) where node !== nodes[0] {
                let f = try tree.result(of: node)!.frame
                views[indices[node]!].arrange(
                    in: Rect(x: f.x, y: f.y, width: f.size.width, height: f.size.height))
            }
        }
        views[0].layoutIfNeeded()
    }

    static func main() throws { try ViewRun.run(Self.self) }
}
