import Testing
import UITestSupport
@testable import BitmeadowUI

@MainActor
@Suite(.uiContext) struct LayoutSolverTests {
    init() { installTestTextBackend() }

    private final class Probe: View, LayoutBaselineProviding {
        var index = 0
        var offers: [LayoutConstraints] = []
        var baseline = 8.0 {
            didSet { invalidateIntrinsicContentSize() }
        }
        var desired = LayoutSize(width: 45, height: 12) {
            didSet { invalidateIntrinsicContentSize() }
        }

        override func measure(_ constraints: LayoutConstraints) -> Size {
            offers.append(constraints)
            let width = min(constraints.maxWidth, max(constraints.minWidth, desired.width))
            let lines = width < desired.width ? 2.0 : 1.0
            return constraints.constrain(Size(width: width, height: desired.height * lines))
        }

        func layoutBaselines(for size: Size) -> LayoutBaselineMetrics {
            LayoutBaselineMetrics(firstFromTop: baseline, lastFromBottom: 2)
        }
    }

    @Test func customLayoutPropagatesBaselinesFromFinalWrappedOffer() {
        struct Caption: LayoutContainer {
            func layout(in constraints: LayoutConstraints, children: borrowing LayoutChildren)
                -> Size
            {
                let offered = constraints.looseningMinima
                let answer = children.measure(0, in: offered)
                let y = 11 - (answer.firstBaseline ?? 0)
                children.place(0, at: Point(x: 0, y: y), in: offered)
                return Size(width: answer.size.width, height: y + answer.size.height)
            }
        }
        let root = View()
        let leaf = Probe()
        root.layoutContainer = Caption()
        root.layoutStyle.padding = LayoutInsets(top: 2)
        root.addArrangedSubview(leaf)
        root.arrange(in: Rect(width: 32, height: 50))
        #expect(leaf.frame == Rect(x: 0, y: 5, width: 32, height: 24))
        #expect(root.layoutResult?.firstBaseline == 13)
        #expect(root.layoutResult?.lastBaseline == 27)
        root.arrange(in: Rect(width: 90, height: 50))
        #expect(root.layoutResult?.lastBaseline == 15)
    }

    private func mount(_ children: [[Int]]) -> [Probe] {
        let nodes = children.indices.map { index in
            let node = Probe()
            node.index = index
            node.layoutStyle = LayoutStyle()
            return node
        }
        for (parent, indices) in zip(nodes, children) {
            for i in indices { parent.addArrangedSubview(nodes[i]) }
        }
        return nodes
    }

    private func rebuild(_ nodes: [Probe]) -> [Probe] {
        let fresh = mount(nodes.map { $0.arrangedSubviews.map { ($0 as! Probe).index } })
        for (view, original) in zip(fresh, nodes) {
            view.layoutStyle = original.layoutStyle
            view.desired = original.desired
            view.baseline = original.baseline
        }
        return fresh
    }

    @discardableResult
    private func layout(_ nodes: [Probe], proposal: LayoutProposal = .init()) -> [Int] {
        var indices: [Int] = []
        LayoutSolver.layout(nodes[0], proposal: proposal).forEach { view, _, _ in
            indices.append((view as! Probe).index)
        }
        return indices
    }

    private func measured(_ nodes: [Probe]) -> [Int] {
        nodes.filter { !$0.offers.isEmpty }.map(\.index)
    }

    @Test func anExcludedChildCanReturnBetweenSizeQueries() {
        for placed in [false, true] {
            let nodes = mount([[1], []])
            if placed { layout(nodes) }
            let previous = nodes.map(\.layoutResult)
            nodes[1].layoutStyle.visibility = .excluded
            #expect(LayoutSolver.measure(nodes[0], proposal: .init()).size == LayoutSize())
            nodes[1].layoutStyle.visibility = .visible
            nodes[1].desired = LayoutSize(width: 57, height: 12)
            let fresh = rebuild(nodes)
            let expected = LayoutSolver.measure(fresh[0], proposal: .init())
            #expect(LayoutSolver.measure(nodes[0], proposal: .init()) == expected)
            #expect(nodes.map(\.layoutResult) == previous)
            layout(nodes)
            layout(fresh)
            #expect(nodes.map(\.layoutResult) == fresh.map(\.layoutResult))
        }
    }

    @Test func attachedStyleEditsUseCurrentPercentageBasesAndReleaseOldLimits() {
        let nodes = mount([[1, 2], [], []])
        let row = nodes[0]
        row.layoutStyle = LayoutStyle(flow: .row, padding: LayoutInsets(right: 5, left: 5), gap: 1)
        row.layoutStyle.columnGap = 7
        nodes[1].layoutStyle.width = .percent(0.75)
        nodes[1].layoutStyle.maxWidth = .percent(0.5)
        nodes[1].layoutStyle.aspectRatio = 2
        nodes[1].layoutStyle.offsets.left = .points(3)
        for width in [110.0, 210.0] {
            layout(nodes, proposal: LayoutProposal(width: LayoutAxis(definite: width)))
            let half = (width - 10) / 2
            #expect(nodes[1].layoutResult?.frame.x == 8)
            #expect(nodes[1].layoutResult?.frame.size == LayoutSize(width: half, height: half / 2))
            #expect(nodes[2].layoutResult?.frame.x == 5 + half + 7)
        }
        nodes[1].isHidden = true
        nodes[1].layoutStyle = LayoutStyle(width: .points(20))
        row.layoutStyle = LayoutStyle(flow: .row)
        layout(nodes)
        #expect(nodes[2].layoutResult?.frame.x == 0)
        nodes[1].isHidden = false
        layout(nodes)
        #expect(nodes[1].layoutResult?.frame.x == 0)
        #expect(nodes[2].layoutResult?.frame.x == 20)
        #expect(nodes[1].layoutStyle == LayoutStyle(width: .points(20)))
    }

