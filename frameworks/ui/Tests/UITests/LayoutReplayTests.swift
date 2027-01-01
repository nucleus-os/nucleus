import Testing
import UITestSupport
@testable import BitmeadowUI

@MainActor
@Suite(.uiContext) struct LayoutReplayTests {
    init() { installTestTextBackend() }

    private struct Delivery {
        let attachment: UInt64
        let frame: Rect
    }

    private final class Probe: View, LayoutBaselineProviding {
        var width = 20.0
        var deliveries: [Delivery] = []

        override func measure(_ constraints: LayoutConstraints) -> Size {
            if !arrangedSubviews.isEmpty { return super.measure(constraints) }
            let w = constraints.constrain(Size(width: width, height: 0)).width
            return constraints.constrain(Size(width: w, height: w < 36 ? 24 : 12))
        }

        func layoutBaselines(for size: Size) -> LayoutBaselineMetrics {
            LayoutBaselineMetrics(firstFromTop: 8, lastFromBottom: 3)
        }

        override func arrange(in rect: Rect) {
            deliveries.append(Delivery(attachment: attachmentGeneration, frame: rect))
            super.arrange(in: rect)
        }
    }

    private enum Mismatch: Equatable {
        case geometry, delivery, staleAttachment
    }

    // The expected delta comes from two independently rebuilt results. Never
    // use the observed frame or the observed callbacks to decide what changed.
    private func mismatch(
        _ view: Probe, expected: LayoutResult, previous: LayoutResult?, root: Bool
    ) -> Mismatch? {
        let f = expected.frame
        let frame = Rect(x: f.x, y: f.y, width: f.size.width, height: f.size.height)
        guard view.layoutResult == expected, view.frame == frame else { return .geometry }
        for callback in view.deliveries {
            if callback.attachment != view.attachmentGeneration { return .staleAttachment }
            if callback.frame != frame { return .delivery }
        }
        return view.deliveries.count == (!root && previous != expected ? 1 : 0) ? nil : .delivery
    }

    @Test func removingPendingSiblingsPreservesEditsAfterReorderAndSlotReuse() throws {
        let row = View(flow: .row, alignment: .start)
        let first = Probe()
        let middle = Probe()
        let last = Probe()
        row.replaceArrangedSubviews(with: [first, middle, last])
        row.arrange(in: Rect(x: 0, y: 0, width: 160, height: 32))
        let retired = try #require(middle.layoutAttachment?.slot)
        let generation = middle.attachmentGeneration
        for leaf in [first, middle, last] {
            leaf.deliveries = []
            leaf.width = 30
            leaf.invalidateIntrinsicContentSize()
        }
        row.removeArrangedSubview(middle)
        let replacement = Probe()
        row.addArrangedSubview(replacement)
        #expect(middle.attachmentGeneration != generation)
        #expect(replacement.layoutAttachment?.slot == retired && replacement.id != middle.id)
        last.width = 41
        last.invalidateIntrinsicContentSize()
        row.removeArrangedSubview(first)
        #expect(row.measure(.unconstrained).width == 61)
        row.replaceArrangedSubviews(with: [replacement, last])
        last.width = 44
        last.invalidateIntrinsicContentSize()
        #expect(row.measure(.unconstrained).width == 64)
        #expect(last.deliveries.isEmpty && replacement.deliveries.isEmpty)
        LayoutScheduler.run(roots: [row])
        #expect(first.deliveries.isEmpty && middle.deliveries.isEmpty)
        #expect(replacement.deliveries.count == 1 && last.deliveries.count == 1)
        #expect(last.frame.origin.x == 20 && last.frame.size.width == 44)
        #expect(!LayoutScheduler.hasPendingWork(roots: [row]))
    }

