import AufbauCore

struct Storage: LayoutHost {
    var states = Array(repeating: LayoutState(), count: 3)
    var width = 20.0
    var queries = 0

    func parent(of node: Int) -> Int? { node == 0 ? nil : 0 }
    func childCount(of node: Int) -> Int { node == 0 ? 2 : 0 }
    func child(at index: Int, of node: Int) -> Int { index + 1 }
    func style(of node: Int) -> LayoutStyle {
        node == 0 ? LayoutStyle(flow: .row, padding: LayoutInsets(left: 4), gap: 3) : LayoutStyle()
    }
    mutating func measure(_ node: Int, proposal: LayoutProposal) -> LayoutMetrics {
        precondition(proposal.width.available == .unbounded)
        queries += 1
        return LayoutMetrics(
            size: LayoutSize(width: node == 1 ? width : 12, height: 14), firstBaseline: 9)
    }
    mutating func withLayoutState<Result>(
        of node: Int, _ body: (inout LayoutState) -> Result
    ) -> Result {
        body(&states[node])
    }
}

func exercise() {
    var host = Storage()
    for width in [20.0, 32.0] {
        host.width = width
        LayoutSolver.invalidate(1, .intrinsic, in: &host)
        let metrics = LayoutSolver.measure(0, in: &host)
        let changed = LayoutSolver.layout(0, in: &host)
        precondition(changed.sorted() == [0, 1, 2])
        precondition(LayoutSolver.layout(0, in: &host).isEmpty)
        let results = host.states.map { $0.result! }
        precondition(metrics.size == LayoutSize(width: width + 19, height: 14))
        precondition(results[0].frame.size == metrics.size && results[0].firstBaseline == 9)
        precondition(results[1].frame.x == 4 && results[2].frame.x == width + 7)
        for result in results {
            print(
                result.frame.x, result.frame.y, result.frame.size.width, result.frame.size.height,
                result.firstBaseline!)
        }
    }
    precondition(host.queries == 3)
}

exercise()
