import AufbauBenchmarkSupport
import AufbauCore

@main
private struct Compact: Driver, LayoutHost {
    let trace: Trace
    var states: [LayoutState]
    var styles: [LayoutStyle]
    var children: [[Int]]

    init(_ trace: Trace) {
        self.trace = trace
        let count = trace.specs.count
        states = Array(repeating: LayoutState(), count: count)
        styles = trace.specs.indices.map(trace.style)
        children = Array(repeating: [], count: count)
        for id in 1..<count { children[trace.specs[id].parent].append(id) }
    }

    func parent(of node: Int) -> Int? { node == 0 ? nil : trace.specs[node].parent }
    func childCount(of node: Int) -> Int { children[node].count }
    func child(at index: Int, of node: Int) -> Int { children[node][index] }
    func style(of node: Int) -> LayoutStyle { styles[node] }
    func measure(_ node: Int, proposal: LayoutProposal) -> LayoutMetrics { trace.measure(node) }
    subscript(layout node: Int) -> LayoutState {
        get { states[node] }
        set { states[node] = newValue }
        _modify { yield &states[node] }
    }

    mutating func edit(_ edit: Edit) {
        if edit.action >= 3 {
            let last = states.count - 1
            if edit.action != 5 { children[0].remove(at: children[0].firstIndex(of: last)!) }
            if edit.action == 3 { children[0].insert(last, at: 0) }
            if edit.action >= 5 { children[0].append(last) }
            LayoutSolver.invalidate(0, .children, in: &self)
        }
        for (id, size) in edit.changes {
            trace.sizes[id] = size
            if trace.specs[id].measured {
                LayoutSolver.invalidate(id, .intrinsic, in: &self)
            } else {
                styles[id] = trace.style(id)
                LayoutSolver.invalidate(id, .style, in: &self)
            }
        }
    }

    mutating func layout(_ proposal: LayoutProposal) -> [Int] {
        LayoutSolver.layout(0, proposal: proposal, in: &self)
    }

    func result(_ id: Int) -> LayoutResult { states[id].result! }
    func index(_ node: Int) -> Int { node }
    static func main() throws { try run(Self.self) }
}
