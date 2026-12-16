import AufbauCore
import Testing

private final class Visits {
    var walks: [Int] = []
    var proposals: [Int: [LayoutProposal]] = [:]
}

private struct Host: LayoutHost {
    var styles: [LayoutStyle]
    var children: [[Int]]
    var sizes: [LayoutSize]
    var states: [LayoutState]
    let visits = Visits()

    init(_ children: [[Int]]) {
        self.children = children
        styles = children.map { _ in LayoutStyle() }
        sizes = children.map { _ in LayoutSize(width: 45, height: 12) }
        states = children.map { _ in LayoutState() }
    }

    func parent(of node: Int) -> Int? { children.firstIndex { $0.contains(node) } }
    func childCount(of node: Int) -> Int {
        visits.walks.append(node)
        return children[node].count
    }
    func child(at index: Int, of node: Int) -> Int { children[node][index] }
    func style(of node: Int) -> LayoutStyle { styles[node] }
    mutating func measure(_ node: Int, proposal: LayoutProposal) -> LayoutMetrics {
        visits.proposals[node, default: []].append(proposal)
        let width = proposal.width.constrain(sizes[node].width)
        let lines = width < sizes[node].width ? 2.0 : 1.0
        let height = proposal.height.constrain(sizes[node].height * lines)
        return LayoutMetrics(
            size: LayoutSize(width: width, height: height), firstBaseline: 8,
            lastBaseline: height - 2)
    }
    subscript(layout node: Int) -> LayoutState {
        get { states[node] }
        set { states[node] = newValue }
    }
}

@Test func sizingIsIndependentOfPlacementAndCleanPassSkipsChildren() {
    var host = Host([[1], []])
    host.styles[0].padding = LayoutInsets(top: 3, right: 4, left: 5)
    let wide = LayoutProposal(width: LayoutAxis(available: .limited(80)))
    let narrow = LayoutProposal(width: LayoutAxis(available: .limited(40)))
    let metrics = LayoutSolver.measure(0, proposal: wide, in: &host)
    #expect(metrics.size == LayoutSize(width: 54, height: 15))
    #expect(metrics.firstBaseline == 11)
    #expect(host.states.allSatisfy { $0.result == nil })
    #expect(Set(LayoutSolver.layout(0, proposal: wide, in: &host)) == [0, 1])
    #expect(host.visits.proposals[1]?.count == 1)
    let before = host.states.map(\.result)
    let measured = LayoutSolver.measure(0, proposal: narrow, in: &host)
    #expect(measured.size == LayoutSize(width: 40, height: 27))
    #expect(measured.lastBaseline == 25)
    #expect(host.visits.proposals[1]?.last?.width.available == .limited(31))
    #expect(host.states.map(\.result) == before)
    host.visits.walks = []
    #expect(LayoutSolver.layout(0, proposal: wide, in: &host).isEmpty)
    #expect(host.visits.walks.isEmpty)
    #expect(host.visits.proposals[1]?.count == 2)
    #expect(LayoutSolver.layout(0, proposal: narrow, in: &host).count == 2)
    #expect(host.visits.proposals[1]?.count == 2)
    for index in host.states.indices { host.states[index].evict() }
    #expect(LayoutSolver.layout(0, proposal: narrow, in: &host).isEmpty)
    #expect(host.visits.proposals[1]?.count == 3)
}

@Test func translationPreservesLocalResultsAndRemeasuresOnlyTheEditedLeaf() {
    var host = Host([[1, 2], [], [3], []])
    host.styles[0].flow = .row
    LayoutSolver.layout(0, in: &host)
    let previous = host.states[3].result
    host.visits.walks = []
    host.sizes[1] = LayoutSize(width: 66, height: 12)
    LayoutSolver.invalidate(1, .intrinsic, in: &host)
    #expect(Set(LayoutSolver.layout(0, in: &host)) == [0, 1, 2])
    #expect(!host.visits.walks.contains(2))
    #expect(host.states[2].result?.frame.x == 66)
    #expect(host.states[3].result == previous)
    #expect(host.visits.proposals[3]?.count == 1)
    #expect(host.visits.proposals[1]?.count == 2)
}

