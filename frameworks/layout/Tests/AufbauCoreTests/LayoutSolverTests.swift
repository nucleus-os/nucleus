import AufbauCore
import Testing

private final class Visits {
    var walks: [Int] = []
    var childReads = 0
    var styleReads = 0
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
    func child(at index: Int, of node: Int) -> Int {
        visits.childReads += 1
        return children[node][index]
    }
    func style(of node: Int) -> LayoutStyle {
        visits.styleReads += 1
        return styles[node]
    }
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

@Test func measuredLeafPlacementTracksInsetsVisibilityAndOutOfFlowChildren() {
    var host = Host([[1], [], []])
    host.styles[0].visibility = .hidden
    let initial = LayoutSolver.layout(0, in: &host)
    #expect(initial.sorted() == [0, 1])
    #expect(host.visits.walks.filter { $0 == 1 }.count == 1)
    #expect(host.states[1].result?.visibility == .hidden)
    #expect(host.states[1].result?.firstBaseline == 8)
    #expect(host.states[1].result?.lastBaseline == 10)
    host.styles[1].border = LayoutInsets(top: 2)
    host.styles[1].padding = LayoutInsets(top: 3)
    LayoutSolver.invalidate(1, .style, in: &host)
    LayoutSolver.layout(0, in: &host)
    #expect(host.states[1].result?.contentInsets.top == 5)
    #expect(host.states[1].result?.firstBaseline == 13)

    host.styles[1] = LayoutStyle(width: .points(10), height: .points(10))
    host.styles[2].position = .absolute
    host.styles[2].width = .points(20)
    host.children[1] = [2]
    LayoutSolver.invalidate(1, .children, in: &host)
    #expect(LayoutSolver.layout(0, in: &host).sorted() == [0, 1, 2])
    #expect(host.states[2].result?.visibility == .hidden)
    #expect(host.states[1].result?.overflow.right == 10)
    host.children[1] = []
    LayoutSolver.invalidate(1, .children, in: &host)
    #expect(LayoutSolver.layout(0, in: &host).sorted() == [0, 1])
    #expect(host.states[1].result?.overflow == LayoutInsets())
    #expect(host.states[1].result?.firstBaseline == 8)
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

@Test(arguments: [4, 32, 256])
func fanoutSeparatesTraversalFromChangedDelivery(count: Int) {
    var host = Host([Array(1...count)] + Array(repeating: [], count: count))
    host.styles[0] = LayoutStyle(flow: .row, width: .points(8192), height: .points(16))
    for index in 1...count {
        host.styles[index] = LayoutStyle(width: .points(16), height: .points(16))
    }
    LayoutSolver.layout(0, in: &host)
    for index in [1, count] {
        host.visits.childReads = 0
        host.visits.styleReads = 0
        host.visits.proposals = [:]
        host.styles[index].width = .points(24)
        LayoutSolver.invalidate(index, .style, in: &host)
        let changed = LayoutSolver.layout(0, in: &host)
        #expect(changed.sorted() == Array(index...count))
        #expect(Array(host.visits.proposals.keys) == [index])
        #expect(host.visits.childReads <= changed.count + 2)
        #expect(host.visits.styleReads <= 4)
        print(
            "fanout", count, "edit", index, "child reads", host.visits.childReads,
            "style reads", host.visits.styleReads, "changed", changed.count)
        host.visits.childReads = 0
        #expect(LayoutSolver.layout(0, in: &host).isEmpty)
        #expect(host.visits.childReads == 0)
    }
}

@Test(arguments: [LayoutFlow.row, .column])
func fixedLinesMatchFreshPlacementAcrossDependencyChanges(flow: LayoutFlow) {
    var host = Host([[1, 2, 3, 4], [], [], [], []])
    host.styles[0] = LayoutStyle(
        flow: flow, width: .points(100), height: .points(100), gap: 0.1)
    for i in 1...4 {
        host.styles[i] = LayoutStyle(width: .percent(0.17), height: .points(15))
    }
    LayoutSolver.layout(0, in: &host)
    func check(_ index: Int, _ edit: (inout LayoutStyle) -> Void) {
        let before = host.states.map(\.result)
        edit(&host.styles[index])
        LayoutSolver.invalidate(index, .style, in: &host)
        let changed = LayoutSolver.layout(0, in: &host)
        var fresh = Host(host.children)
        fresh.styles = host.styles
        LayoutSolver.layout(0, in: &fresh)
        let expected = fresh.states.map(\.result)
        #expect(host.states.map(\.result) == expected)
        #expect(changed.sorted() == before.indices.filter { before[$0] != expected[$0] })
    }
    check(2) { $0.width = .points(22.3) }
    check(2) { $0.height = .points(18) }
    check(4) { $0.visibility = .hidden }
    check(3) { $0.padding = LayoutInsets(top: 4) }
    check(1) { $0.width = .points(140) }
    check(1) { $0.width = .points(13) }
    check(2) { $0.grow = 1 }
    check(3) { $0.visibility = .excluded }
    check(4) { $0.offsets.left = .points(2) }
}

@Test(arguments: [LayoutFlow.row, .column])
func reflowMatchesFreshWrapAcrossResizesAndEdits(flow: LayoutFlow) {
    var host = Host([[1, 2, 3, 4, 5], [], [], [], [], []])
    host.styles[0].flow = flow
    host.styles[0].wrap = .wrap
    host.styles[0].columnGap = 0.1
    host.styles[0].rowGap = 0.3
    for i in 1...5 {
        host.sizes[i] = LayoutSize(width: 20.1 + Double(i), height: 11.4 + Double(i))
    }
    var offer = LayoutProposal(width: LayoutAxis(definite: 100), height: LayoutAxis(definite: 100))
    func check() {
        host.visits.styleReads = 0
        host.visits.proposals = [:]
        let previous = host.states.map(\.result)
        let changed = LayoutSolver.layout(0, proposal: offer, in: &host)
        var fresh = Host(host.children)
        fresh.styles = host.styles
        fresh.sizes = host.sizes
        LayoutSolver.layout(0, proposal: offer, in: &fresh)
        let expected = fresh.states.map(\.result)
        #expect(host.states.map(\.result) == expected)
        #expect(changed.sorted() == previous.indices.filter { previous[$0] != expected[$0] })
    }
    check()
    for limit in [48.5, 4, 65.2, 40] {
        if flow == .row {
            offer.width = LayoutAxis(definite: limit)
        } else {
            offer.height = LayoutAxis(definite: limit)
        }
        check()
        #expect(host.visits.proposals.isEmpty)
        #expect(host.visits.styleReads <= 2)
    }
    host.sizes[2] = LayoutSize(width: 12, height: 18)
    LayoutSolver.invalidate(2, .intrinsic, in: &host)
    check()
    #expect(Array(host.visits.proposals.keys) == [2])
    #expect(host.visits.styleReads <= 3)
    offer.environmentRevision += 1
    check()
    #expect(host.visits.proposals.count == 5)
    offer.width = LayoutAxis(definite: 17)
    offer.height = LayoutAxis(definite: 27)
    check()
    host.styles[2].width = .percent(0.75)
    host.styles[2].minHeight = .percent(0.25)
    LayoutSolver.invalidate(2, .style, in: &host)
    check()
    offer.width = LayoutAxis(definite: 65)
    offer.height = LayoutAxis(definite: 80)
    check()
    offer.direction = .rightToLeft
    check()
}

@Test func isolatedChangeStopsAtStableContributionButPropagatesOverflow() {
    var host = Host([[1, 2], [3, 4], [], [], []])
    for index in host.styles.indices {
        host.styles[index] = LayoutStyle(flow: .row, width: .points(20), height: .points(16))
    }
    host.styles[0].width = .points(40)
    host.styles[3].width = .points(10)
    host.styles[4].width = .points(5)
    LayoutSolver.layout(0, in: &host)
    host.visits.walks = []
    host.styles[4].width = .points(8)
    LayoutSolver.invalidate(4, .style, in: &host)
    #expect(LayoutSolver.layout(0, in: &host) == [4])
    #expect(!host.visits.walks.contains(0))
    host.styles[4].width = .points(42)
    LayoutSolver.invalidate(4, .style, in: &host)
    #expect(LayoutSolver.layout(0, in: &host).sorted() == [0, 1, 4])
    #expect(host.states[0].result?.overflow.right == 12)
    host.styles[3].width = .points(8)
    LayoutSolver.invalidate(3, .style, in: &host)
    host.styles[1].width = .points(25)
    LayoutSolver.invalidate(1, .style, in: &host)
    LayoutSolver.layout(0, in: &host)
    #expect(host.states[2].result?.frame.x == 25)
    #expect(host.states[0].result?.overflow.right == 10)
}

@Test func sharedTracksReuseContributionsButRemeasureReflowingCells() {
    let count = 32
    var host = Host([Array(1...(count * 3))] + Array(repeating: [], count: count * 3))
    host.styles[0].grid = LayoutGrid(columns: [.maxContent, .fraction(1), .fraction(1)])
    host.styles[0].columnGap = 8
    host.styles[0].height = .points(512)
    for index in 1...(count * 3) {
        host.sizes[index] = LayoutSize(width: index % 3 == 1 ? 88 : 180, height: 16)
    }
    let initial = LayoutProposal(width: LayoutAxis(definite: 400))
    LayoutSolver.layout(0, proposal: initial, in: &host)
    host.visits.proposals = [:]
    host.visits.childReads = 0
    host.visits.styleReads = 0
    let wide = LayoutProposal(width: LayoutAxis(definite: 480))
    let changed = LayoutSolver.layout(0, proposal: wide, in: &host)
    // The first cell stays at the origin. Later rows move upward as
    // the two fractional cells in each row now fit on a single line.
    #expect(changed.sorted() == [0] + Array(2...(count * 3)))
    #expect(host.states[2].result?.frame.size.height == 16)
    #expect(host.visits.proposals.count == 2 * count)
    #expect(host.visits.proposals.values.allSatisfy { $0.count == 1 })
    #expect(host.visits.childReads <= 4 * count * 3)
    #expect(host.visits.styleReads <= count * 3 + 2)
    print(
        "shared tracks child reads", host.visits.childReads, "measurements",
        host.visits.proposals.count, "changed", changed.count)
    host.visits.proposals = [:]
    host.visits.childReads = 0
    #expect(LayoutSolver.layout(0, proposal: wide, in: &host).isEmpty)
    #expect(host.visits.childReads == 0 && host.visits.proposals.isEmpty)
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