    @Test func batchesAndMovesBetweenDirtyRoots() throws {
        // Keep stock shrink and stretch, including after the cross-root move.
        var widths = [18.0, 24, 42, 45, 50]
        var order = [[0, 1], [2, 3], [4]]
        func mount() -> ([View], [View], [Probe]) {
            let roots = [View(flow: .column), View(flow: .column)]
            let rows = order.map { _ in View(flow: .row) }
            let leaves = widths.map { width in
                let leaf = Probe()
                leaf.width = width
                return leaf
            }
            for i in rows.indices {
                roots[i == 2 ? 1 : 0].addArrangedSubview(rows[i])
                for id in order[i] { rows[i].addArrangedSubview(leaves[id]) }
            }
            for root in roots { root.frame = Rect(x: 0, y: 0, width: 120, height: 90) }
            return (roots, rows, leaves)
        }
        let (roots, rows, leaves) = mount()
        var previous = [LayoutResult?](repeating: nil, count: leaves.count)
        func check() throws {
            LayoutScheduler.run(roots: roots)
            let (freshRoots, freshRows, freshLeaves) = mount()
            LayoutScheduler.run(roots: freshRoots)
            for (view, fresh) in zip(roots + rows, freshRoots + freshRows) {
                #expect(view.layoutResult == fresh.layoutResult && view.frame == fresh.frame)
            }
            for i in rows.indices {
                #expect(rows[i].arrangedSubviews.map(\.id) == order[i].map { leaves[$0].id })
            }
            for (i, leaf) in leaves.enumerated() {
                let expected = try #require(freshLeaves[i].layoutResult)
                let issue = mismatch(leaf, expected: expected, previous: previous[i], root: false)
                #expect(issue == nil)
                previous[i] = expected
                leaf.deliveries = []
            }
            #expect(!LayoutScheduler.hasPendingWork(roots: roots))
        }
        func change(_ id: Int, _ width: Double) {
            widths[id] = width
            leaves[id].width = width
            leaves[id].invalidateIntrinsicContentSize()
        }
        try check()
        change(0, 38)
        change(1, 33)
        try check()
        change(0, 28)
        change(2, 46)
        try check()
        change(1, 52)
        change(4, 75)
        let old = leaves[1].attachmentGeneration
        order[2].append(order[0].removeLast())
        rows[2].addArrangedSubview(leaves[1])
        #expect(leaves[1].attachmentGeneration != old)
        #expect(roots.allSatisfy { $0.needsLayout })
        let before = leaves.map(\.layoutResult)
        _ = roots[1].measure(.unconstrained)
        #expect(before == leaves.map(\.layoutResult))
        #expect(roots.allSatisfy { $0.needsLayout })
        try check()
        try check()
    }

    @Test func replayRejectsStaleMeasurementsMissingChangesAndOldAttachments() throws {
        func row(_ width: Double) -> (View, Probe) {
            let row = View(flow: .row)
            let leaf = Probe()
            leaf.width = width
            row.addArrangedSubview(leaf)
            row.frame = Rect(x: 0, y: 0, width: 120, height: 30)
            row.layoutIfNeeded()
            return (row, leaf)
        }
        let (root, leaf) = row(20)
        let prior = try #require(leaf.layoutResult)
        let expected = try #require(row(48).1.layoutResult)
        // Omit invalidation deliberately. The stale result must be detected
        // even when the corresponding frame and delivery list agree with it.
        leaf.deliveries = []
        leaf.width = 48
        root.layoutIfNeeded()
        #expect(mismatch(leaf, expected: expected, previous: prior, root: false) == .geometry)
        leaf.invalidateIntrinsicContentSize()
        root.layoutIfNeeded()
        #expect(mismatch(leaf, expected: expected, previous: prior, root: false) == nil)
        let old = leaf.deliveries
        leaf.deliveries = []
        #expect(mismatch(leaf, expected: expected, previous: prior, root: false) == .delivery)
        leaf.removeFromSuperview()
        root.addArrangedSubview(leaf)
        root.layoutIfNeeded()
        leaf.deliveries = old
        let stale = mismatch(leaf, expected: expected, previous: prior, root: false)
        #expect(stale == .staleAttachment)
    }

