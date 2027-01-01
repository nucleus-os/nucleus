import Testing
import UITestSupport

@testable import BitmeadowUI

/// Random trees, styles and edits. Whatever an edit leaves in place must
/// equal what the same tree gets when it is laid out for the first time.
@MainActor
@Suite(.uiContext) struct GeneratedLayoutTests {
    init() { installTestTextBackend() }

    /// The rest are histories that once kept an outdated answer.
    nonisolated static let seeds =
        Array(1...400) + [764, 1195, 1400, 2764, 3912, 4527, 5487, 5589, 6350]

    @Test(arguments: seeds, [LayoutFlexSizing.flexible, .fill])
    func editedTreesMatchFreshTrees(seed: Int, sizing: LayoutFlexSizing) {
        var random = Random(seed: seed, sizing: sizing)
        let tree = Tree(&random)
        for step in 0..<12 {
            if step > 0 {
                for _ in 0..<(1 + random.next(3)) { tree.edit(&random) }
            }
            tree.query.view = step % 3 == 1 ? tree.nodes[random.next(tree.nodes.count)] : nil
            tree.layout()
            let fresh = tree.copy()
            for (node, copy) in zip(tree.nodes, fresh) where node.isManaged {
                let expected = description(copy.layoutResult)
                #expect(
                    description(node.layoutResult) == expected,
                    "step \(step), node \(node.index)")
            }
        }
    }

    /// Rounded past the differences that resumed sums can leave.
    private func description(_ result: LayoutResult?) -> [Double?] {
        guard let result else { return [] }
        let frame = result.frame
        let values: [Double?] = [
            frame.x, frame.y, frame.size.width, frame.size.height, result.contentInsets.left,
            result.contentInsets.right, result.contentInsets.top, result.contentInsets.bottom,
            result.overflow.left, result.overflow.right, result.overflow.top,
            result.overflow.bottom, result.firstBaseline, result.lastBaseline,
            result.visibility == .visible ? 0 : result.visibility == .hidden ? 1 : 2,
        ]
        return values.map { $0.map { ($0 * 1e5).rounded() / 1e5 } }
    }
}

/// A view to measure from inside another view's measurement.
private final class Query { var view: View? }

private class Node: View {
    var query: Query?
    var index = 0
    var length: Double?

    /// Every ancestor places it. A detached view keeps its last result.
    var isManaged: Bool {
        guard superview != nil || !arrangedSubviews.isEmpty else { return false }
        var view: View = self
        while let parent = view.superview {
            guard parent.arrangedSubviews.contains(where: { $0 === view }) else { return false }
            view = parent
        }
        return true
    }

    override func measure(_ constraints: LayoutConstraints) -> Size {
        guard let length, arrangedSubviews.isEmpty else { return super.measure(constraints) }
        if length == 37, let query, let view = query.view, view !== self {
            query.view = nil
            _ = view.measure(LayoutConstraints(maxWidth: 70))
        }
        let width = max(0, min(length, constraints.maxWidth))
        let lines = width > 0 ? (length / width).rounded(.up) : length > 0 ? 4 : 1
        return Size(width: width, height: 10 * lines)
    }
}

private final class Text: Node, LayoutBaselineProviding {
    func layoutBaselines(for size: Size) -> LayoutBaselineMetrics {
        LayoutBaselineMetrics(firstFromTop: 7, lastFromBottom: 3)
    }
}

@MainActor
private final class Tree {
    let query = Query()
    private(set) var nodes: [Node] = []
    private var containers = [0]
    private var size = Size(width: 300, height: 200)

    init(_ random: inout Random) {
        let count = 2 + random.next(30)
        for i in 0..<count {
            let isLeaf = i > 0 && random.next(2) == 0
            let node = random.next(2) == 0 && isLeaf ? Text() : Node()
            node.query = query
            node.index = i
            if isLeaf { node.length = Double(random.next(120)) } else { containers.append(i) }
            node.layoutStyle = random.style()
            nodes.append(node)
            guard i > 0 else { continue }
            let parent = nodes[containers[random.next(containers.count - (isLeaf ? 0 : 1))]]
            if random.next(12) == 0 {
                parent.addSubview(node)
            } else {
                parent.addArrangedSubview(node)
            }
        }
        nodes[0].layoutStyle.visibility = .visible
    }

    func edit(_ random: inout Random) {
        let i = random.next(nodes.count)
        let node = nodes[i]
        switch random.next(16) {
        case 0, 1: size.width = Double(60 + random.next(300))
        case 2: size.height = Double(60 + random.next(300))
        case 3, 4, 5, 6:
            guard node.length != nil else { return }
            node.length = Double(random.next(120))
            node.invalidateIntrinsicContentSize()
        case 7, 8, 9: node.layoutStyle = random.style()
        case 10: if i > 0 { node.isHidden.toggle() }
        case 11:
            guard random.next(3) == 0 else { return }
            let root = nodes[0]
            root.layoutDirection =
                root.layoutDirection == .leftToRight ? .rightToLeft : .leftToRight
        case 12: if i > 0 { node.removeFromSuperview() }
        case 13, 14:
            let parent = nodes[containers[random.next(containers.count)]]
            guard i > 0, node.superview == nil || parent !== nodes[0] else { return }
            node.removeFromSuperview()
            parent.addArrangedSubview(node)
            if node.superview === parent, parent.subviews.count > 1 {
                parent.insertSubview(node, at: random.next(parent.subviews.count))
            }
        default: _ = node.measure(LayoutConstraints(maxWidth: Double(random.next(200))))
        }
    }

