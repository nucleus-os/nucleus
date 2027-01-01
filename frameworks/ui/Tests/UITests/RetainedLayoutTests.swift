import Testing
import UITestSupport
@testable import BitmeadowUI

@MainActor
@Suite(.uiContext) struct RetainedLayoutTests {
    init() { installTestTextBackend() }

    private final class Probe: View, ViewPropertyUpdating {
        var updates = 0
        var measurements = 0
        var placements = 0
        var onMeasure: (() -> Void)?
        var onArrange: (() -> Void)?
        var desired = Size(width: 16, height: 12)

        func updateProperties() { updates += 1 }

        override func measure(_ constraints: LayoutConstraints) -> Size {
            measurements += 1
            let action = onMeasure
            onMeasure = nil
            action?()
            return constraints.constrain(desired)
        }

        override func arrange(in rect: Rect) {
            placements += 1
            super.arrange(in: rect)
            let action = onArrange
            onArrange = nil
            action?()
        }
    }

    private func item(_ width: Double) -> Probe {
        let child = Probe()
        child.layoutStyle.shrink = 0
        child.layoutStyle.width = .points(width)
        child.layoutStyle.height = .points(12)
        return child
    }

    private final class Overlap: LayoutContainer {
        var calls = 0

        func layout(in constraints: LayoutConstraints, children: borrowing LayoutChildren) -> Size {
            calls += 1
            var size = Size.zero
            for i in children.indices.reversed() {
                let margin = children.margins(at: i)
                let answer = children.measure(i, in: constraints.looseningMinima)
                let step = children.direction == .leftToRight ? i : children.count - i - 1
                let x = Double(step) * 8.5 + margin.left
                children.place(i, at: Point(x: x, y: margin.top), in: constraints.looseningMinima)
                size.width = max(size.width, x + answer.size.width + margin.right)
                size.height = max(size.height, margin.top + answer.size.height + margin.bottom)
            }
            return size
        }
    }

    @Test func customLayoutBorrowsAnswersAndDeliversInNativeOrder() {
        let root = View()
        let overlap = Overlap()
        root.layoutContainer = overlap
        let items = [Probe(), Probe(), Probe()]
        var order: [Int] = []
        for i in items.indices {
            items[i].onArrange = { order.append(i) }
        }
        root.replaceArrangedSubviews(with: items)
        let natural = root.measure(.unconstrained)
        #expect(natural == Size(width: 33, height: 12))
        #expect(root.measure(.unconstrained) == natural)
        #expect(overlap.calls == 1)
        #expect(order.isEmpty && items.allSatisfy { $0.frame == .zero })
        root.arrange(in: Rect(width: 80, height: 30))
        #expect(items.map(\.frame.x) == [0, 8.5, 17])
        #expect(order == [0, 1, 2])
        let calls = overlap.calls
        let reads = items.map(\.measurements)
        root.setNeedsLayout()
        root.layoutIfNeeded()
        #expect(overlap.calls == calls)
        items[1].desired.width = 22
        items[1].invalidateIntrinsicContentSize()
        root.layoutIfNeeded()
        #expect(items.map(\.measurements) == [reads[0], reads[1] + 1, reads[2]])
        #expect(items.map(\.placements) == [1, 2, 1])
        #expect(items[1].frame.width == 22)
        root.layoutDirection = .rightToLeft
        root.layoutIfNeeded()
        #expect(items.map(\.frame.x) == [17, 8.5, 0])
    }

    @Test func customLayoutPreservesInsetsExclusionsAndAbsoluteChildren() {
        let root = View(flow: .row, alignment: .start)
        root.layoutContainer = Overlap()
        root.layoutStyle.padding = LayoutInsets(top: 3, left: 4)
        let first = item(10)
        let excluded = item(10)
        excluded.isHidden = true
        let badge = item(8)
        badge.layoutStyle.position = .absolute
        badge.layoutStyle.offsets = LayoutOffsets(top: .points(1), right: .points(2))
        let last = item(16)
        last.layoutStyle.margin = LayoutInsets(top: 2, left: 1)
        root.replaceArrangedSubviews(with: [first, excluded, badge, last])
        root.arrange(in: Rect(width: 26, height: 20))
        #expect(first.frame == Rect(x: 4, y: 3, width: 10, height: 12))
        #expect(excluded.frame == .zero)
        #expect(badge.frame == Rect(x: 16, y: 1, width: 8, height: 12))
        #expect(last.frame == Rect(x: 13.5, y: 5, width: 16, height: 12))
        #expect(root.layoutResult?.overflow.right == 3.5)
        root.replaceArrangedSubviews(with: [last, first])
        root.layoutIfNeeded()
        #expect(last.frame.x == 5 && first.frame.x == 12.5)
        #expect(root.layoutResult?.overflow.right == 0)
        root.layoutContainer = nil
        root.layoutIfNeeded()
        #expect(first.frame.x == 21)
    }

    @Test func customLayoutReusesCleanNestedContainersAndDefersEdits() {
        let root = View()
        let nested = View()
        let algorithm = Overlap()
        nested.layoutContainer = algorithm
        root.layoutContainer = Overlap()
        let leaf = Probe()
        let sibling = Probe()
        nested.addArrangedSubview(leaf)
        root.replaceArrangedSubviews(with: [nested, sibling])
        root.arrange(in: Rect(width: 90, height: 40))
        let initial = algorithm.calls
        sibling.invalidateIntrinsicContentSize()
        root.layoutIfNeeded()
        #expect(algorithm.calls == initial)
        let next = item(14)
        leaf.onMeasure = { nested.addArrangedSubview(next) }
        leaf.invalidateIntrinsicContentSize()
        root.layoutIfNeeded()
        #expect(next.frame == Rect(x: 8.5, y: 0, width: 14, height: 12))
        #expect(nested.frame.width == 22.5)
    }

    @Test func customLayoutCanLoseMembersAndReturnFromExclusion() {
        let root = View()
        let group = View()
        let overlap = Overlap()
        root.layoutContainer = overlap
        group.layoutContainer = Overlap()
        let members = (0..<64).map { _ in item(16) }
        root.replaceArrangedSubviews(with: members + [group])
        group.replaceArrangedSubviews(with: [item(8), item(20)])
        root.arrange(in: Rect(width: 80, height: 30))
        #expect(group.frame.width == 28.5)
        root.replaceArrangedSubviews(with: [group])
        root.layoutIfNeeded()
        #expect(group.frame == Rect(width: 28.5, height: 12))
        group.isHidden = true
        root.layoutIfNeeded()
        #expect(group.arrangedSubviews.allSatisfy { $0.frame == .zero })
        group.isHidden = false
        root.layoutIfNeeded()
        #expect(group.arrangedSubviews.last?.frame.x == 8.5)
        root.replaceArrangedSubviews(with: [])
        root.layoutIfNeeded()
        let calls = overlap.calls
        #expect(root.measure(.unconstrained) == .zero)
        #expect(overlap.calls == calls + 1)
    }

    @Test func customLayoutSurvivesDeepTraversalAndSwitchingContainerKinds() {
        let root = View()
        let algorithm = Overlap()
        var parent = root
        for _ in 0..<260 {
            parent.layoutContainer = algorithm
            let child = View()
            parent.addArrangedSubview(child)
            parent = child
        }
        let leaf = Probe()
        parent.addArrangedSubview(leaf)
        root.arrange(in: Rect(width: 80, height: 30))
        #expect(leaf.frame.size == leaf.desired)
        leaf.desired.width = 19
        leaf.invalidateIntrinsicContentSize()
        root.layoutIfNeeded()
        #expect(leaf.frame.width == 19)
        let original = root.arrangedSubviews[0]
        root.layoutStyle.grid = LayoutGrid(columns: [.fixed(24)])
        root.layoutContainer = nil
        root.layoutIfNeeded()
        #expect(original.frame.width == 24)
        root.layoutContainer = algorithm
        root.layoutIfNeeded()
        #expect(original.frame.width == 19)
    }

    @Test func stableEdgeStopsTranslationButLaterOverflowStillEscapes() {
        let root = View(flow: .row, alignment: .start)
        let items = (0..<8).map { _ in item(10) }
        root.replaceArrangedSubviews(with: items)
        let key = LayoutProposal(
            width: LayoutAxis(definite: 100), height: LayoutAxis(definite: 20))
        _ = LayoutSolver.layout(root, proposal: key)
        items[5].layoutStyle.height = .points(27)
        items[1].layoutStyle.width = .points(15)
        items[2].layoutStyle.width = .points(5)
        var delivered = [ViewID]()
        LayoutSolver.layout(root, proposal: key).forEach { view, _, _ in
            delivered.append(view.id)
        }
        #expect(delivered == [items[1].id, items[2].id, items[5].id, root.id])
        #expect(items[2].layoutResult?.frame.x == 25)
        #expect(items[3].layoutResult?.frame.x == 30)
        #expect(root.layoutResult?.overflow.bottom == 7)
        items[5].layoutStyle.height = .points(12)
        _ = LayoutSolver.layout(root, proposal: key)
        #expect(root.layoutResult?.overflow.bottom == 0)
    }

