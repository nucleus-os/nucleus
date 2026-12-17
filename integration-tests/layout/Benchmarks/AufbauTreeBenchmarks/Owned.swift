import Aufbau
import AufbauBenchmarkSupport

@main
private struct Owned: Driver {
    let trace: Trace
    let tree = LayoutTree()
    var nodes: [LayoutNode] = []
    var ids: [LayoutNode: Int] = [:]

    init(_ trace: Trace) throws {
        self.trace = trace
        nodes.reserveCapacity(trace.specs.count)
        ids.reserveCapacity(trace.specs.count)
        for id in trace.specs.indices {
            let spec = trace.specs[id]
            let measure: LayoutTree.Measure? = spec.measured ? { _ in trace.measure(id) } : nil
            let node = tree.create(style: trace.style(id), measure: measure)
            if id > 0 { try tree.insert(node, into: nodes[spec.parent]) }
            nodes.append(node)
            ids[node] = id
        }
    }

    func edit(_ edit: Edit) throws {
        switch edit.action {
        case 3: try tree.insert(nodes.last!, into: nodes[0], at: 0)
        case 4: try tree.detach(nodes.last!)
        case 5, 6: try tree.insert(nodes.last!, into: nodes[0])
        default: break
        }
        for (id, size) in edit.changes {
            trace.sizes[id] = size
            if trace.specs[id].measured {
                try tree.invalidateMeasurement(of: nodes[id])
            } else {
                try tree.setStyle(trace.style(id), for: nodes[id])
            }
        }
    }

    func layout(_ proposal: LayoutProposal) throws -> [LayoutNode] {
        try tree.layout(nodes[0], proposal: proposal)
    }

    func result(_ id: Int) throws -> LayoutResult { try tree.result(of: nodes[id])! }
    func index(_ node: LayoutNode) -> Int { ids[node]! }
    static func main() throws { try run(Self.self) }
}