    func layout() {
        nodes[0].frame = Rect(x: 0, y: 0, width: size.width, height: size.height)
        for node in nodes where node.superview == nil { node.layoutIfNeeded() }
    }

    /// The same hierarchy from new views.
    func copy() -> [Node] {
        let copies = nodes.map { node in
            let copy = node is Text ? Text() : Node()
            copy.length = node.length
            copy.layoutStyle = node.layoutStyle
            copy.isHidden = node.collapsesLayout
            return copy
        }
        for (node, copy) in zip(nodes, copies) {
            for case let child as Node in node.subviews {
                if node.arrangedSubviews.contains(where: { $0 === child }) {
                    copy.addArrangedSubview(copies[child.index])
                } else {
                    copy.addSubview(copies[child.index])
                }
            }
        }
        for (node, copy) in zip(nodes, copies) where node.superview == nil {
            copy.layoutDirection = node.layoutDirection
            copy.frame = node.frame
            copy.layoutIfNeeded()
        }
        return copies
    }
}

private struct Random {
    private var state: UInt64
    private let sizing: LayoutFlexSizing

    init(seed: Int, sizing: LayoutFlexSizing) {
        self.sizing = sizing
        state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15
        for _ in 0..<5 { _ = next(2) }
    }

    mutating func next(_ limit: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(limit))
    }

    private mutating func length() -> LayoutLength {
        switch next(9) {
        case 0, 1: .points(Double(next(80)))
        case 2: .percent(Double(next(9)) / 8)
        case 3: .minContent
        case 4: .maxContent
        default: .auto
        }
    }

    private mutating func distance() -> LayoutDistance {
        switch next(9) {
        case 0: .points(Double(next(80)))
        case 1: .percent(Double(next(9)) / 8)
        default: .auto
        }
    }

    private mutating func offset() -> LayoutDistance {
        next(3) == 0
            ? .percent(Double(next(5) - 2) / 8) : .points(Double(next(60) - 20))
    }

    private mutating func insets() -> LayoutInsets {
        next(4) == 0
            ? LayoutInsets(
                top: Double(next(5)), right: Double(next(5)), bottom: Double(next(5)),
                left: Double(next(5))) : LayoutInsets()
    }

    private mutating func alignment() -> LayoutAlignment {
        [.start, .end, .center, .stretch, .firstBaseline, .lastBaseline][next(6)]
    }

    private mutating func distribution() -> LayoutDistribution {
        [.start, .end, .center, .spaceBetween, .spaceAround, .spaceEvenly, .stretch][next(7)]
    }

    private mutating func track() -> LayoutTrack {
        switch next(8) {
        case 0: .fixed(Double(next(60)))
        case 1: .percent(Double(next(5)) / 8)
        case 2: .minContent
        case 3: .maxContent
        case 4: .bounded(minimum: Double(next(20)), maximum: Double(next(80)))
        case 5: .fraction(Double(next(4)) / 2)
        default: .auto
        }
    }

    private mutating func placement() -> LayoutPlacement {
        LayoutPlacement(start: next(2) == 0 ? nil : next(5), span: 1 + next(3))
    }

    // The order of the draws is part of every seed.
    mutating func style() -> LayoutStyle {
        var style = LayoutStyle(flow: next(2) == 0 ? .row : .column)
        style.width = length()
        style.height = length()
        if next(3) == 0 {
            style.minWidth = distance()
            style.maxWidth = distance()
            style.minHeight = distance()
            style.maxHeight = distance()
        }
        if next(3) == 0 { style.basis = length() }
        style.grow = Double(next(3))
        style.shrink = Double(next(3))
        style.gap = Double(next(6))
        if next(4) == 0 { style.rowGap = Double(next(6)) }
        if next(4) == 0 { style.columnGap = Double(next(6)) }
        style.alignItems = alignment()
        if next(4) == 0 { style.alignSelf = alignment() }
        if next(3) == 0 { style.justifyContent = distribution() }
        if next(4) == 0 { style.alignContent = distribution() }
        if next(4) == 0 { style.wrap = next(3) == 0 ? .wrapReverse : .wrap }
        if next(6) == 0 {
            style.flexSizing = [.flexible, .equal, .proportional, .equalSpacing][next(4)]
        } else {
            style.flexSizing = sizing
        }
        if next(6) == 0 { style.reverse = true }
        if next(8) == 0 { style.aspectRatio = Double(1 + next(4)) / 2 }
        if next(6) == 0 { style.visibility = next(2) == 0 ? .hidden : .excluded }
        if next(5) == 0 { style.position = next(3) == 0 ? .static : .absolute }
        if next(5) == 0 { style.offsets.left = offset() }
        if next(5) == 0 { style.offsets.right = offset() }
        if next(5) == 0 { style.offsets.top = offset() }
        if next(5) == 0 { style.offsets.bottom = offset() }
        if next(5) == 0 { style.overflow = next(2) == 0 ? .clip : .scroll }
        style.margin = insets()
        style.padding = insets()
        style.border = insets()
        if next(3) == 0 {
            style.grid = LayoutGrid(
                columns: (0..<next(4)).map { _ in track() },
                rows: (0..<next(3)).map { _ in track() }, autoColumn: track(), autoRow: track())
            if next(2) == 0 { style.justifyItems = alignment() }
        }
        if next(4) == 0 { style.justifySelf = alignment() }
        if next(4) == 0 { style.gridColumn = placement() }
        if next(4) == 0 { style.gridRow = placement() }
        return style
    }
}