@Test func proposalsPreserveIntrinsicQueriesDefiniteBasesAndEnvironment() {
    var host = Host([[1], []])
    host.styles[1].width = .percent(0.5)
    for space in [LayoutSpace.minContent, .maxContent, .unbounded] {
        let offer = LayoutProposal(width: LayoutAxis(available: space))
        #expect(LayoutSolver.measure(0, proposal: offer, in: &host).size.width == 45)
        #expect(host.visits.proposals[1]?.last?.width.available == space)
    }
    var offer = LayoutProposal(width: LayoutAxis(definite: 80))
    LayoutSolver.layout(0, proposal: offer, in: &host)
    #expect(host.states[1].result?.frame.size.width == 40)
    #expect(host.visits.proposals[1]?.last?.width.definite == 40)
    offer.width = LayoutAxis(minimum: 60, available: .limited(140), definite: 200)
    offer.direction = .rightToLeft
    LayoutSolver.layout(0, proposal: offer, in: &host)
    #expect(host.states[1].result?.frame.x == 70)
    offer.environmentRevision += 1
    #expect(LayoutSolver.layout(0, proposal: offer, in: &host).isEmpty)
    #expect(host.visits.proposals[1]?.last?.environmentRevision == 1)
    #expect(host.visits.proposals[1]?.count == 6)
}

@Test func customStorageMatchesFreshSolvesThroughMovesAndPartialEviction() {
    var host = Host([[1, 2], [3, 4], [5], [], [], []])
    host.styles[0] = LayoutStyle(flow: .row, gap: 5)
    host.styles[1].width = .percent(0.5)
    host.styles[2].width = .percent(0.5)
    var proposal = LayoutProposal(width: LayoutAxis(definite: 128))
    func check() {
        let before = host.states.map(\.result)
        let changed = LayoutSolver.layout(0, proposal: proposal, in: &host)
        var fresh = Host(host.children)
        fresh.styles = host.styles
        fresh.sizes = host.sizes
        LayoutSolver.layout(0, proposal: proposal, in: &fresh)
        let results = fresh.states.map(\.result)
        #expect(host.states.map(\.result) == results)
        #expect(changed.sorted() == before.indices.filter { before[$0] != results[$0] })
    }
    check()
    host.children[2].insert(host.children[1].removeLast(), at: 0)
    LayoutSolver.invalidate(1, .children, in: &host)
    LayoutSolver.invalidate(2, .children, in: &host)
    check()
    host.states[4].evict()
    host.sizes[4] = LayoutSize(width: 70, height: 28)
    LayoutSolver.invalidate(4, .intrinsic, in: &host)
    check()
    host.styles[1].padding = LayoutInsets(top: 5, left: 3)
    LayoutSolver.invalidate(1, .style, in: &host)
    check()
    for width in [80.0, 180, 80, 0, 80] {
        proposal.width = LayoutAxis(definite: width)
        check()
    }
    proposal.direction = .rightToLeft
    check()
    check()
}

@Test func invalidAndExtremeInputsProduceFiniteGeometry() {
    let width = LayoutAxis(minimum: 5, available: .limited(.nan), percentageBase: .infinity)
    #expect(width.definite == 5)
    #expect(width.percentageBase == nil)
    #expect(LayoutAxis(minimum: .infinity, available: .limited(.infinity)) == LayoutAxis())
    #expect(LayoutSize(width: -.infinity, height: -1) == LayoutSize())
    #expect(LayoutMetrics(firstBaseline: .nan).firstBaseline == nil)
    var host = Host([[1, 2], [], []])
    host.styles[0] = LayoutStyle(
        flow: .row, padding: LayoutInsets(top: .nan), gap: .greatestFiniteMagnitude)
    host.styles[1].width = .points(.greatestFiniteMagnitude)
    host.styles[2].width = .points(.infinity)
    LayoutSolver.layout(
        0, proposal: LayoutProposal(width: width, direction: .rightToLeft), in: &host)
    for state in host.states {
        #expect(state.result?.frame.x.isFinite == true)
        #expect(state.result?.frame.size.width.isFinite == true)
        #expect(state.result?.overflow.left.isFinite == true)
    }
}

@MainActor
private final class ActorHost: @MainActor LayoutHost {
    var states = [LayoutState(), LayoutState()]
    var calls = 0
    func parent(of node: Int) -> Int? { node == 0 ? nil : 0 }
    func childCount(of node: Int) -> Int { node == 0 ? 1 : 0 }
    func child(at index: Int, of node: Int) -> Int { 1 }
    func style(of node: Int) -> LayoutStyle { LayoutStyle() }
    func measure(_ node: Int, proposal: LayoutProposal) -> LayoutMetrics {
        calls += 1
        return LayoutMetrics(size: LayoutSize(width: 21, height: 10))
    }
    subscript(layout node: Int) -> LayoutState {
        get { states[node] }
        set { states[node] = newValue }
    }
}

@MainActor
@Test func mainActorMeasurementIsSynchronous() {
    var host = ActorHost()
    let changed = LayoutSolver.layout(0, in: &host)
    #expect(changed.count == 2)
    #expect(host.calls == 1)
    #expect(host.states[0].result?.frame.size.width == 21)
}