    @Test func independentEditsMatchFreshGeometryAndDeliveryAtEveryDensity() {
        for flow in [LayoutFlow.row, .column] {
            let root = View(flow: flow, gap: 0.25, alignment: .start)
            let items = (0..<32).map { _ in item(12) }
            root.replaceArrangedSubviews(with: items)
            let key = LayoutProposal(
                width: LayoutAxis(definite: 480), height: LayoutAxis(definite: 480))
            _ = LayoutSolver.layout(root, proposal: key)
            for count in 1...items.count {
                let previous = items.map(\.layoutResult)
                for index in (0..<count).reversed() {
                    let i = index * 13 % items.count
                    let leaf = items[i]
                    let old = leaf.layoutStyle
                    leaf.layoutStyle.width = .points(90)
                    if index == 0 { _ = LayoutSolver.measure(root, proposal: key) }
                    leaf.layoutStyle = old
                    if index % 3 != 0 {
                        leaf.layoutStyle.width = .points(Double(9 + count % 6))
                        leaf.layoutStyle.height = .points(Double(9 + i % 6))
                    }
                }
                let fresh = View(flow: flow, gap: 0.25, alignment: .start)
                let copies = items.map { leaf in
                    let copy = Probe()
                    copy.layoutStyle = leaf.layoutStyle
                    return copy
                }
                fresh.replaceArrangedSubviews(with: copies)
                _ = LayoutSolver.layout(fresh, proposal: key)
                let expected = copies.map(\.layoutResult)
                var delivered = [ViewID]()
                LayoutSolver.layout(root, proposal: key).forEach { view, _, _ in
                    delivered.append(view.id)
                }
                #expect(root.layoutResult == fresh.layoutResult)
                #expect(items.map(\.layoutResult) == expected)
                let edits = items.indices.filter { previous[$0] != expected[$0] }
                #expect(delivered == edits.map { items[$0].id })
                LayoutSolver.layout(root, proposal: key).forEach { _, _, _ in
                    Issue.record("clean pass delivered a second change")
                }
            }
        }
    }