    // Same random stream and edits as the owned-tree replay. Rebuild from
    // the model after each step, including order, detached IDs and direction.
    @Test(arguments: [UInt64(7), 37, 541])
    func mixedEditsMatchFreshViews(seed: UInt64) throws {
        var random = seed
        func next(_ bound: Int) -> Int {
            random = random &* 6364136223846793005 &+ 1442695040888963407
            return Int(random >> 32) % bound
        }
        var styles = Array(repeating: LayoutStyle(), count: 19)
        styles[0].grid = LayoutGrid(columns: [.fraction(2), .fraction(1)])
        styles[0].columnGap = 3
        styles[1].flow = .row
        styles[1].wrap = .wrap
        styles[2].grid = LayoutGrid(columns: [.auto, .fraction(1)])
        var order = [[1, 2], Array(3..<11), Array(11..<19)]
        var width = 160.0
        var direction = LayoutDirection.leftToRight
        func create(_ id: Int) -> Probe {
            let view = Probe()
            view.layoutStyle = styles[id]
            view.width = Double(10 + id * 3)
            return view
        }
        func mount() -> [Int: Probe] {
            var nodes = [0: create(0)]
            for parent in order.indices {
                for id in order[parent] {
                    nodes[id] = create(id)
                    nodes[parent]!.addArrangedSubview(nodes[id]!)
                }
            }
            return nodes
        }
        func solve(_ root: Probe) {
            root.layoutDirection = direction
            root.frame = Rect(x: 0, y: 0, width: width, height: 240)
            root.layoutIfNeeded()
        }
        var nodes = mount()
        var previous: [Int: LayoutResult] = [:]
        for step in 0..<160 {
            let id = 3 + next(styles.count - 3)
            let parent = 1 + next(2)
            let action = next(7)
            if let node = nodes[id] {
                switch action {
                case 0, 1:
                    for i in 1...2 { order[i].removeAll { $0 == id } }
                    let position = next(order[parent].count + 1)
                    order[parent].insert(id, at: position)
                    nodes[parent]!.addArrangedSubview(node)
                    nodes[parent]!.insertSubview(node, at: position)
                case 2:
                    for i in 1...2 { order[i].removeAll { $0 == id } }
                    node.removeFromSuperview()
                    nodes[id] = nil
                case 3:
                    width = Double(80 + next(200))
                    direction = next(2) == 0 ? .leftToRight : .rightToLeft
                default:
                    var style = LayoutStyle()
                    if action != 4 {
                        style.width = .percent(Double(next(5)) / 4)
                        style.padding = LayoutInsets(top: Double(next(6)))
                        style.gridColumn = LayoutPlacement(span: 1 + next(2))
                        style.visibility = [.visible, .excluded, .hidden][next(3)]
                        style.position = [.relative, .absolute][next(2)]
                        style.offsets.right = .points(Double(next(20)))
                    }
                    styles[id] = style
                    node.layoutStyle = style
                }
            } else {
                let node = create(id)
                nodes[id] = node
                order[parent].append(id)
                nodes[parent]!.addArrangedSubview(node)
            }
            let root = nodes[0]!
            if step % 13 == 0 {
                for view in nodes.values { view.evictLayoutCache() }
                root.setNeedsLayout()
            }
            if step % 7 == 0 {
                let published = nodes.mapValues(\.layoutResult)
                _ = root.measure(.unconstrained)
                #expect(nodes.mapValues(\.layoutResult) == published)
            }
            solve(root)
            let fresh = mount()
            solve(fresh[0]!)
            var expected: [Int: LayoutResult] = [:]
            for id in fresh.keys.sorted() {
                let view = try #require(nodes[id])
                let result = try #require(fresh[id]?.layoutResult)
                let issue = mismatch(
                    view, expected: result, previous: previous[id], root: id == 0)
                #expect(issue == nil, "step \(step), view \(id)")
                view.deliveries = []
                expected[id] = result
            }
            previous = expected
        }
    }

    @Test func deepViewTreeMeasuresAndInvalidatesIteratively() {
        let leaf = Probe()
        var chain: [View] = [leaf]
        for _ in 0..<8192 {
            let parent = View(flow: .column)
            parent.addArrangedSubview(chain.last!)
            chain.append(parent)
        }
        #expect(chain.last!.measure(.unconstrained).width == 20)
        chain.last!.frame = Rect(x: 0, y: 0, width: 100, height: 100)
        chain.last!.layoutIfNeeded()
        #expect(leaf.frame.size.width == 100)
        leaf.width = 42
        leaf.invalidateIntrinsicContentSize()
        #expect(chain.last!.measure(.unconstrained).width == 42)
        chain.last!.layoutIfNeeded()
        #expect(!chain.last!.needsLayout && !leaf.needsLayout)
        // Release from the root while every child still has a strong owner.
        while !chain.isEmpty { chain.removeLast() }
    }
}