    @Test func interveningQueriesPreserveDirtyContributionsAndRecheckInputs() {
        let nodes = mount([[1, 2], [3, 4], [], [], []])
        nodes[0].layoutStyle.flow = .row
        nodes[1].layoutStyle.width = .percent(0.5)
        nodes[1].layoutStyle.alignItems = .stretch
        nodes[1].layoutStyle.justifyContent = .spaceAround
        nodes[3].layoutStyle.padding = LayoutInsets(top: 2, bottom: 3)
        let initial = LayoutProposal(
            width: LayoutAxis(definite: 160), height: LayoutAxis(definite: 104))
        layout(nodes, proposal: initial)
        nodes[3].desired = LayoutSize(width: 90, height: 12)
        func check(_ proposal: LayoutProposal, commit: Bool) {
            let before = nodes.map(\.layoutResult)
            let fresh = rebuild(nodes)
            layout(fresh, proposal: proposal)
            let expected = fresh.map(\.layoutResult)
            let metrics = LayoutSolver.measure(nodes[0], proposal: proposal)
            #expect(metrics.size == expected[0]?.frame.size)
            #expect(metrics.firstBaseline == expected[0]?.firstBaseline)
            #expect(metrics.lastBaseline == expected[0]?.lastBaseline)
            #expect(nodes.map(\.layoutResult) == before)
            let calls = nodes.map { $0.offers.count }
            #expect(LayoutSolver.measure(nodes[0], proposal: proposal) == metrics)
            #expect(nodes.map { $0.offers.count } == calls)
            if commit {
                let changed = layout(nodes, proposal: proposal)
                #expect(changed.sorted() == nodes.indices.filter { before[$0] != expected[$0] })
                #expect(nodes.map(\.layoutResult) == expected)
                #expect(nodes.map { $0.offers.count } == calls)
            }
        }
        check(initial, commit: false)
        nodes[3].desired = LayoutSize(width: 90, height: 14)
        check(initial, commit: false)
        nodes[4].desired = LayoutSize(width: 45, height: 23)
        check(initial, commit: true)
        var proposal = initial
        proposal.environmentRevision = 1
        check(proposal, commit: true)
        proposal.direction = .rightToLeft
        check(proposal, commit: true)
        for i in 0..<80 {
            proposal.width = LayoutAxis(definite: 91 + Double(i) / 8)
            check(proposal, commit: i.isMultiple(of: 7))
        }
        check(initial, commit: true)
    }

    @Test func gridQueriesKeepIntrinsicAndAssignedBaselinesDistinct() {
        let nodes = mount([[1, 2], [3], [], []])
        nodes[0].layoutStyle.grid = LayoutGrid(columns: [.auto, .fraction(1)], rows: [.auto])
        nodes[0].layoutStyle.alignItems = .stretch
        nodes[0].layoutStyle.alignContent = .stretch
        nodes[1].layoutStyle.alignItems = .stretch
        nodes[1].layoutStyle.justifyContent = .end
        nodes[2].layoutStyle.alignSelf = .lastBaseline
        for axis in [
            LayoutAxis(available: .minContent), .init(available: .maxContent),
            .init(definite: 120), .init(definite: 75), .init(),
        ] {
            let proposal = LayoutProposal(width: axis, height: LayoutAxis(definite: 42))
            let before = nodes.map(\.layoutResult)
            let fresh = rebuild(nodes)
            layout(fresh, proposal: proposal)
            let metrics = LayoutSolver.measure(nodes[0], proposal: proposal)
            #expect(metrics.firstBaseline == fresh[0].layoutResult?.firstBaseline)
            #expect(metrics.lastBaseline == fresh[0].layoutResult?.lastBaseline)
            #expect(nodes.map(\.layoutResult) == before)
            layout(nodes, proposal: proposal)
            #expect(nodes.map(\.layoutResult) == fresh.map(\.layoutResult))
        }
    }

    @Test func sizingIsIndependentOfPlacementAndCleanPassSkipsChildren() {
        let nodes = mount([[1], []])
        nodes[0].layoutStyle.padding = LayoutInsets(top: 3, right: 4, left: 5)
        let wide = LayoutProposal(width: LayoutAxis(available: .limited(80)))
        let narrow = LayoutProposal(width: LayoutAxis(available: .limited(40)))
        let metrics = LayoutSolver.measure(nodes[0], proposal: wide)
        #expect(metrics.size == LayoutSize(width: 54, height: 15))
        #expect(metrics.firstBaseline == 11)
        #expect(nodes.allSatisfy { $0.layoutResult == nil })
        #expect(Set(layout(nodes, proposal: wide)) == [0, 1])
        #expect(nodes[1].offers.count == 1)
        let before = nodes.map(\.layoutResult)
        let measured = LayoutSolver.measure(nodes[0], proposal: narrow)
        #expect(measured.size == LayoutSize(width: 40, height: 27))
        #expect(measured.lastBaseline == 25)
        #expect(nodes[1].offers.last?.maxWidth == 31)
        #expect(nodes.map(\.layoutResult) == before)
        #expect(layout(nodes, proposal: wide).isEmpty)
        #expect(nodes[1].offers.count == 2)
        #expect(layout(nodes, proposal: narrow).count == 2)
        #expect(nodes[1].offers.count == 2)
        for node in nodes { node.evictLayoutCache() }
        #expect(layout(nodes, proposal: narrow).isEmpty)
        #expect(nodes[1].offers.count == 3)
    }

    @Test(arguments: [1, 3, 6])
    func nestedStretchMeasuresOncePerChangedCrossSize(depth: Int) {
        let nodes = mount((0..<depth).map { [$0 + 1] } + [[]])
        for node in 0..<depth {
            nodes[node].layoutStyle.alignItems = .stretch
        }
        for width in [120.0, 90] {
            for node in nodes { node.offers = [] }
            let proposal = LayoutProposal(width: LayoutAxis(definite: width))
            layout(nodes, proposal: proposal)
            let probes = nodes[depth].offers
            #expect(probes.count == 1)
            #expect(probes.last?.minWidth == width && probes.last?.maxWidth == width)
            #expect(nodes[depth].layoutResult?.frame.size.width == width)
            #expect(layout(nodes, proposal: proposal).isEmpty)
        }
    }

    @Test(arguments: [1, 4, 8])
    func wrappedStretchKeepsBothBoundedProposals(depth: Int) {
        let nodes = mount((0..<depth).map { [$0 + 1] } + [[]])
        for node in 0..<depth {
            nodes[node].layoutStyle.flow = .row
            nodes[node].layoutStyle.wrap = .wrap
            nodes[node].layoutStyle.alignItems = .stretch
            nodes[node].layoutStyle.alignContent = .stretch
        }
        let proposal = LayoutProposal(height: LayoutAxis(definite: 20))
        for width in [10.0, 14] {
            nodes[depth].desired = LayoutSize(width: width, height: 20)
            for node in nodes { node.offers = [] }
            layout(nodes, proposal: proposal)
            let probes = nodes[depth].offers
            #expect(probes.count == 2)
            #expect(probes.first?.maxHeight == 20)
            #expect(probes.first?.hasTightHeight == false)
            #expect(probes.last?.minHeight == 20 && probes.last?.hasTightHeight == true)
            #expect(nodes[depth].layoutResult?.frame.size == nodes[depth].desired)
        }
    }