    @Test func canonicalOffersConstrainLeafMetricsBeforeBaselines() {
        final class Leaf: View, LayoutBaselineProviding {
            var offers = [LayoutConstraints]()
            var baselineSizes = [Size]()

            override func measure(_ constraints: LayoutConstraints) -> Size {
                offers.append(constraints)
                return Size(width: .infinity, height: 200)
            }

            func layoutBaselines(for size: Size) -> LayoutBaselineMetrics {
                baselineSizes.append(size)
                return LayoutBaselineMetrics(firstFromTop: 3, lastFromBottom: 2)
            }
        }
        let leaf = Leaf()
        let key = LayoutProposal(
            width: LayoutAxis(minimum: 12, available: .minContent),
            height: LayoutAxis(minimum: 8, available: .limited(20)))
        let first = leaf.measureLeaf(LayoutConstraints(key.offer))
        #expect(first.size == LayoutSize(width: 12, height: 20))
        #expect(first.lastBaseline == 18)
        let tight = LayoutProposal(
            width: LayoutAxis(definite: 15), height: LayoutAxis(definite: 10))
        let next = leaf.measureLeaf(LayoutConstraints(tight.offer))
        #expect(next.size == LayoutSize(width: 15, height: 10))
        #expect(next.lastBaseline == 8)
        #expect(
            leaf.offers == [
                LayoutConstraints(minWidth: 12, maxWidth: 12, minHeight: 8, maxHeight: 20),
                .tight(Size(width: 15, height: 10)),
            ])
        #expect(leaf.baselineSizes == [Size(width: 12, height: 20), Size(width: 15, height: 10)])
    }

    @Test func tightGridCellsFollowChangedAreasUntilTheyReadContent() {
        let grid = View(grid: LayoutGrid(columns: [.percent(0.25), .fraction(1)]))
        let label = Probe()
        let cell = Probe()
        label.layoutStyle.height = .points(12)
        cell.layoutStyle.height = .points(12)
        grid.replaceArrangedSubviews(with: [label, cell])
        var key = LayoutProposal(width: LayoutAxis(definite: 120), height: LayoutAxis(definite: 80))
        func solve() {
            _ = LayoutSolver.layout(grid, proposal: key)
        }
        solve()
        let initial = cell.measurements
        key.width = LayoutAxis(definite: 160)
        solve()
        #expect(cell.measurements == initial)
        #expect(cell.layoutResult?.frame.size.width == 120)
        #expect(cell.layoutResult?.frame.x == 40)
        key.environmentRevision += 1
        solve()
        #expect(cell.measurements > initial)
        let nested = item(30)
        cell.addArrangedSubview(nested)
        grid.replaceArrangedSubviews(with: [cell, label])
        key.width = LayoutAxis(definite: 200)
        solve()
        #expect(nested.layoutResult?.frame.size.width == 30)
        #expect(cell.layoutResult?.frame.size.width == 50)
        cell.removeArrangedSubview(nested)
        cell.layoutStyle.height = .auto
        cell.desired.height = 27
        cell.invalidateIntrinsicContentSize()
        solve()
        #expect(cell.layoutResult?.frame.size.height == 27)
        let count = cell.measurements
        key.width = LayoutAxis(definite: 180)
        solve()
        #expect(cell.measurements > count)
    }

    /// A view that places an automatic layout by hand, from its measured
    /// size, places it again when something deep inside it grows.
    @Test func aGrownItemReachesTheViewThatPlacesItsLayout() {
        final class Placer: View {
            let content = View(flow: .row)
            override func layout() {
                content.arrange(
                    in: Rect(origin: .zero, size: content.measure(.upTo(bounds.size))))
            }
        }
        let placer = Placer()
        let group = View(flow: .row)
        let item = Probe()
        group.addArrangedSubview(item)
        placer.content.addArrangedSubview(group)
        placer.addSubview(placer.content)
        placer.frame = Rect(width: 200, height: 40)
        LayoutScheduler.run(roots: [placer])
        #expect(placer.content.frame.width == 16)
        item.desired.width = 90
        item.invalidateIntrinsicContentSize()
        LayoutScheduler.run(roots: [placer])
        #expect(placer.content.frame.width == 90)
        #expect(item.frame.width == 90)
        #expect(!LayoutScheduler.hasPendingWork(roots: [placer]))
    }

    @Test func intrinsicBatchKeepsNativeOrderAndPropagatesChangedHeight() {
        let root = View(flow: .column)
        let left = View(flow: .column)
        let right = View(flow: .column)
        let items = (0..<8).map { _ in Probe() }
        left.replaceArrangedSubviews(with: Array(items.prefix(4)))
        right.replaceArrangedSubviews(with: Array(items.suffix(4)))
        root.replaceArrangedSubviews(with: [left, right])
        root.arrange(in: Rect(width: 180, height: 320))
        var order: [Int] = []
        for i in [7, 3, 1] {
            items[i].onMeasure = { order.append(i) }
            items[i].desired.width += 5
            items[i].invalidateIntrinsicContentSize()
        }
        items[1].invalidateIntrinsicContentSize()
        root.layoutIfNeeded()
        #expect(order == [1, 3, 7])
        #expect(items.allSatisfy { $0.placements == 1 })
        items[1].onMeasure = { _ = items[5].measure(.unconstrained) }
        items[1].invalidateIntrinsicContentSize()
        items[3].desired.height = 20
        items[3].invalidateIntrinsicContentSize()
        items[7].invalidateIntrinsicContentSize()
        root.layoutIfNeeded()
        #expect(right.frame.y == 56)
        #expect(items[3].frame.height == 20)
        #expect(items[7].frame.y == 36)
        #expect(items[7].placements == 1)
    }

    @Test func refitsPropagateOverflowAcrossTheLocalPathLimit() {
        for depth in [7, 8, 9] {
            let leaf = item(10), tail = item(12)
            var root = View(flow: .row, alignment: .start)
            root.replaceArrangedSubviews(with: [leaf, tail])
            for _ in 0..<depth {
                root.layoutStyle.width = .points(40)
                root.layoutStyle.height = .points(16)
                root.layoutStyle.shrink = 0
                let parent = View(flow: .row, alignment: .start)
                parent.addArrangedSubview(root)
                root = parent
            }
            root.arrange(in: Rect(x: 0, y: 0, width: 40, height: 16))
            leaf.layoutStyle.width = .points(32)
            root.layoutIfNeeded()
            #expect(tail.frame.origin.x == 32)
            #expect(root.layoutResult?.overflow.right == 4)
            leaf.layoutStyle.width = .points(10)
            root.layoutIfNeeded()
            #expect(tail.frame.origin.x == 10)
            #expect(root.layoutResult?.overflow.right == 0)
        }
    }

    @Test func cleanFlushPreservesQueuedFramesAndPendingDisplay() {
        let row = View(flow: .row, alignment: .start)
        let first = Probe(), second = Probe(), manual = View()
        manual.frame = Rect(width: 8, height: 8)
        row.replaceArrangedSubviews(with: [first, second])
        row.addSubview(manual)
        let original = Rect(width: 100, height: 20)
        row.arrange(in: original)
        LayoutScheduler.run(roots: [row])
        manual.setNeedsDisplay()
        row.frame = original
        row.layoutIfNeeded()
        first.layoutIfNeeded()
        manual.layoutIfNeeded()
        #expect(manual.needsDisplay && !row.needsLayout)
        #expect(first.placements == 1 && second.placements == 1)

        first.onArrange = {
            row.frame = Rect(width: 120, height: 20)
            // Still equal to the live frame, but ordered after a queued resize.
            row.frame = original
            second.layoutIfNeeded()
            #expect(second.placements == 1)
        }
        first.desired.width = 24
        first.invalidateIntrinsicContentSize()
        second.layoutIfNeeded()
        #expect(row.frame == original && second.frame.x == 24)
        #expect(first.placements == 2 && second.placements == 2)
        #expect(manual.needsDisplay)
        LayoutScheduler.run(roots: [row])
        #expect(!LayoutScheduler.hasPendingWork(roots: [row]))
        second.removeFromSuperview()
        second.setNeedsLayout()
        second.layoutIfNeeded()
        #expect(!second.needsLayout)
    }

    @Test func singlePendingChainPrecedesSiblingsAndRevisitsDrainedBranches() {
        final class Hook: View {
            var action: (() -> Void)?
            override func layout() { action?() }
        }
        let root = View(), branch = View()
        let first = Hook(), last = Hook()
        root.addSubview(branch)
        root.addSubview(last)
        branch.addSubview(first)
        root.layoutIfNeeded()
        var order = [Int]()
        first.action = { order.append(1) }
        last.action = {
            order.append(2)
            first.setNeedsLayout()
        }
        last.setNeedsLayout()
        first.setNeedsLayout()
        root.layoutIfNeeded()
        root.layoutIfNeeded()
        #expect(order == [1, 2, 1])
        #expect(!root.subtreeLayoutNeedsUpdate)
    }

    @Test func pendingHooksAcrossSpillBoundaryIgnoreMovedAttachments() {
        final class Hook: View {
            var action: (() -> Void)?
            override func layout() { action?() }
        }
        for count in [4, 5, 17] {
            let parent = View(), other = View()
            let children = (0..<count).map { _ in Hook() }
            for child in children { parent.addSubview(child) }
            parent.layoutIfNeeded()
            var order = [Int]()
            let last = children[count - 1]
            for i in children.indices.reversed() {
                children[i].action = {
                    order.append(i)
                    if i == 0 { other.addSubview(last) }
                }
                children[i].setNeedsLayout()
            }
            parent.layoutIfNeeded()
            #expect(order == Array(0..<(count - 1)))
            other.layoutIfNeeded()
            #expect(order == Array(0..<count))
            for child in children { child.action = nil }
        }
    }

    @Test func forkedBranchesCommitInOrderAfterAnEarlyQuery() {
        for count in [7, 8, 12] {
            let root = View(flow: .column, alignment: .start)
            var leaves = [Probe]()
            var tails = [Probe]()
            for _ in 0..<count {
                let row = View(flow: .row, alignment: .start)
                row.layoutStyle.width = .points(80)
                row.layoutStyle.height = .points(16)
                row.layoutStyle.shrink = 0
                let leaf = item(10), tail = item(12)
                row.replaceArrangedSubviews(with: [leaf, tail])
                root.addArrangedSubview(row)
                leaves.append(leaf)
                tails.append(tail)
            }
            #expect(root.measure(.unconstrained).width == 80)
            #expect(tails.allSatisfy { $0.frame == .zero })
            root.arrange(in: Rect(x: 0, y: 0, width: 100, height: 240))
            var order = [Int]()
            for i in leaves.indices.reversed() {
                tails[i].onArrange = { order.append(i) }
                leaves[i].layoutStyle.width = .points(Double(20 + i))
            }
            // A clean member must still find the dirty scheduling root.
            tails[0].layoutIfNeeded()
            #expect(order == Array(leaves.indices))
            for i in leaves.indices { #expect(tails[i].frame.origin.x == Double(20 + i)) }
            leaves[0].layoutStyle.width = .points(15)
            root.layoutIfNeeded()
            #expect(tails[0].frame.origin.x == 15)
            #expect(tails[1].placements == 2)
        }
    }

    @Test func reorderingPreservesIndicesAndNewOrDirtyOperands() {
        let row = View(flow: .row, alignment: .start)
        var children = (0..<16).map { _ in item(10) }
        for child in children { row.addArrangedSubview(child) }
        row.arrange(in: Rect(width: 240, height: 20))

        func check() {
            row.layoutIfNeeded()
            var x = 0.0
            for (index, child) in children.enumerated() {
                #expect(row.indexOfChild(child) == index)
                #expect(child.frame.x == x)
                x += child.frame.width
            }
            #expect(!row.needsLayout)
        }

        row.insertSubview(children[7], at: 4)
        let moved = children.remove(at: 7)
        children.insert(moved, at: 4)
        check()
        #expect(children.allSatisfy { $0.measurements == 1 })

        let added = item(17)
        row.addArrangedSubview(added)
        children.insert(added, at: 3)
        row.replaceArrangedSubviews(with: children)
        check()
        #expect(added.frame.width == 17)

        children[10].layoutStyle.width = .points(18)
        _ = row.measure(.unconstrained)
        children.swapAt(4, 5)
        row.replaceArrangedSubviews(with: children)
        children[12].layoutStyle.width = .points(19)
        check()
        #expect(children[10].frame.width == 18 && children[12].frame.width == 19)
    }

    @Test func membershipEditsKeepUntouchedEndsAndUseCurrentOrdinals() {
        let row = View(flow: .row, alignment: .start)
        let a = item(10), b = item(0), c = item(0), d = item(14), e = item(15)
        row.addArrangedSubview(a)
        let manual = View()
        row.addSubview(manual)
        for child in [b, c, d] { row.addArrangedSubview(child) }
        row.arrange(in: Rect(x: 0, y: 0, width: 120, height: 20))
        let calls = [a, b, c, d].map { $0.measurements }
        row.addArrangedSubview(e)
        row.layoutIfNeeded()
        #expect(e.frame.origin.x == 24)
        #expect([a, b, c, d].map { $0.measurements } == calls)
        row.replaceArrangedSubviews(with: [a, d, c, b, e])
        row.replaceArrangedSubviews(with: [a, c, b, d, e])
        row.layoutIfNeeded()
        #expect(a.placements == 1 && d.placements == 1 && e.placements == 1)
        c.layoutStyle.width = .points(5)
        row.layoutIfNeeded()
        #expect(b.frame.origin.x == 15 && d.frame.origin.x == 15 && e.frame.origin.x == 29)
        b.layoutStyle.width = .points(7)
        row.removeArrangedSubview(c)
        manual.removeFromSuperview()
        row.replaceArrangedSubviews(with: [b, a, d, e])
        row.layoutIfNeeded()
        #expect(c.superview == nil && c.frame.size.width == 5)
        #expect([b, a, d, e].map { $0.frame.origin.x } == [0, 7, 17, 31])
    }

    @Test func wrapRepairsMatchFreshLinesAcrossMembershipAndZeroBreadthBreaks() {
        let row = View(flow: .row, alignment: .start, wrap: .wrap)
        let children = (0..<12).map { _ in item(10) }
        for child in children.prefix(6) { child.layoutStyle.height = .points(0) }
        row.replaceArrangedSubviews(with: children)
        func check(_ width: Double = 30) {
            let rect = Rect(x: 0, y: 0, width: width, height: 100)
            row.arrange(in: rect)
            let fresh = View(flow: .row, alignment: .start, wrap: .wrap)
            for child in row.arrangedSubviews {
                let copy = Probe()
                copy.layoutStyle = child.layoutStyle
                fresh.addArrangedSubview(copy)
            }
            fresh.arrange(in: rect)
            #expect(row.layoutResult == fresh.layoutResult)
            #expect(
                row.arrangedSubviews.map(\.layoutResult)
                    == fresh.arrangedSubviews.map(\.layoutResult))
        }
        check()
        children[3].layoutStyle.width = .points(0)
        check()
        children[2].layoutStyle.height = .points(5)
        check()
        row.removeArrangedSubview(children[3])
        check()
        row.addArrangedSubview(children[3])
        row.insertSubview(children[8], at: 2)
        check()
        children[7].layoutStyle.width = .points(22)
        row.insertSubview(children[7], at: 0)
        check()
        check(31)
        check(18)
        check(30)
    }

    @Test func membershipRepairDefersReentrantEditsAndRedistributesDependentItems() {
        let row = View(flow: .row, alignment: .start)
        let a = item(10), b = item(20), c = item(12)
        row.replaceArrangedSubviews(with: [a, b])
        row.arrange(in: Rect(x: 0, y: 0, width: 100, height: 20))
        c.onArrange = {
            row.removeArrangedSubview(a)
            #expect(a.superview === row)
        }
        row.addArrangedSubview(c)
        LayoutScheduler.run(roots: [row])
        #expect(a.superview == nil && c.frame.origin.x == 20)
        a.layoutStyle.width = .percent(0.5)
        a.layoutStyle.maxWidth = .points(30)
        row.replaceArrangedSubviews(with: [a, b, c])
        row.layoutIfNeeded()
        #expect(b.frame.origin.x == 30 && c.frame.origin.x == 50)
        row.replaceArrangedSubviews(with: [b, a, c])
        row.arrange(in: Rect(x: 0, y: 0, width: 40, height: 20))
        #expect(a.frame.origin.x == 20 && c.frame.origin.x == 40)
        row.removeArrangedSubview(a)
        b.layoutStyle.grow = 1
        c.layoutStyle.grow = 1
        row.layoutIfNeeded()
        #expect(c.frame.origin.x == 24)
        a.layoutStyle.width = .points(6)
        row.addArrangedSubview(a)
        row.layoutIfNeeded()
        #expect(c.frame.origin.x == 21 && a.frame.origin.x == 34)
    }

    @Test func measurementAndDeliveryDeferEditsUntilThePassEnds() {
        let row = View(flow: .row, alignment: .start)
        let a = Probe()
        let b = Probe()
        let c = Probe()
        row.setArrangedBody { a }
        a.onMeasure = {
            row.addArrangedSubview(b)
            #expect(b.superview == nil)
            row.layoutIfNeeded()
        }
        a.onArrange = {
            row.addArrangedSubview(c)
            #expect(c.superview == nil)
            a.desired.width = 22
            a.invalidateIntrinsicContentSize()
        }
        row.frame = Rect(x: 10, y: 12, width: 90, height: 40)
        LayoutScheduler.run(roots: [row])
        #expect(row.arrangedSubviews.map(\.id) == [a.id, b.id, c.id])
        #expect(b.frame.origin.x == 22 && c.frame.origin.x == 38)
        #expect(a.placements == 2 && b.placements == 1 && c.placements == 1)
        #expect(a.updates == 1 && b.updates == 1 && c.updates == 1)
        #expect(!row.needsLayout && !a.needsIntrinsicContentSizeUpdate)
        #expect(!LayoutScheduler.hasPendingWork(roots: [row]))
    }

    @Test func logicalResultsCommitBeforeFramesAndOverridesKeepTheirFrames() throws {
        let row = View(flow: .row, alignment: .start)
        let a = Probe()
        let b = Probe()
        let c = Probe()
        row.replaceArrangedSubviews(with: [a, b, c])
        row.arrange(in: Rect(x: 0, y: 0, width: 100, height: 20))
        let store = try #require(row.layoutAttachment?.store)
        let bytes = store.scratchBytes
        let previous = b.frame
        let custom = Rect(x: 26, y: 1, width: 12, height: 10)
        var order: [String] = []
        a.onArrange = {
            order.append("a")
            #expect(b.frame == previous && b.layoutResult?.frame.x == 24)
            #expect(store.scratchBytes == 0)
            #expect(row.measure(.unconstrained).width == 56)
            row.addArrangedSubview(Probe())
        }
        b.onArrange = {
            order.append("b")
            #expect(b.frame.origin.x == 24 && c.frame.origin.x == 32)
            b.frame = custom
        }
        c.onArrange = {
            order.append("c")
            #expect(b.frame == custom && b.layoutResult?.frame.x == 24)
            #expect(row.arrangedSubviews.count == 3)
        }
        a.desired.width = 24
        a.invalidateIntrinsicContentSize()
        row.layoutIfNeeded()
        #expect(order == ["a", "b", "c"])
        #expect(row.arrangedSubviews.last?.frame.origin.x == 56)
        #expect(b.frame == custom && b.placements == 2)
        #expect(bytes > 0 && store.scratchBytes == bytes)
        b.removeFromSuperview()
        #expect(b.frame == custom && b.layoutResult?.frame.x == 24)
    }

    private func dirtyChildren(_ view: View) -> [ViewID] {
        var scratch = [Int]()
        var ids = [ViewID]()
        view.visitDirtyChildren(scratch: &scratch) { _, child in ids.append(child.id) }
        return ids.reversed()
    }

    @Test func geometryIsObservableDuringDeliveryAndRequestsOneHostFrame() {
        let root = View(flow: .column)
        let row = View(flow: .row, alignment: .start)
        let a = Probe()
        let b = Probe()
        let c = Probe()
        root.addArrangedSubview(row)
        row.replaceArrangedSubviews(with: [a, b, c])
        root.arrange(in: Rect(x: 0, y: 0, width: 120, height: 20))
        let context = root.uiContext
        var notifications = 0
        context.frameRequestHandler = { notifications += 1 }
        defer { context.frameRequestHandler = nil }
        row.clearDirtyChildren()
        root.clearDirtyChildren()
        a.onArrange = { [self] in
            #expect(root.subtreeDirtyGenerations.geometry == a.dirtyGenerations.geometry)
            #expect(dirtyChildren(root) == [row.id])
            #expect(dirtyChildren(row) == [a.id])
        }
        a.desired.width += 2
        a.invalidateIntrinsicContentSize()
        notifications = 0
        context.frameRequestPending = false
        root.layoutIfNeeded()
        #expect(notifications == 1)
        #expect(dirtyChildren(row) == [a.id, b.id, c.id])
        #expect(root.subtreeDirtyGenerations.geometry == c.dirtyGenerations.geometry)
        #expect(row.subtreeDirtyGenerations.geometry == c.dirtyGenerations.geometry)
        #expect(c.dirtyGenerations.geometry > b.dirtyGenerations.geometry)
    }

    @Test func clearedDamageStartsAgainAtNextDeliveredSibling() {
        let row = View(flow: .row, alignment: .start)
        let a = Probe()
        let b = Probe()
        let c = Probe()
        row.replaceArrangedSubviews(with: [a, b, c])
        row.arrange(in: Rect(x: 0, y: 0, width: 120, height: 20))
        row.clearDirtyChildren()
        b.onArrange = { [self] in
            #expect(dirtyChildren(row) == [a.id, b.id])
            row.clearDirtyChildren()
        }
        defer { b.onArrange = nil }
        a.desired.width += 2
        a.invalidateIntrinsicContentSize()
        row.layoutIfNeeded()
        #expect(dirtyChildren(row) == [c.id])
    }

    @Test func mixedShiftsRespectDeclinedAndRepeatedArrangement() {
        final class Recipient: View {
            var decline = false
            var repeatWrite = false
            var observed: [UInt64] = []
            override func arrange(in rect: Rect) {
                guard !decline else { return }
                super.arrange(in: rect)
                if repeatWrite {
                    observed.append(superview!.subtreeDirtyGenerations.geometry)
                    var adjusted = rect
                    adjusted.x += 0.25
                    super.arrange(in: adjusted)
                    observed.append(superview!.subtreeDirtyGenerations.geometry)
                    super.arrange(in: adjusted)
                    observed.append(superview!.subtreeDirtyGenerations.geometry)
                }
            }
        }
        let row = View(flow: .row, alignment: .start)
        let declined = Recipient()
        let repeated = Recipient()
        let items = [View(), View(), View(), declined, repeated, View()]
        for child in items {
            child.layoutStyle.width = .points(10)
            child.layoutStyle.height = .points(10)
        }
        row.replaceArrangedSubviews(with: items)
        row.arrange(in: Rect(width: 120, height: 20))
        row.clearDirtyChildren()
        declined.decline = true
        repeated.repeatWrite = true
        items[0].layoutStyle.width = .points(11.5)
        items[1].layoutStyle.width = .points(12)
        LayoutScheduler.run(roots: [row])
        #expect(items.map { $0.frame.x } == [0, 11.5, 23.5, 30, 43.75, 53.5])
        #expect(declined.layoutResult?.frame.x == 33.5)
        #expect(
            dirtyChildren(row) == [items[0].id, items[1].id, items[2].id, repeated.id, items[5].id])
        let writes = repeated.observed
        #expect(writes.count == 3)
        if writes.count == 3 {
            #expect(writes[0] < writes[1] && writes[1] == writes[2])
            #expect(writes[1] == repeated.dirtyGenerations.geometry)
            #expect(writes[2] < items[5].dirtyGenerations.geometry)
        }
        #expect(!LayoutScheduler.hasPendingWork(roots: [row]))
        LayoutScheduler.run(roots: [row])
        #expect(repeated.observed == writes)
    }

    @Test func reorderedSiblingsDeliverInTheirNewOrderAndMoveToANewRoot() {
        let row = View(flow: .row, alignment: .start)
        let a = Probe()
        let b = Probe()
        row.replaceArrangedSubviews(with: [a, b])
        LayoutSolver.layout(row)
        row.replaceArrangedSubviews(with: [b, a])
        var order: [ViewID] = []
        LayoutSolver.layout(row).forEach { view, _, _ in order.append(view.id) }
        #expect(order == [b.id, a.id])
        let next = View(flow: .column)
        next.addArrangedSubview(row)
        b.layoutStyle.width = .points(20)
        next.arrange(in: Rect(x: 0, y: 0, width: 80, height: 20))
        #expect(b.frame.origin.x == 0 && a.frame.origin.x == 20)
    }

    @Test func unchangedFramesStillReceiveResultChangesAndExitsKeepTheirPosition() {
        let row = View(flow: .row, alignment: .start)
        let items = [Probe(), Probe(), Probe()]
        for item in items {
            item.layoutStyle.width = .points(16)
            item.layoutStyle.height = .points(12)
            row.addArrangedSubview(item)
        }
        row.arrange(in: Rect(x: 0, y: 0, width: 100, height: 20))
        let first = items[0]
        let exiting = items[1]
        let previous = first.frame
        first.layoutStyle.padding = LayoutInsets(left: 2)
        row.layoutIfNeeded()
        #expect(first.placements == 2 && first.frame == previous)
        #expect(first.layoutResult?.contentInsets.left == 2)
        row.removeArrangedSubview(exiting, transition: .slideTrailingFade(), reflow: .animated())
        defer { row.cancelLayoutTransitions() }
        let exitFrame = exiting.frame
        first.layoutStyle.width = .points(24)
        row.layoutIfNeeded()
        #expect(row.isArrangedSubviewExiting(exiting))
        #expect(exiting.placements == 1 && exiting.frame == exitFrame)
        #expect(exiting.layoutResult?.frame.x == 24 && items[2].frame.origin.x == 40)
    }

    @Test func translatedRangesStopAtOverridesAndPreserveNestedCoordinates() {
        let outer = View()
        outer.frame = Rect(width: 300, height: 80)
        outer.boundsOrigin = Point(x: 5, y: 2)
        let row = View(flow: .row, alignment: .start)
        outer.addSubview(row)
        row.boundsOrigin = Point(x: 3, y: 1)
        let observer = Probe()
        var children = (0..<12).map { _ in View() }
        children[5] = observer
        for child in children {
            child.layoutStyle.width = .points(12)
            child.layoutStyle.height = .points(12)
            child.layoutStyle.shrink = 0
        }
        row.replaceArrangedSubviews(with: children)
        row.arrange(in: Rect(x: 20, y: 10, width: 200, height: 24))
        row.clearDirtyChildren()
        let before = children[4]
        let after = children[6]
        observer.onArrange = {
            #expect(before.frame.x == 49.5)
            #expect(after.frame.x == 72)
            var seen: [Int] = []
            var scratch: [Int] = []
            row.visitDirtyChildren(scratch: &scratch) { i, _ in seen.append(i) }
            #expect(seen.contains(4) && !seen.contains(6))
        }
        children[0].layoutStyle.width = .points(13.5)
        row.layoutIfNeeded()
        #expect(observer.placements == 2)
        #expect(after.convert(.zero as Point, to: nil) == Point(x: 85.5, y: 7))
        #expect(outer.hitTest(Point(x: 91, y: 10)) === after)
        for width in [12.0, 12.1, 12.0, 13.5] {
            children[0].layoutStyle.width = .points(width)
            row.layoutIfNeeded()
            for child in children {
                #expect(child.layoutResult?.frame.x == child.frame.x)
            }
        }
        row.removeArrangedSubview(after)
        row.frame.width = 240
        row.layoutIfNeeded()
        #expect(after.frame.x == 73.5)
        #expect(children[7].frame.x == 73.5)
    }

    @Test func translatedSuffixFollowsNativeOrderAcrossPagesAndCompaction() {
        let root = View(flow: .row, alignment: .start)
        var items = (0..<138).map { item(Double($0 % 5 + 1)) }
        root.replaceArrangedSubviews(with: items)
        root.arrange(in: Rect(x: 0, y: 0, width: 1024, height: 32))
        func shift() {
            var visited: [ViewID] = []
            for child in items { child.onArrange = { [id = child.id] in visited.append(id) } }
            items[0].layoutStyle.width = .points(items[0].frame.size.width + 1)
            root.layoutIfNeeded()
            #expect(visited == items.map(\.id))
            var x = 0.0
            for child in items {
                #expect(child.frame.origin.x == x)
                x += child.frame.size.width
            }
        }
        shift()
        root.removeArrangedSubview(items.remove(at: 63))
        items.swapAt(61, 129)
        items.insert(item(7), at: 64)
        root.replaceArrangedSubviews(with: items)
        root.layoutIfNeeded()
        shift()
        let manual = View()
        root.addSubview(manual)
        root.insertSubview(manual, at: 65)
        root.layoutIfNeeded()
        shift()
        #expect(manual.frame == .zero)
    }

    @Test func reparentingDuringAppearanceChangeKeepsTheNewLayoutOwner() {
        final class MovingChild: View {
            weak var destination: View?

            override func viewDidChangeEffectiveAppearance() {
                super.viewDidChangeEffectiveAppearance()
                guard let parent = destination else { return }
                destination = nil
                parent.addArrangedSubview(self)
            }
        }

        let source = View(flow: .row)
        let destination = View(flow: .row)
        let child = MovingChild()
        source.appearance = child.effectiveAppearance == .dark ? .light : .dark
        child.destination = destination
        source.addArrangedSubview(child)
        source.removeArrangedSubview(child)

        #expect(source.arrangedSubviews.isEmpty && source.layoutMemberCount == 0)
        #expect(child.superview === destination)
        #expect(destination.arrangedSubviews.map(\.id) == [child.id])
        #expect(child.layoutRoot === destination)
        #expect(destination.layoutAttachment?.store.count == 2)
    }

    @Test func reorderPreservesIdentityAndRemovalRetiresIt() throws {
        let row = View(flow: .row, alignment: .start)
        let a = Probe()
        let b = Probe()
        let c = Probe()
        row.replaceArrangedSubviews(with: [a, b, c])
        row.arrange(in: Rect(x: 0, y: 0, width: 200, height: 30))
        let first = try #require(a.layoutAttachment?.slot)
        let last = try #require(c.layoutAttachment?.slot)
        let generation = a.attachmentGeneration
        row.replaceArrangedSubviews(with: [c, b, a])
        row.replaceArrangedSubviews(with: [c, b, b])
        b.addArrangedSubview(row)
        row.insertSubview(a, at: -1)
        #expect(row.arrangedSubviews.map(\.id) == [c.id, b.id, a.id])
        #expect(a.layoutAttachment?.slot == first && c.layoutAttachment?.slot == last)
        #expect(a.attachmentGeneration == generation)
        row.removeArrangedSubview(a)
        row.addArrangedSubview(a)
        #expect(a.layoutAttachment?.slot == first && a.attachmentGeneration != generation)
        row.layoutIfNeeded()
        #expect(c.frame.origin.x == 0 && a.frame.origin.x == 32)
        #expect(c.placements == 2 && a.placements == 2 && b.placements == 1)
        let d = Probe()
        row.removeArrangedSubview(a)
        row.addArrangedSubview(d)
        row.layoutIfNeeded()
        #expect(d.layoutAttachment?.slot == first)
        #expect(d.placements == 1 && a.placements == 2)
    }

    @Test func detachedLeavesPreserveResultsAndRecompileEditedRules() throws {
        let row = View(flow: .row, alignment: .start)
        let items = (0..<140).map { _ in item(4) }
        row.replaceArrangedSubviews(with: items)
        row.arrange(in: Rect(width: 1000, height: 16))
        let result = try #require(items[72].layoutResult)
        row.replaceArrangedSubviews(with: [])
        #expect(items[72].layoutResult == result)
        items[72].layoutStyle.width = .points(6)
        #expect(items[72].layoutResult == result)
        let other = View(flow: .row, alignment: .start)
        other.replaceArrangedSubviews(with: items)
        other.arrange(in: row.frame)
        #expect(items[72].frame.width == 6)
        #expect(items[73].frame.x == 294)
    }

    @Test func structureObservationBetweenAppendsSeesEachNewGeneration() {
        let root = View(flow: .column)
        let row = View(flow: .row)
        root.addArrangedSubview(row)
        row.addArrangedSubview(item(1))
        row.addArrangedSubview(item(2))
        let before = root.subtreeDirtyGenerations.structure
        row.addArrangedSubview(item(3))
        #expect(root.subtreeDirtyGenerations.structure > before)
        #expect(row.arrangedSubviews.count == 3)
    }

    @Test func layoutStylePreservesAuthoredValuesAcrossStorageAndAttachment() {
        var style = LayoutStyle(flow: .row, padding: LayoutInsets(top: 5, left: 4), gap: -2)
        style.columnGap = 0
        style.border = LayoutInsets(top: 2)
        style.grid = LayoutGrid(columns: [.auto, .fraction(1)])
        style.gridColumn = LayoutPlacement(start: 1, span: 2)
        style.minWidth = .percent(0.25)
        style.aspectRatio = 1.5
        style.alignSelf = .center
        let view = View()
        view.layoutStyle = style
        let root = View(flow: .row)
        root.addArrangedSubview(view)
        #expect(view.layoutStyle == style)
        view.layoutStyle.rowGap = 9
        style.rowGap = 9
        #expect(view.layoutStyle == style)
        view.layoutStyle = .viewDefault
        #expect(view.layoutStyle == View().layoutStyle)
    }

    @Test func wholeAndPartialTransfersPreserveOnlyCommittedGeometry() throws {
        let root = View(flow: .column)
        let anchor = item(12)
        root.addArrangedSubview(anchor)
        let branch = View(flow: .row, alignment: .start)
        let children = (0..<130).map { _ in item(8) }
        branch.replaceArrangedSubviews(with: children)
        let manual = View()
        branch.insertSubview(manual, at: 3)
        let bounds = Rect(x: 0, y: 0, width: 1200, height: 48)
        for cycle in 0..<3 {
            branch.arrange(in: bounds)
            let old = try #require(branch.layoutAttachment?.store)
            let result = try #require(children[65].layoutResult)
            children[0].layoutStyle.width = .points(Double(10 + cycle))
            _ = branch.measure(.unconstrained)
            root.addArrangedSubview(branch)
            #expect(old.count == 0 && old.capacityBytes == 0 && old.scratchBytes == 0)
            #expect(children[65].layoutResult == result)
            #expect(root.layoutAttachment?.store.count == 133)
            root.arrange(in: bounds)
            #expect(children[65].frame.origin.x == Double(522 + cycle))
            branch.removeFromSuperview()
            #expect(branch.layoutRoot === branch)
            #expect(root.layoutAttachment?.store.count == 2 && anchor.superview === root)
            #expect(manual.superview === branch && manual.layoutAttachment == nil)
        }
    }

    @Test func smallBranchTransfersKeepPreviousSiblingsAttached() throws {
        let root = View(flow: .column, alignment: .start)
        let anchor = item(12)
        root.addArrangedSubview(anchor)
        let slot = try #require(anchor.layoutAttachment?.slot)
        for _ in 0..<64 {
            let row = View(flow: .row)
            row.addArrangedSubview(item(8))
            row.addArrangedSubview(item(8))
            root.addArrangedSubview(row)
        }
        root.arrange(in: Rect(x: 0, y: 0, width: 100, height: 1024))
        #expect(anchor.layoutAttachment?.slot == slot)
        #expect(root.layoutAttachment?.store.count == 194)
        #expect(root.arrangedSubviews.last?.frame.origin.y == 768)
    }

    @Test func nativeOrderSurvivesGapsReordersAndSlotReuse() {
        let row = View(flow: .row, alignment: .start)
        let outside = View()
        let siblings = (0..<5).map { _ in item(5) }
        for child in siblings { row.addArrangedSubview(child) }
        let gap = item(7)
        #expect(row.indexOfChild(outside) == nil)
        #expect(row.indexOfChild(gap) == nil)
        #expect(row.indexOfChild(siblings[4]) == 4)
        let last = item(9)
        row.addArrangedSubview(last)
        row.insertSubview(last, at: 1)
        row.removeSubviews([siblings[0], siblings[2], siblings[4]])
        row.addArrangedSubview(gap)
        row.insertSubview(siblings[1], at: 0)
        row.arrange(in: Rect(width: 100, height: 20))
        #expect(row.subviews.map(\.id) == [siblings[1], last, siblings[3], gap].map(\.id))
        #expect(row.subviews.map { $0.frame.x } == [0, 5, 14, 19])
        for child in [siblings[0], siblings[2], siblings[4]] {
            #expect(row.indexOfChild(child) == nil)
        }
        for (index, child) in row.subviews.enumerated() {
            #expect(row.indexOfChild(child) == index)
        }
    }

    @Test func pendingChildrenAreFoundAfterTheirSiblingsMove() {
        final class Hook: View {
            var runs = 0
            override func layout() { runs += 1 }
            isolated deinit {}
        }
        let parent = View()
        let children = (0..<200).map { _ in Hook() }
        for child in children { parent.addSubview(child) }
        parent.layoutIfNeeded()
        for child in children { child.setNeedsLayout() }
        parent.layoutIfNeeded()
        for child in children { child.runs = 0 }
        let pending = [children[150], children[20], children[199]]
        for child in pending { child.setNeedsLayout() }
        children[3].removeFromSuperview()
        parent.insertSubview(children[150], at: 0)
        children[199].removeFromSuperview()
        parent.layoutIfNeeded()
        #expect(
            children.filter { $0.runs > 0 }.map(\.id) == [children[20], children[150]].map(\.id))
        #expect(children.allSatisfy { $0.runs <= 1 })
        #expect(!parent.subtreeLayoutNeedsUpdate)
        children[199].layoutIfNeeded()
        #expect(children[199].runs == 1)
    }

    @Test func everyReaderOfASummarySeesLaterEditsAndMoves() {
        let root = View()
        let branch = View()
        let other = View()
        let leaves = (0..<20).map { _ in View() }
        root.addSubview(branch)
        root.addSubview(other)
        for leaf in leaves { branch.addSubview(leaf) }
        func clear() { for view in [root, branch, other] { view.clearDirtyChildren() } }
        clear()
        var seen = root.subtreeDirtyGenerations
        for index in [4, 11, 4, 17] {
            leaves[index].alphaValue -= 0.1
            #expect(root.subtreeDirtyGenerations != seen)
            seen = root.subtreeDirtyGenerations
        }
        #expect(dirtyChildren(branch) == [4, 11, 17].map { leaves[$0].id })
        #expect(dirtyChildren(root) == [branch.id])
        // An unread summary needs no second mark, even above a new parent.
        leaves[4].addSubview(View())
        other.addSubview(branch)
        clear()
        seen = root.subtreeDirtyGenerations
        leaves[11].alphaValue = 0.2
        #expect(root.subtreeDirtyGenerations != seen)
        #expect(dirtyChildren(root) == [other.id] && dirtyChildren(other) == [branch.id])
        #expect(dirtyChildren(branch) == [leaves[11].id])
    }

    @Test func freshGroupRetainsNativeOrderAfterCallerReusesItsArray() {
        let row = View(flow: .row, alignment: .start)
        var group = (0..<70).map { _ in item(1) }
        let first = group[0]
        let last = group[69]
        row.replaceArrangedSubviews(with: group)
        group.reverse()
        #expect(row.subviews.first === first && row.subviews.last === last)
        row.replaceArrangedSubviews(with: group)
        let slot = first.layoutAttachment?.slot
        row.replaceArrangedSubviews(with: [last, last])
        #expect(row.subviews.count == 70 && row.subviews.first === last)
        row.removeSubviews(Array(group.dropFirst().dropLast()))
        row.arrange(in: Rect(width: 100, height: 12))
        #expect(last.frame.x == 0 && first.frame.x == 1)
        #expect(first.layoutAttachment?.slot == slot)
        #expect(row.arrangedSubviews.map(\.id) == [last.id, first.id])
    }

    @Test func pendingChildOrderSurvivesIndexGrowthAndContraction() {
        let row = View(flow: .row, alignment: .start)
        let children = (0..<18).map { _ in item(8) }
        for count in [4, 9, 18, 7, 4, 9] {
            let members = Array(children.prefix(count))
            row.replaceArrangedSubviews(with: members)
            children[0].invalidateIntrinsicContentSize()
            row.insertSubview(children[0], at: count)
            children[1].removeFromSuperview()
            row.arrange(in: Rect(x: 0, y: 0, width: 180, height: 12))
            #expect(children[0].frame.origin.x == Double((count - 2) * 8))
            #expect(children[2].frame.origin.x == 0 && children[1].superview == nil)
        }
    }

    @Test func detachedQueriesAndReentrantTransfersUseTheNewRoot() throws {
        let first = View(flow: .row)
        let second = View(flow: .row)
        let branch = View(flow: .column)
        let leaf = Probe()
        branch.addArrangedSubview(leaf)
        first.addArrangedSubview(branch)
        first.arrange(in: Rect(x: 0, y: 0, width: 100, height: 20))
        let published = try #require(leaf.layoutResult)
        branch.removeFromSuperview()
        #expect(branch.layoutRoot === branch && leaf.layoutRoot === branch)
        #expect(branch.measure(.unconstrained) == leaf.desired)
        #expect(leaf.layoutResult == published)
        first.addArrangedSubview(branch)
        second.frame = Rect(x: 0, y: 0, width: 100, height: 50)
        leaf.onMeasure = {
            second.addArrangedSubview(branch)
            #expect(leaf.layoutRoot === first)
            #expect(branch.superview === first)
        }
        leaf.invalidateIntrinsicContentSize()
        first.layoutIfNeeded()
        #expect(leaf.layoutRoot === second)
        #expect(first.layoutAttachment?.store.count == 1)
        #expect(second.layoutAttachment?.store.count == 3)
        second.layoutIfNeeded()
        #expect(branch.frame.size.height == 50)
        #expect(leaf.layoutResult != nil)
    }

    @Test func rootRetirementDropsPagesAndRejectsPendingFrames() throws {
        for _ in 0..<3 {
            var owner: View? = View(flow: .row)
            for _ in 0..<256 { owner!.addArrangedSubview(Probe()) }
            let survivor = owner!.subviews[143]
            owner!.arrange(in: Rect(x: 0, y: 0, width: 4096, height: 32))
            let store = try #require(owner!.layoutAttachment?.store)
            let before = store.capacityBytes
            let result = survivor.layoutResult
            survivor.invalidateIntrinsicContentSize()
            owner = nil
            #expect(store.count == 1 && store.capacityBytes < before / 2)
            #expect(survivor.layoutResult == result)
            survivor.addArrangedSubview(Probe())
            #expect(survivor.measure(.unconstrained) == Size(width: 16, height: 12))
            #expect(store.count == 0 && store.capacityBytes == 0)
        }
    }

    @Test func retiringBranchesKeepTheirOwnGeometryUntilTransferredOrReleased() throws {
        var root: View? = View(flow: .row)
        let branch = View(flow: .column)
        let leaf = item(20)
        var sibling: Probe? = item(30)
        leaf.layoutStyle.padding = LayoutInsets(left: 2)
        sibling!.layoutStyle.padding = LayoutInsets(right: 3)
        branch.addArrangedSubview(leaf)
        root!.replaceArrangedSubviews(with: [branch, sibling!])
        root!.arrange(in: Rect(width: 120, height: 40))
        let store = try #require(root!.layoutAttachment?.store)
        let left = try #require(leaf.layoutResult)
        let right = try #require(sibling!.layoutResult)
        #expect(left.contentInsets.left == 2 && right.contentInsets.right == 3)

        root = nil
        #expect(store.count == 3 && store.scratchBytes == 0)
        let destination = View(flow: .row)
        destination.addArrangedSubview(branch)
        #expect(leaf.layoutRoot === destination && leaf.layoutResult == left)
        #expect(store.count == 1 && sibling!.layoutResult == right)
        sibling = nil
        #expect(store.count == 0 && store.capacityBytes == 0)
        destination.arrange(in: Rect(width: 120, height: 40))
        #expect(leaf.layoutResult?.contentInsets.left == 2)
    }

    @Test func releasingTheLastRootOwnerDuringMeasurementLeavesAUsableSubtree() {
        var owner: View? = View(flow: .column)
        let branch = View(flow: .row)
        let leaf = Probe()
        owner!.addArrangedSubview(branch)
        branch.addArrangedSubview(leaf)
        weak let previousRoot = owner
        weak let previousStore = owner!.layoutAttachment?.store
        leaf.onMeasure = {
            owner = nil
            #expect(previousRoot != nil)
        }
        #expect(branch.measure(.unconstrained) == leaf.desired)
        #expect(previousRoot == nil && branch.superview == nil)
        #expect(branch.layoutRoot === branch && leaf.layoutRoot === branch)
        #expect(previousStore == nil)
        branch.arrange(in: Rect(x: 0, y: 0, width: 120, height: 32))
        #expect(leaf.frame.size.height == 32)
    }

    @Test func measurementCanQueryAnotherBranchWhileSizingFramesAreSuspended() throws {
        let root = View(flow: .column, alignment: .start)
        let row = View(flow: .row, alignment: .start)
        let other = View(flow: .row, alignment: .start)
        let first = Probe()
        let last = Probe()
        row.addArrangedSubview(first)
        row.addArrangedSubview(last)
        for _ in 0..<80 { other.addArrangedSubview(Probe()) }
        root.addArrangedSubview(row)
        root.addArrangedSubview(other)
        let store = try #require(root.layoutAttachment?.store)
        first.onMeasure = {
            #expect(other.measure(.unconstrained) == Size(width: 1280, height: 12))
            #expect(other.layoutResult == nil)
        }
        root.arrange(in: Rect(x: 0, y: 0, width: 1500, height: 100))
        #expect(first.measurements > 0 && last.frame.origin.x == 16)
        #expect(other.frame.origin.y == 12 && other.frame.size.width == 1280)
        let reserved = store.scratchBytes
        #expect(reserved > 0)
        root.replaceArrangedSubviews(with: [row])
        #expect(store.scratchBytes < reserved)
        root.arrange(in: Rect(x: 0, y: 0, width: 100, height: 24))
        #expect(last.frame.origin.x == 16)
    }

    @Test func extendedGeometrySurvivesQueriesAndDetachUntilTheNextCommit() throws {
        let row = View(flow: .row, alignment: .start)
        let leaf = item(20)
        row.addArrangedSubview(leaf)
        let bounds = Rect(x: 0, y: 0, width: 80, height: 24)
        row.arrange(in: bounds)
        let plain = try #require(leaf.layoutResult)
        leaf.layoutStyle.padding = LayoutInsets(left: 2)
        _ = row.measure(.unconstrained)
        #expect(leaf.layoutResult == plain)
        row.arrange(in: bounds)
        let padded = try #require(leaf.layoutResult)
        #expect(padded.contentInsets.left == 2 && padded.frame == plain.frame)
        leaf.layoutStyle.padding = LayoutInsets()
        row.replaceArrangedSubviews(with: [])
        #expect(leaf.layoutResult == padded)
        row.addArrangedSubview(leaf)
        #expect(leaf.layoutResult == padded)
        row.arrange(in: bounds)
        #expect(leaf.layoutResult == plain)
    }

    @Test func repeatedContractionPreservesTheSurvivingAssignment() throws {
        for (width, depth) in [(4, 1), (256, 1), (1, 64)] {
            let root = View(flow: .column)
            let survivor = item(12)
            root.addArrangedSubview(survivor)
            let store = try #require(root.layoutAttachment?.store)
            let slot = survivor.layoutAttachment?.slot
            let bounds = Rect(x: 0, y: 0, width: 80, height: 100)
            var retained = 0
            var peak = 0
            for _ in 0..<4 {
                var parent = root
                for _ in 0..<depth {
                    for _ in 0..<width {
                        let child = View(flow: .column)
                        parent.addArrangedSubview(child)
                        if depth > 1 { parent = child }
                    }
                }
                root.arrange(in: bounds)
                peak = max(peak, store.capacityBytes + store.scratchBytes)
                root.replaceArrangedSubviews(with: [survivor])
                root.arrange(in: bounds)
                #expect(store.count == 2 && survivor.layoutAttachment?.slot == slot)
                #expect(survivor.layoutResult?.frame.size.width == 12)
                let bytes = store.capacityBytes + store.scratchBytes
                // Small roots keep a partial page and bounded scratch.
                #expect(bytes < 16 * 1024)
                retained = bytes
            }
            print("Layout contraction \(width)x\(depth) peak \(peak) retained \(retained)")
        }
    }

    @Test func storeReclaimsCapacityAfterLargeBatchRemoval() throws {
        let root = View(flow: .column)
        weak var released: View?
        for _ in 0..<4096 {
            let view = View()
            root.addArrangedSubview(view)
            released = view
        }
        let store = try #require(root.layoutAttachment?.store)
        let peak = store.capacityBytes
        let count = store.count
        let survivor = root.subviews[0]
        let slot = try #require(survivor.layoutAttachment?.slot)
        root.replaceArrangedSubviews(with: [survivor])
        #expect(released == nil && store.count == 2)
        #expect(store.capacityBytes < peak / 32)
        #expect(survivor.layoutAttachment?.slot == slot)
        print(
            "Layout store \(count) views \(peak) bytes, \(store.count) views \(store.capacityBytes) bytes"
        )
        for _ in 0..<128 { root.addArrangedSubview(View()) }
        root.arrange(in: Rect(x: 0, y: 0, width: 80, height: 100))
        #expect(store.count == 130 && survivor.frame.size.width == 80)
    }

    @Test func mixedSlotsPreserveOrderAndManualContainersOwnTheirChildren() {
        let row = View(flow: .row, alignment: .start)
        let first = Probe()
        let last = Probe()
        let foreign = Probe()
        let overlay = View().frame(Rect(x: 2, y: 3, width: 12, height: 4))
        row.addArrangedSubview(first)
        row.addSubview(overlay)
        row.replaceForeignSubviews(with: [foreign])
        row.addArrangedSubview(last)
        row.setArrangedBody { [last, first] }
        row.setBody { overlay }
        let other = View()
        other.replaceForeignSubviews(with: [first])
        #expect(other.subviews.isEmpty)
        row.replaceForeignSubviews(with: [first])
        row.insertSubview(overlay, at: -1)
        row.insertSubview(first, at: Int.max)
        row.arrange(in: Rect(x: 5, y: 7, width: 100, height: 24))
        #expect(row.subviews.map(\.id) == [last.id, overlay.id, foreign.id, first.id])
        #expect(row.arrangedSubviews.map(\.id) == [last.id, first.id])
        #expect(foreign.frame.origin.x == 16 && first.frame.origin.x == 32)
        #expect(row.hitTest(Point(x: 25, y: 12)) === foreign)
        #expect(overlay.frame == Rect(x: 2, y: 3, width: 12, height: 4))
        row.replaceForeignSubviews(with: [])
        row.layoutIfNeeded()
        #expect(foreign.superview == nil && first.frame.origin.x == 16)
        let manual = Probe()
        manual.addSubview(overlay)
        row.setArrangedBody { manual }
        row.layoutIfNeeded()
        #expect(overlay.frame.origin == Point(x: 2, y: 3))
        #expect(manual.placements == 1 && overlay.layoutResult == nil)
    }

    @Test func defaultColumnsStretchOnceAndKeepCleanSiblingMeasurements() {
        let root = View(flow: .column)
        root.frame = Rect(x: 0, y: 0, width: 120, height: 100)
        var parent = root
        for _ in 1..<6 {
            let column = View(flow: .column)
            parent.addArrangedSubview(column)
            parent = column
        }
        let leaf = Probe()
        let sibling = Probe()
        parent.addArrangedSubview(leaf)
        root.addArrangedSubview(sibling)
        root.layoutIfNeeded()
        #expect(leaf.measurements == 1)
        #expect(leaf.frame.size == Size(width: 120, height: 12))
        sibling.desired.height = 24
        sibling.invalidateIntrinsicContentSize()
        root.layoutIfNeeded()
        #expect(leaf.measurements == 1)
        #expect(leaf.placements == 1)
        #expect(sibling.frame.size == Size(width: 120, height: 24))
        #expect(sibling.measurements == 2)
    }

    @Test func oneLeafSkipsCleanBranchesThroughDelivery() {
        let root = View(flow: .row, alignment: .start)
        root.frame = Rect(x: 0, y: 0, width: 8192, height: 16)
        var level = [root]
        for depth in 1...6 {
            var next: [View] = []
            for parent in level {
                for _ in 0..<4 {
                    let item: View = depth == 6 ? Probe() : View(flow: .row, alignment: .start)
                    var style = LayoutStyle(
                        flow: .row, width: .points(Double(8192 >> (2 * depth))), height: .points(16)
                    )
                    if depth == 6 { style.width = .points(1) }
                    item.layoutStyle = style
                    parent.addArrangedSubview(item)
                    next.append(item)
                }
            }
            level = next
        }
        let leaves = level.map { $0 as! Probe }
        root.layoutIfNeeded()
        let leaf = leaves.last!
        for width in [2.0, 1, 2] {
            leaf.layoutStyle.width = .points(width)
            root.layoutIfNeeded()
            root.layoutIfNeeded()
            #expect(leaf.frame.size.width == width)
        }
        #expect(leaf.placements == 4 && leaf.measurements == 4)
        #expect(leaves.dropLast().allSatisfy { $0.placements == 1 && $0.measurements == 1 })
    }

    @Test func visibilityAndDirectionInvalidateLayoutWithoutChangingLogicalPrecision() {
        let row = View(flow: .row, gap: 0.25, alignment: .start)
        let a = Probe()
        let b = Probe()
        row.setArrangedBody { [a, b] }
        row.arrange(in: Rect(x: 2, y: 5, width: 100.5, height: 20))
        a.layoutStyle.visibility = .hidden
        row.layoutIfNeeded()
        #expect(a.isHidden && b.frame.origin.x == 16.25)
        a.layoutStyle.visibility = .excluded
        row.layoutIfNeeded()
        #expect(a.frame.size == .zero && b.frame.origin.x == 0)
        a.layoutStyle.visibility = .visible
        row.layoutDirection = .rightToLeft
        row.layoutIfNeeded()
        #expect(a.frame.origin.x == 84.5 && b.frame.origin.x == 68.25)
        #expect(row.hitTest(Point(x: 86.6, y: 10)) === a)
        #expect(row.hitTest(Point(x: 86.4, y: 10)) === row)
        a.isHidden = true
        row.layoutIfNeeded()
        #expect(b.frame.origin.x == 84.5)
    }

    @Test func labelHeightAndLastBaselineFollowFinalWidth() throws {
        let row = View(flow: .row, alignment: .start)
        let label = Label("One two three four five six seven eight nine ten")
        label.lineBreakMode = .byWordWrapping
        label.numberOfLines = 12
        label.layoutStyle.width = .percent(1)
        row.addArrangedSubview(label)
        func resize(_ width: Double) throws -> LayoutResult {
            row.arrange(in: Rect(x: 0, y: 0, width: width, height: 300))
            let result = try #require(label.layoutResult)
            #expect(
                result.lastBaseline == label.frame.size.height - label.lastBaselineOffsetFromBottom)
            return result
        }
        let wide = try resize(400)
        let narrow = try resize(65)
        #expect(narrow.frame.size.height > wide.frame.size.height)
        #expect(try #require(narrow.lastBaseline) > #require(wide.lastBaseline))
        #expect(try resize(400) == wide)
    }

    @Test func cancelledAndReducedMotionRemovalsFinishExactlyOnce() {
        let root = View(flow: .column)
        let a = Probe()
        let b = Probe()
        root.setArrangedBody { [a, b] }
        root.arrange(in: Rect(x: 0, y: 0, width: 80, height: 60))
        var outcomes: [AnimationOutcome] = []
        func remove(_ view: View) {
            root.removeArrangedSubview(
                view, transition: .slideTrailingFade(), reflow: .animated(),
                completion: { outcomes.append($0) })
        }
        remove(a)
        remove(b)
        root.cancelLayoutTransitions()
        #expect(outcomes == [.cancelled, .cancelled])
        #expect(a.superview === root && b.frame.origin.y == 12)
        let initial = root.uiContext.environment
        defer { root.uiContext.updateEnvironment(initial) }
        root.uiContext.updateEnvironment(UIEnvironment(reducesMotion: true))
        remove(a)
        root.cancelLayoutTransitions()
        #expect(outcomes == [.cancelled, .cancelled, .skippedReducedMotion])
        #expect(a.superview == nil && b.frame.origin.y == 0)
    }

    @Test func reparentingAnExitingMemberCancelsItsOldMotion() {
        let source = View(flow: .column)
        let destination = View(flow: .row)
        let child = Probe()
        source.addArrangedSubview(child)
        let bounds = Rect(x: 0, y: 0, width: 80, height: 24)
        source.arrange(in: bounds)
        var outcomes: [AnimationOutcome] = []
        source.removeArrangedSubview(
            child, transition: .slideTrailingFade(duration: 0.1), reflow: .animated(),
            completion: { outcomes.append($0) })
        _ = source.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 1_000_000))
        _ = source.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 51_000_000))
        #expect(child.alphaValue < 1 && child.frame.origin.x > 0)
        destination.addArrangedSubview(child)
        destination.arrange(in: bounds)
        _ = source.uiContext.advanceFrame(FrameTime(targetPresentationNanoseconds: 201_000_000))
        #expect(child.superview === destination && source.arrangedSubviews.isEmpty)
        #expect(outcomes == [.cancelled])
        #expect(child.alphaValue == 1 && child.frame.origin.x == 0)
    }

    @Test func releasingAnOwnerCancelsActiveAndQueuedExits() {
        var owner: View? = View(flow: .column)
        weak let ref = owner
        var outcomes: [AnimationOutcome] = []
        for _ in 0..<2 {
            let child = Probe()
            owner?.addArrangedSubview(child)
            owner?.removeArrangedSubview(
                child, transition: .slideTrailingFade(), reflow: .animated(),
                completion: { outcomes.append($0) })
        }
        #expect(outcomes.isEmpty)
        owner = nil
        #expect(ref == nil)
        #expect(outcomes == [.cancelled, .cancelled])
    }

    @Test func removingOwnerDuringMeasurementKeepsOnlyTheCurrentPassAlive() {
        var root: View? = View(flow: .row)
        let child = Probe()
        weak let owner = root
        root?.addArrangedSubview(child)
        child.onMeasure = {
            root = nil
            #expect(owner != nil)
        }
        root?.arrange(in: Rect(x: 0, y: 0, width: 80, height: 24))
        #expect(owner == nil && child.superview == nil)
        #expect(child.placements == 1)
    }
}