    @Test func resolvedGridTracksMeasureOnlyFinalAssignments() {
        let nodes = mount([[1, 2], [], []])
        nodes[0].layoutStyle = LayoutStyle(width: .points(200), height: .points(80))
        nodes[0].layoutStyle.grid = LayoutGrid(
            columns: [.fixed(30), .percent(0.25), .fraction(1)],
            rows: [.percent(0.5), .fraction(1)])
        nodes[0].layoutStyle.alignItems = .stretch
        nodes[1].layoutStyle.gridColumn = LayoutPlacement(start: 0, span: 2)
        nodes[1].layoutStyle.gridRow = LayoutPlacement(start: 0)
        nodes[2].layoutStyle.gridColumn = LayoutPlacement(start: 2)
        nodes[2].layoutStyle.gridRow = LayoutPlacement(start: 0, span: 2)
        layout(nodes)
        #expect(nodes[1].offers.count == 1)
        #expect(nodes[2].offers.count == 1)
        #expect(nodes[1].layoutResult?.frame.size == LayoutSize(width: 80, height: 40))
        #expect(nodes[2].layoutResult?.frame.size == LayoutSize(width: 120, height: 80))
        #expect(nodes[2].layoutResult?.frame.x == 80)
    }

    @Test func singleLineStretchRespectsMarginsLimitsAndOverrides() {
        let nodes = mount([[1, 2, 3], [], [], []])
        nodes[0].layoutStyle = LayoutStyle(
            flow: .row, width: .points(200), height: .points(80),
            padding: LayoutInsets(top: 6, bottom: 4))
        nodes[0].layoutStyle.alignItems = .stretch
        nodes[1].layoutStyle.margin = LayoutInsets(top: 3, bottom: 5)
        nodes[1].layoutStyle.maxHeight = .percent(0.5)
        nodes[2].layoutStyle.alignSelf = .start
        nodes[3].layoutStyle.height = .points(18)
        layout(nodes)
        #expect(nodes[1].offers.count == 1)
        #expect(
            nodes[1].offers.first?.minHeight == 35 && nodes[1].offers.first?.hasTightHeight == true)
        #expect(nodes[1].layoutResult?.frame.y == 9)
        #expect(nodes[2].layoutResult?.frame.size.height == 12)
        #expect(nodes[3].layoutResult?.frame.size.height == 18)
        nodes[1].layoutStyle.maxHeight = .auto
        layout(nodes)
        #expect(nodes[1].layoutResult?.frame.size.height == 62)
    }

    @Test func deferredBasisAndDefiniteStretchKeepOneProposalAfterShrink() {
        let nodes = mount([[1, 2], [3], [], []])
        nodes[0].layoutStyle = LayoutStyle(flow: .row, width: .points(80), height: .points(40))
        nodes[0].layoutStyle.alignItems = .stretch
        nodes[1].layoutStyle.width = .points(80)
        nodes[1].layoutStyle.shrink = 1
        nodes[2].layoutStyle.width = .points(20)
        nodes[3].layoutStyle.width = .points(20)
        layout(nodes)
        #expect(nodes[1].layoutResult?.frame.size == LayoutSize(width: 60, height: 40))
        #expect(nodes[3].offers.count == 1)
        nodes[3].layoutStyle.width = .points(25)
        #expect(layout(nodes) == [3])
        let results = nodes.map(\.layoutResult)
        for node in nodes { node.evictLayoutCache() }
        layout(nodes)
        #expect(nodes.map(\.layoutResult) == results)
    }

    @Test func measuredLeafPlacementTracksInsetsVisibilityAndOutOfFlowChildren() {
        let nodes = mount([[1], [], []])
        nodes[0].layoutStyle.visibility = .hidden
        let initial = layout(nodes)
        #expect(initial.sorted() == [0, 1])
        #expect(nodes[1].layoutResult?.visibility == .hidden)
        #expect(nodes[1].layoutResult?.firstBaseline == 8)
        #expect(nodes[1].layoutResult?.lastBaseline == 10)
        nodes[1].layoutStyle.border = LayoutInsets(top: 2)
        nodes[1].layoutStyle.padding = LayoutInsets(top: 3)
        layout(nodes)
        #expect(nodes[1].layoutResult?.contentInsets.top == 5)
        #expect(nodes[1].layoutResult?.firstBaseline == 13)

        nodes[1].layoutStyle = LayoutStyle(width: .points(10), height: .points(10))
        nodes[2].layoutStyle.position = .absolute
        nodes[2].layoutStyle.width = .points(20)
        nodes[1].addArrangedSubview(nodes[2])
        #expect(layout(nodes).sorted() == [0, 1, 2])
        #expect(nodes[2].layoutResult?.visibility == .hidden)
        #expect(nodes[1].layoutResult?.overflow.right == 10)
        nodes[1].removeArrangedSubview(nodes[2])
        #expect(layout(nodes).sorted() == [0, 1])
        #expect(nodes[1].layoutResult?.overflow == LayoutInsets())
        #expect(nodes[1].layoutResult?.firstBaseline == 8)
    }

    @Test func translationPreservesLocalResultsAndRemeasuresOnlyTheEditedLeaf() {
        let nodes = mount([[1, 2], [], [3], []])
        nodes[0].layoutStyle.flow = .row
        layout(nodes)
        let previous = nodes[3].layoutResult
        nodes[1].desired = LayoutSize(width: 66, height: 12)
        #expect(Set(layout(nodes)) == [0, 1, 2])
        #expect(nodes[2].layoutResult?.frame.x == 66)
        #expect(nodes[3].layoutResult == previous)
        #expect(nodes[3].offers.count == 1)
        #expect(nodes[1].offers.count == 2)
    }

    @Test func resumingAnEditedRootChecksTheOriginalInputAfterQueries() {
        let nodes = mount([[1, 2], [], []])
        nodes[0].layoutStyle.alignItems = .stretch
        var key = LayoutProposal(width: LayoutAxis(definite: 80))
        checkBatch(nodes, offer: key)
        for width in [80.0, 80.0.nextUp, 80.0, 64.0, 80.0] {
            let previous = nodes.map(\.layoutResult)
            let size = nodes[1].desired
            nodes[1].desired = LayoutSize(width: size.width, height: size.height + 1)
            _ = LayoutSolver.measure(
                nodes[0], proposal: LayoutProposal(width: LayoutAxis(definite: 30)))
            #expect(nodes.map(\.layoutResult) == previous)
            key.width = LayoutAxis(definite: width)
            checkBatch(nodes, offer: key)
            #expect(nodes[2].layoutResult?.frame.size.width == width)
        }
        nodes[1].baseline += 1
        nodes[2].offers = []
        key.environmentRevision += 1
        checkBatch(nodes, offer: key)
        #expect(!nodes[2].offers.isEmpty)
    }

    @Test func definiteLeafBoundsReuseOnlyEquivalentMeasurements() {
        let nodes = mount([[]])
        let leaf = nodes[0]
        leaf.layoutStyle.padding = LayoutInsets(top: 3, right: 2, bottom: 5, left: 1)
        var offer = LayoutProposal(width: LayoutAxis(definite: 60))
        let initial = LayoutSolver.measure(leaf, proposal: offer)
        offer.width = LayoutAxis(minimum: 40, available: .limited(120), definite: 60)
        #expect(LayoutSolver.measure(leaf, proposal: offer) == initial)
        layout(nodes, proposal: offer)
        #expect(leaf.offers.count == 1)
        #expect(leaf.layoutResult?.lastBaseline == initial.lastBaseline)
        offer.width = LayoutAxis(definite: 60)
        #expect(layout(nodes, proposal: offer).isEmpty)
        #expect(leaf.offers.count == 1)
        offer.width = LayoutAxis(definite: 60.0.nextUp)
        layout(nodes, proposal: offer)
        #expect(leaf.layoutResult?.frame.size.width == 60.0.nextUp)
        offer.direction = .rightToLeft
        layout(nodes, proposal: offer)
        offer.environmentRevision = 1
        layout(nodes, proposal: offer)
        #expect(leaf.offers.count == 4)
        leaf.layoutStyle.width = .percent(0.5)
        for base in [120.0, 122.0] {
            offer.width = LayoutAxis(percentageBase: base)
            layout(nodes, proposal: offer)
            #expect(leaf.layoutResult?.frame.size.width == base / 2)
        }
        #expect(leaf.offers.count == 6)
    }

    @Test func proposalsPreserveIntrinsicQueriesDefiniteBasesAndEnvironment() {
        let nodes = mount([[1], []])
        nodes[1].layoutStyle.width = .percent(0.5)
        for space in [LayoutSpace.minContent, .maxContent, .unbounded] {
            let offer = LayoutProposal(width: LayoutAxis(available: space))
            #expect(
                LayoutSolver.measure(nodes[0], proposal: offer).size.width
                    == (space == .minContent ? 0 : 45))
            #expect(nodes[1].offers.last?.maxWidth == (space == .minContent ? 0 : .infinity))
        }
        var offer = LayoutProposal(width: LayoutAxis(definite: 80))
        layout(nodes, proposal: offer)
        #expect(nodes[1].layoutResult?.frame.size.width == 40)
        #expect(nodes[1].offers.last?.minWidth == 40 && nodes[1].offers.last?.hasTightWidth == true)
        offer.width = LayoutAxis(minimum: 60, available: .limited(140), definite: 200)
        offer.direction = .rightToLeft
        layout(nodes, proposal: offer)
        #expect(nodes[1].layoutResult?.frame.x == 70)
        offer.environmentRevision += 1
        #expect(layout(nodes, proposal: offer).isEmpty)
        #expect(nodes[1].offers.count == 5)
    }

    @Test func viewsMatchFreshSolvesThroughMovesAndPartialEviction() {
        let nodes = mount([[1, 2], [3, 4], [5], [], [], []])
        nodes[0].layoutStyle = LayoutStyle(flow: .row, gap: 5)
        nodes[1].layoutStyle.width = .percent(0.5)
        nodes[2].layoutStyle.width = .percent(0.5)
        var proposal = LayoutProposal(width: LayoutAxis(definite: 128))
        func check() {
            let before = nodes.map(\.layoutResult)
            let changed = layout(nodes, proposal: proposal)
            let fresh = rebuild(nodes)
            layout(fresh, proposal: proposal)
            let results = fresh.map(\.layoutResult)
            #expect(nodes.map(\.layoutResult) == results)
            #expect(changed.sorted() == before.indices.filter { before[$0] != results[$0] })
        }
        check()
        nodes[2].replaceArrangedSubviews(with: [nodes[4], nodes[5]])
        check()
        nodes[4].evictLayoutCache()
        nodes[4].desired = LayoutSize(width: 70, height: 28)
        check()
        nodes[1].layoutStyle.padding = LayoutInsets(top: 5, left: 3)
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
        let nodes = mount([Array(1...count)] + Array(repeating: [], count: count))
        nodes[0].layoutStyle = LayoutStyle(flow: .row, width: .points(8192), height: .points(16))
        for index in 1...count {
            nodes[index].layoutStyle = LayoutStyle(width: .points(16), height: .points(16))
        }
        layout(nodes)
        for index in [1, count] {
            for node in nodes { node.offers = [] }
            nodes[index].layoutStyle.width = .points(24)
            let changed = layout(nodes)
            #expect(changed.sorted() == Array(index...count))
            #expect(measured(nodes) == [index])

            #expect(layout(nodes).isEmpty)
        }
    }

    @Test(arguments: [16, 64, 256])
    func stretchedLinesMatchFreshAssignmentsAcrossShrink(count: Int) {
        let nodes = mount([Array(1...count)] + Array(repeating: [], count: count))
        nodes[0].layoutStyle = LayoutStyle(flow: .row)
        nodes[0].layoutStyle.alignItems = .stretch
        for child in nodes.dropFirst() {
            child.layoutStyle = LayoutStyle(width: .points(16))
            child.layoutStyle.shrink = 1
        }
        func check(_ width: Double, height: Double = 20) {
            let proposal = LayoutProposal(
                width: LayoutAxis(definite: width), height: LayoutAxis(definite: height))
            let old = nodes.map(\.layoutResult)
            let fresh = rebuild(nodes)
            layout(fresh, proposal: proposal)
            let expected = fresh.map(\.layoutResult)
            #expect(
                layout(nodes, proposal: proposal).sorted()
                    == nodes.indices.filter { old[$0] != expected[$0] })
            #expect(nodes.map(\.layoutResult) == expected)
        }
        let width = Double(count * 16 + 12)
        check(width)
        nodes[2].layoutStyle.width = .points(21)
        check(width)
        nodes[1].layoutStyle.width = .points(32)
        check(width)
        nodes[count].layoutStyle.minWidth = .points(18)
        check(width)
        nodes[1].layoutStyle.width = .points(12)
        check(width)
        nodes[2].layoutStyle.width = .points(17)
        check(width)
        check(width - 44)
        check(width + 50, height: 32)
        nodes[0].layoutStyle.reverse = true
        check(width)
    }

    @Test func fixedSuffixRecoversAnEvictedAssignmentAndPreservesOverflowOnResize() {
        let nodes = mount([[1, 2, 3, 4], [], [], [], []])
        nodes[0].layoutStyle = LayoutStyle(flow: .row, gap: 0.3)
        for node in nodes.dropFirst() {
            node.layoutStyle = LayoutStyle(width: .points(11.1), height: .points(15))
        }
        nodes[4].layoutStyle.visibility = .hidden
        func check(_ width: Double) {
            let proposal = LayoutProposal(
                width: LayoutAxis(definite: width), height: LayoutAxis(definite: 20))
            let old = nodes.map(\.layoutResult)
            let fresh = rebuild(nodes)
            layout(fresh, proposal: proposal)
            let expected = fresh.map(\.layoutResult)
            #expect(
                layout(nodes, proposal: proposal).sorted()
                    == nodes.indices.filter { old[$0] != expected[$0] })
            #expect(nodes.map(\.layoutResult) == expected)
        }
        check(90)
        nodes[3].evictLayoutCache()
        nodes[1].layoutStyle.width = .points(33.7)
        check(90)
        check(48)
    }

    @Test func changingOnlyCrossSizeSkipsFixedLineSuffixAndStillPublishesOverflow() {
        let count = 256
        let nodes = mount([Array(1...count)] + Array(repeating: [], count: count))
        nodes[0].layoutStyle = LayoutStyle(width: .points(24), height: .points(4096))
        for i in 1...count {
            nodes[i].layoutStyle = LayoutStyle(width: .points(16), height: .points(16))
        }
        layout(nodes)
        nodes[1].layoutStyle.width = .points(32)
        #expect(layout(nodes).sorted() == [0, 1])
        #expect(nodes[0].layoutResult?.overflow.right == 8)
        nodes[1].layoutStyle.width = .points(20)
        #expect(layout(nodes).sorted() == [0, 1])
        #expect(nodes[0].layoutResult?.overflow == LayoutInsets())
        let results = nodes.map(\.layoutResult)
        for node in nodes { node.evictLayoutCache() }
        layout(nodes)
        #expect(nodes.map(\.layoutResult) == results)
    }

    @Test(arguments: [LayoutFlow.row, .column])
    func fixedLinesMatchFreshPlacementAcrossDependencyChanges(flow: LayoutFlow) {
        let nodes = mount([[1, 2, 3, 4], [], [], [], []])
        nodes[0].layoutStyle = LayoutStyle(
            flow: flow, width: .points(100), height: .points(100), gap: 0.1)
        for i in 1...4 {
            nodes[i].layoutStyle = LayoutStyle(width: .percent(0.17), height: .points(15))
        }
        layout(nodes)
        func check(_ index: Int, _ edit: (inout LayoutStyle) -> Void) {
            let before = nodes.map(\.layoutResult)
            edit(&nodes[index].layoutStyle)
            let changed = layout(nodes)
            let fresh = rebuild(nodes)
            layout(fresh)
            let expected = fresh.map(\.layoutResult)
            #expect(nodes.map(\.layoutResult) == expected)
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
        let nodes = mount([[1, 2, 3, 4, 5], [], [], [], [], []])
        nodes[0].layoutStyle.flow = flow
        nodes[0].layoutStyle.wrap = .wrap
        nodes[0].layoutStyle.columnGap = 0.1
        nodes[0].layoutStyle.rowGap = 0.3
        for i in 1...5 {
            nodes[i].desired = LayoutSize(width: 20.1 + Double(i), height: 11.4 + Double(i))
        }
        var offer = LayoutProposal(
            width: LayoutAxis(definite: 100), height: LayoutAxis(definite: 100))
        func check() {
            for node in nodes { node.offers = [] }
            let previous = nodes.map(\.layoutResult)
            let changed = layout(nodes, proposal: offer)
            let fresh = rebuild(nodes)
            layout(fresh, proposal: offer)
            let expected = fresh.map(\.layoutResult)
            #expect(nodes.map(\.layoutResult) == expected)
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
            #expect(measured(nodes).isEmpty)
        }
        nodes[2].desired = LayoutSize(width: 12, height: 18)
        check()
        #expect(measured(nodes) == [2])
        offer.environmentRevision += 1
        check()
        #expect(measured(nodes).count == 5)
        offer.width = LayoutAxis(definite: 17)
        offer.height = LayoutAxis(definite: 27)
        check()
        nodes[2].layoutStyle.width = .percent(0.75)
        nodes[2].layoutStyle.minHeight = .percent(0.25)
        check()
        offer.width = LayoutAxis(definite: 65)
        offer.height = LayoutAxis(definite: 80)
        check()
        offer.direction = .rightToLeft
        check()
    }

    @Test(arguments: [LayoutFlow.row, .column])
    func definiteFlexResizesMatchFreshProposalsAndChanges(flow: LayoutFlow) {
        let nodes = mount([[1, 2, 3], [4, 5], [], [], [], []])
        let row = flow == .row
        for parent in [0, 1] {
            nodes[parent].layoutStyle.flow = flow
            nodes[parent].layoutStyle.alignItems = .stretch
            nodes[parent].layoutStyle.gap = 0.25
        }
        for i in 1...5 {
            nodes[i].layoutStyle.grow = Double(i) / 8
            nodes[i].layoutStyle.shrink = 0.75
            let preferred: LayoutLength = i == 2 ? .points(90) : .percent(Double(i) / 9)
            if row {
                nodes[i].layoutStyle.width = preferred
            } else {
                nodes[i].layoutStyle.height = preferred
            }
        }
        if row {
            nodes[2].layoutStyle.minWidth = .percent(0.2)
            nodes[1].layoutStyle.maxWidth = .points(32)
        } else {
            nodes[2].layoutStyle.minHeight = .percent(0.2)
            nodes[1].layoutStyle.maxHeight = .points(32)
        }
        var offer = LayoutProposal(
            width: LayoutAxis(definite: 40), height: LayoutAxis(definite: 40))
        func check(_ extent: Double, query: Bool = false) {
            if row {
                offer.width = LayoutAxis(definite: extent)
            } else {
                offer.height = LayoutAxis(definite: extent)
            }
            let previous = nodes.map(\.layoutResult)
            for node in nodes { node.offers = [] }
            let fresh = rebuild(nodes)
            layout(fresh, proposal: offer)
            let expected = fresh.map(\.layoutResult)
            if query {
                let metrics = LayoutSolver.measure(nodes[0], proposal: offer)
                #expect(metrics.firstBaseline == expected[0]?.firstBaseline)
                #expect(metrics.lastBaseline == expected[0]?.lastBaseline)
                #expect(nodes.map(\.layoutResult) == previous)
            }
            let changed = layout(nodes, proposal: offer)
            #expect(nodes.map(\.layoutResult) == expected)
            #expect(changed.sorted() == previous.indices.filter { previous[$0] != expected[$0] })
            for id in measured(nodes) {
                #expect(nodes[id].offers == fresh[id].offers)
            }
        }
        check(144)
        for extent in [99.75, 126.5, 48, 0, 301, 74] {
            check(extent)
        }
        check(139, query: true)
        nodes[2].desired = LayoutSize(width: 80, height: 19)
        check(117)
        nodes[1].layoutStyle.basis = .points(28)
        check(106)
        check(132)
        nodes[0].replaceArrangedSubviews(with: [nodes[2], nodes[1], nodes[3]])
        check(151)
        nodes[3].evictLayoutCache()
        check(143)
        offer.environmentRevision += 1
        check(115)
        offer.direction = .rightToLeft
        check(141)
    }

    @Test func fixedSubtreeDiscardsOnlyUnusedBounds() {
        let nodes = mount([[1], [2], []])
        nodes[0].layoutStyle.width = .points(80)
        nodes[1].layoutStyle.width = .percent(0.5)
        nodes[2].layoutStyle.width = .percent(0.5)
        for limit in [100.0, 130, 90, 50, 140] {
            let offer = LayoutProposal(width: LayoutAxis(available: .limited(limit)))
            let fresh = rebuild(nodes)
            layout(fresh, proposal: offer)
            let changed = layout(nodes, proposal: offer)
            #expect(nodes.map(\.layoutResult) == fresh.map(\.layoutResult))
            if limit == 130 || limit == 90 {
                #expect(changed.isEmpty)
                #expect(measured(nodes).isEmpty)
            }
            for node in nodes { node.offers = [] }
        }
    }

    @Test func fixedRowResizeSkipsChildrenUntilAnEditIntroducesAPercentage() {
        let nodes = mount([[1, 2], [], []])
        nodes[0].layoutStyle.flow = .row
        nodes[1].layoutStyle.width = .points(20)
        nodes[2].layoutStyle.width = .points(30)
        var offer = LayoutProposal(
            width: LayoutAxis(definite: 70), height: LayoutAxis(definite: 50))
        layout(nodes, proposal: offer)
        let copy = rebuild(nodes)
        for node in nodes { node.offers = [] }
        offer.width = LayoutAxis(definite: 60)
        #expect(layout(nodes, proposal: offer) == [0])
        #expect(measured(nodes).isEmpty)
        nodes[1].layoutStyle.minWidth = .percent(0.5)
        layout(nodes, proposal: offer)
        for width in [74.0, 80, 44] {
            offer.width = LayoutAxis(definite: width)
            layout(nodes, proposal: offer)
            #expect(nodes[2].layoutResult?.frame.x == width / 2)
        }
        layout(copy, proposal: offer)
        #expect(copy[2].layoutResult?.frame.x == 20)
        #expect(copy[0].layoutResult?.overflow.right == 6)
    }

    @Test func fixedRowResizeReusesPublishedChildrenAndPreservesDescendantOverflow() {
        let nodes = mount([[1], [2, 3], [], [], []])
        for parent in [0, 1] { nodes[parent].layoutStyle.flow = .row }
        nodes[1].layoutStyle.grow = 1
        nodes[1].layoutStyle.basis = .points(0)
        nodes[1].layoutStyle.height = .points(20)
        nodes[1].layoutStyle.gap = 2
        nodes[2].layoutStyle.width = .points(16)
        nodes[3].layoutStyle.width = .points(24)
        nodes[3].layoutStyle.height = .points(26)
        func offer(_ width: Double) -> LayoutProposal {
            LayoutProposal(width: LayoutAxis(definite: width), height: LayoutAxis(definite: 20))
        }
        layout(nodes, proposal: offer(60))
        let published = nodes.map(\.layoutResult)
        #expect(LayoutSolver.measure(nodes[0], proposal: offer(30)).size.width == 30)
        #expect(nodes.map(\.layoutResult) == published)
        #expect(layout(nodes, proposal: offer(30)).sorted() == [0, 1])
        #expect(nodes[1].layoutResult?.overflow == LayoutInsets(right: 12, bottom: 6))
        layout(nodes, proposal: offer(60))
        #expect(nodes[1].layoutResult?.overflow == LayoutInsets(bottom: 6))

        // A grandchild extends beyond the last sibling even though it still
        // fits inside the row at the originally published width.
        nodes[2].addArrangedSubview(nodes[4])
        nodes[4].layoutStyle.width = .points(54)
        layout(nodes, proposal: offer(60))
        layout(nodes, proposal: offer(48))
        #expect(nodes[1].layoutResult?.overflow.right == 6)
        nodes[0].layoutStyle.visibility = .hidden
        layout(nodes, proposal: offer(35))
        #expect(nodes.allSatisfy { $0.layoutResult?.visibility == .hidden })
    }

    @Test func fixedColumnResizeRecoversClampedBaselines() {
        let nodes = mount([[1], [2, 3], [], []])
        for parent in [0, 1] { nodes[parent].layoutStyle.flow = .column }
        nodes[1].layoutStyle.grow = 1
        nodes[1].layoutStyle.basis = .points(0)
        nodes[1].layoutStyle.width = .points(20)
        nodes[2].layoutStyle.height = .points(16)
        nodes[3].layoutStyle.height = .points(24)
        nodes[3].layoutStyle.width = .points(26)
        for height in [5.0, 60, 28, 40] {
            let offer = LayoutProposal(
                width: LayoutAxis(definite: 20), height: LayoutAxis(definite: height))
            layout(nodes, proposal: offer)
            #expect(nodes[1].layoutResult?.firstBaseline == min(height, 8))
            #expect(nodes[1].layoutResult?.lastBaseline == min(height, 38))
            #expect(nodes[1].layoutResult?.overflow == LayoutInsets(right: 6, bottom: 40 - height))
        }
    }

    private func checkBatch(_ nodes: [Probe], offer: LayoutProposal = .init()) {
        let previous = nodes.map(\.layoutResult)
        let fresh = rebuild(nodes)
        layout(fresh, proposal: offer)
        let expected = fresh.map(\.layoutResult)
        let delivered = layout(nodes, proposal: offer)
        #expect(nodes.map(\.layoutResult) == expected)
        #expect(delivered.sorted() == previous.indices.filter { previous[$0] != expected[$0] })
        #expect(layout(nodes, proposal: offer).isEmpty)
    }

    @Test func retainedColumnsStillStretchCellsToANewRowHeight() {
        let nodes = mount([[1, 2], [], []])
        nodes[0].layoutStyle.grid = LayoutGrid(
            columns: [.maxContent, .fraction(1)], rows: [.fraction(1)])
        nodes[0].layoutStyle.alignItems = .stretch
        var key = LayoutProposal(width: LayoutAxis(definite: 240), height: LayoutAxis(definite: 80))
        checkBatch(nodes, offer: key)
        let width = nodes[1].layoutResult?.frame.size.width
        nodes[1].offers = []
        key.height = LayoutAxis(definite: 160)
        checkBatch(nodes, offer: key)
        #expect(nodes[1].layoutResult?.frame.size.width == width)
        #expect(nodes[1].layoutResult?.frame.size.height == 160)
        #expect(nodes[1].offers.allSatisfy { $0.maxWidth == width })
    }

    @Test func heightAndBaselineEditsRespectGridColumnDependencies() {
        let nodes = mount([[1, 2, 3, 4], [], [], [], []])
        let root = nodes[0]
        root.layoutStyle.grid = LayoutGrid(
            columns: [.maxContent, .fraction(1)], rows: [.auto, .fraction(1)])
        root.layoutStyle.alignItems = .firstBaseline
        nodes[3].layoutStyle.gridColumn = LayoutPlacement(span: 2)
        var key = LayoutProposal(width: LayoutAxis(definite: 240), height: LayoutAxis(definite: 80))
        checkBatch(nodes, offer: key)
        let width = nodes[1].layoutResult?.frame.size.width
        for node in nodes { node.offers = [] }
        key.height = LayoutAxis(definite: 160)
        checkBatch(nodes, offer: key)
        #expect(measured(nodes).isEmpty)
        nodes[2].baseline = 11
        checkBatch(nodes, offer: key)
        #expect(measured(nodes) == [2])
        #expect(nodes[1].layoutResult?.frame.size.width == width)
        nodes[3].desired = LayoutSize(width: 180, height: 21)
        checkBatch(nodes, offer: key)
        nodes[1].desired = LayoutSize(width: 90, height: 12)
        checkBatch(nodes, offer: key)
        #expect(nodes[1].layoutResult?.frame.size.width != width)
    }

    @Test func fixedBranchesPassBaselineChangesAndOnlyVisibleOverflow() {
        let nodes = mount([[1], [2, 3, 4], [5], [6], [7], [], [], []])
        for i in 0...4 {
            nodes[i].layoutStyle = LayoutStyle(
                flow: .row, width: .points(i < 2 ? 120 : 40), height: .points(24))
        }
        nodes[1].layoutStyle.alignItems = .firstBaseline
        nodes[3].layoutStyle.overflow = .clip
        for i in 5...7 { nodes[i].layoutStyle.width = .points(40) }
        layout(nodes)

        // The fixed children keep their extents. Only the baseline
        // changes, so the other row must move within the shared parent.
        nodes[7].baseline = 10
        nodes[5].baseline = 11
        checkBatch(nodes)
        #expect(nodes[3].layoutResult?.frame.y == 3)
        #expect(nodes[0].layoutResult?.firstBaseline == 11)

        nodes[6].layoutStyle.width = .points(156)
        nodes[7].layoutStyle.width = .points(62)
        checkBatch(nodes)
        #expect(nodes[3].layoutResult?.overflow.right == 116)
        #expect(nodes[0].layoutResult?.overflow.right == 22)
        nodes[7].layoutStyle.width = .points(40)
        nodes[6].layoutStyle.width = .points(160)
        checkBatch(nodes)
        #expect(nodes[0].layoutResult?.overflow.right == 0)
        nodes[3].layoutStyle.overflow = .visible
        nodes[5].baseline = 9
        checkBatch(nodes)
        #expect(nodes[0].layoutResult?.overflow.right == 80)
    }

    @Test func changingOneContributionReassignsOtherEditedBranchesOnlyOnce() {
        let nodes = mount([[1, 2, 3], [4], [5], [6], [7], [8], [9], [], [], []])
        nodes[0].layoutStyle.flow = .row
        for i in 1...3 {
            nodes[i].layoutStyle.shrink = 1
            nodes[i].layoutStyle.alignItems = .stretch
        }
        var offer = LayoutProposal(width: LayoutAxis(definite: 160))
        layout(nodes, proposal: offer)
        let previous = nodes.map(\.layoutResult)
        nodes[9].desired = LayoutSize(width: 48, height: 15)
        nodes[7].desired = LayoutSize(width: 42, height: 13)
        _ = LayoutSolver.measure(nodes[0], proposal: offer)
        #expect(nodes.map(\.layoutResult) == previous)
        // The middle branch now pushes all three into shrink. The old
        // leaf offers cannot supply the final placement.
        nodes[8].desired = LayoutSize(width: 120, height: 14)
        checkBatch(nodes, offer: offer)
        #expect((nodes[1].layoutResult?.frame.size.width ?? 160) < 42)
        nodes[7].layoutStyle.width = .percent(0.5)
        nodes[9].desired = LayoutSize(width: 52, height: 10)
        offer.width = LayoutAxis(definite: 220)
        offer.direction = .rightToLeft
        offer.environmentRevision += 1
        checkBatch(nodes, offer: offer)
    }

    @Test func isolatedChangeStopsAtStableContributionButPropagatesOverflow() {
        let nodes = mount([[1, 2], [3, 4], [], [], []])
        for index in nodes.indices {
            nodes[index].layoutStyle = LayoutStyle(
                flow: .row, width: .points(20), height: .points(16))
        }
        nodes[0].layoutStyle.width = .points(40)
        nodes[3].layoutStyle.width = .points(10)
        nodes[4].layoutStyle.width = .points(5)
        layout(nodes)
        nodes[4].layoutStyle.width = .points(8)
        #expect(layout(nodes) == [4])
        nodes[4].layoutStyle.width = .points(42)
        #expect(layout(nodes).sorted() == [0, 1, 4])
        #expect(nodes[0].layoutResult?.overflow.right == 12)
        nodes[3].layoutStyle.width = .points(8)
        nodes[1].layoutStyle.width = .points(25)
        layout(nodes)
        #expect(nodes[2].layoutResult?.frame.x == 25)
        #expect(nodes[0].layoutResult?.overflow.right == 10)
    }

    @Test func gridEditsRevalidateSpansAutoPlacementAndBaselines() {
        let nodes = mount([[1, 2, 3, 4, 5, 6], [], [], [], [], [], []])
        let root = nodes[0]
        root.layoutStyle.grid = LayoutGrid(
            columns: [.maxContent, .fraction(1), .auto],
            rows: [.auto], autoRow: .minContent)
        root.layoutStyle.alignItems = .firstBaseline
        root.layoutStyle.justifyItems = .stretch
        nodes[1].layoutStyle.gridColumn = LayoutPlacement(start: 0)
        nodes[1].layoutStyle.gridRow = LayoutPlacement(start: 0)
        nodes[3].layoutStyle.gridColumn = LayoutPlacement(span: 2)
        nodes[4].layoutStyle.gridRow = LayoutPlacement(span: 2)
        nodes[5].layoutStyle.alignSelf = .stretch
        nodes[6].layoutStyle.minHeight = .percent(0.75)
        func check(_ width: Double = 160) {
            let offer = LayoutProposal(width: LayoutAxis(definite: width))
            let before = nodes.map(\.layoutResult)
            let changed = layout(nodes, proposal: offer)
            let fresh = rebuild(nodes)
            layout(fresh, proposal: offer)
            let expected = fresh.map(\.layoutResult)
            #expect(nodes.map(\.layoutResult) == expected)
            #expect(changed.sorted() == before.indices.filter { before[$0] != expected[$0] })
        }
        check()
        nodes[2].baseline = 3
        check()
        nodes[1].desired = LayoutSize(width: 90, height: 20)
        check()
        check(110)
        nodes[3].layoutStyle.gridColumn = LayoutPlacement(start: 0, span: 2)
        nodes[3].layoutStyle.gridRow = LayoutPlacement(start: 2)
        check()
        root.insertSubview(nodes[6], at: 1)
        nodes[2].desired = LayoutSize(width: 110, height: 16)
        check()
        nodes[4].layoutStyle.visibility = .excluded
        check()
        nodes[4].layoutStyle.visibility = .visible
        check()
    }

    @Test func sharedTracksReuseContributionsButRemeasureReflowingCells() {
        let count = 32
        let nodes = mount([Array(1...(count * 3))] + Array(repeating: [], count: count * 3))
        nodes[0].layoutStyle.grid = LayoutGrid(columns: [.maxContent, .fraction(1), .fraction(1)])
        nodes[0].layoutStyle.columnGap = 8
        nodes[0].layoutStyle.height = .points(512)
        for index in 1...(count * 3) {
            nodes[index].desired = LayoutSize(width: index % 3 == 1 ? 88 : 180, height: 16)
        }
        let initial = LayoutProposal(width: LayoutAxis(definite: 400))
        layout(nodes, proposal: initial)
        for node in nodes { node.offers = [] }
        let wide = LayoutProposal(width: LayoutAxis(definite: 480))
        let changed = layout(nodes, proposal: wide)
        // The first cell stays at the origin. Later rows move upward as
        // the two fractional cells in each row now fit on a single line.
        #expect(changed.sorted() == [0] + Array(2...(count * 3)))
        #expect(nodes[2].layoutResult?.frame.size.height == 16)
        #expect(measured(nodes).count == 2 * count)
        #expect(nodes.allSatisfy { $0.offers.count <= 1 })

        for node in nodes { node.offers = [] }
        #expect(layout(nodes, proposal: wide).isEmpty)
        #expect(measured(nodes).isEmpty)
    }

    @Test func invalidAndExtremeInputsProduceFiniteGeometry() {
        let width = LayoutAxis(minimum: 5, available: .limited(.nan), percentageBase: .infinity)
        #expect(width.offer.definite == 5)
        #expect(width.percentageBase == nil)
        #expect(LayoutAxis(minimum: .infinity, available: .limited(.infinity)) == LayoutAxis())
        #expect(LayoutSize(width: -.infinity, height: -1) == LayoutSize())
        #expect(!Metrics(first: .nan).hasBaseline)
        let nodes = mount([[1, 2], [], []])
        nodes[0].layoutStyle = LayoutStyle(
            flow: .row, padding: LayoutInsets(top: .nan), gap: .greatestFiniteMagnitude)
        nodes[1].layoutStyle.width = .points(.greatestFiniteMagnitude)
        nodes[2].layoutStyle.width = .points(.infinity)
        layout(nodes, proposal: LayoutProposal(width: width, direction: .rightToLeft))
        for node in nodes {
            #expect(node.layoutResult?.frame.x.isFinite == true)
            #expect(node.layoutResult?.frame.size.width.isFinite == true)
            #expect(node.layoutResult?.overflow.left.isFinite == true)
        }
    }
}
