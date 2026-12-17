// Static ancestors forward the containing padding box, translated to
// their local coordinate system. Positioned ancestors start a new one.
struct PlacementKey: Equatable, Sendable {
    var proposal: LayoutProposal
    var visibility: LayoutVisibility
    var inherited: LayoutFrame?
}

private struct Absolute {
    let block: LayoutFrame
    let left: Double?
    let right: Double?
    let top: Double?
    let bottom: Double?
    let margin: LayoutInsets
    let rtl: Bool
    let key: LayoutProposal

    init(_ style: LayoutStyle, block: LayoutFrame, proposal: LayoutProposal) {
        self.block = block
        let width = block.size.width
        let height = block.size.height
        margin = style.margin
        left = style.offsets.left.offset(width)
        right = style.offsets.right.offset(width)
        top = style.offsets.top.offset(height)
        bottom = style.offsets.bottom.offset(height)
        rtl = proposal.direction == .rightToLeft
        let w = max(0, coordinate(width - (left ?? 0) - (right ?? 0) - margin.horizontal))
        let h = max(0, coordinate(height - (top ?? 0) - (bottom ?? 0) - margin.vertical))
        var offer = proposal
        offer.width = LayoutAxis(
            available: style.width == .auto ? .limited(w) : .unbounded,
            definite: style.width == .auto && left != nil && right != nil ? w : nil,
            percentageBase: width)
        offer.height = LayoutAxis(
            available: style.height == .auto ? .limited(h) : .unbounded,
            definite: style.height == .auto && top != nil && bottom != nil ? h : nil,
            percentageBase: height)
        key = style.resolve(offer)
    }

    func position(_ size: LayoutSize) -> (Double, Double) {
        let fromRight = rtl ? right != nil || left == nil : right != nil && left == nil
        let x =
            fromRight
            ? block.size.width - (right ?? 0) - margin.right - size.width
            : (left ?? 0) + margin.left
        let y =
            top == nil && bottom != nil
            ? block.size.height - (bottom ?? 0) - margin.bottom - size.height
            : (top ?? 0) + margin.top
        return (coordinate(block.x + x), coordinate(block.y + y))
    }
}

private struct Placement<Node> {
    let node: Node
    let key: PlacementKey
    let sizing: Sizing
    let count: Int
    let x: Double
    let y: Double
    let style: LayoutStyle
    var index = 0
    var flowIndex = 0
    var overflow = LayoutInsets()

    var block: LayoutFrame {
        if let inherited = key.inherited { return inherited }
        let border = style.border
        let size = sizing.metrics.size
        return LayoutFrame(
            x: border.left, y: border.top,
            size: LayoutSize(
                width: size.width - border.horizontal, height: size.height - border.vertical))
    }

    mutating func include(_ child: LayoutResult, propagation: LayoutOverflow) {
        if child.visibility == .excluded { return }
        let frame = child.frame
        let extra = propagation == .visible ? child.overflow : LayoutInsets()
        let size = sizing.metrics.size
        overflow = LayoutInsets(
            top: max(overflow.top, coordinate(extra.top - frame.y)),
            right: max(
                overflow.right, coordinate(frame.x + frame.size.width + extra.right - size.width)),
            bottom: max(
                overflow.bottom,
                coordinate(frame.y + frame.size.height + extra.bottom - size.height)),
            left: max(overflow.left, coordinate(extra.left - frame.x)))
    }

    var result: LayoutResult {
        let metrics = sizing.metrics
        return LayoutResult(
            visibility: key.visibility, frame: LayoutFrame(x: x, y: y, size: metrics.size),
            contentInsets: key.visibility == .excluded ? LayoutInsets() : style.insets,
            overflow: overflow, firstBaseline: metrics.firstBaseline,
            lastBaseline: metrics.lastBaseline)
    }
}

extension LayoutSolver {
    /// Publishes parent-local results and returns each changed identity once.
    /// First placement reports the entire tree. A clean pass skips all children.
    @discardableResult
    public static func layout<Host: LayoutHost>(
        _ root: Host.Node, proposal: LayoutProposal = .init(), in host: inout Host
    ) -> [Host.Node] {
        let style = host.style(of: root)
        let rootKey = PlacementKey(proposal: style.resolve(proposal), visibility: style.visibility)
        if host[layout: root].placement == rootKey, let previous = host[layout: root].result {
            if previous.frame.x == 0 && previous.frame.y == 0 { return [] }
            host[layout: root].result = previous.at(x: 0, y: 0)
            return [root]
        }
        let zero = Sizing(key: LayoutProposal(), metrics: LayoutMetrics())
        let sizing =
            style.visibility == .excluded ? zero : size(root, key: rootKey.proposal, in: &host)
        var stack = [
            Placement(
                node: root, key: rootKey, sizing: sizing, count: host.childCount(of: root),
                x: 0, y: 0, style: style)
        ]
        var changed: [Host.Node] = []
        while !stack.isEmpty {
            let top = stack.count - 1
            let parent = stack[top]
            if parent.index == parent.count {
                let result = parent.result
                if result != host[layout: parent.node].result {
                    host[layout: parent.node].result = result
                    changed.append(parent.node)
                }
                host[layout: parent.node].placement = parent.key
                host[layout: parent.node].dirty = false
                stack.removeLast()
                if top > 0 { stack[top - 1].include(result, propagation: parent.style.overflow) }
                continue
            }
            let child = host.child(at: parent.index, of: parent.node)
            stack[top].index += 1
            let childStyle = host.style(of: child)
            var visibility = childStyle.visibility
            if parent.key.visibility == .excluded {
                visibility = .excluded
            } else if parent.key.visibility == .hidden && visibility == .visible {
                visibility = .hidden
            }
            var plan: ChildPlan
            if visibility == .excluded {
                plan = ChildPlan(index: parent.index, key: zero.key)
            } else if childStyle.position == .absolute {
                let absolute = Absolute(
                    childStyle, block: parent.block, proposal: parent.key.proposal)
                let measured = size(child, key: absolute.key, in: &host)
                let (x, y) = absolute.position(measured.metrics.size)
                plan = ChildPlan(index: parent.index, key: absolute.key, x: x, y: y)
            } else {
                plan = parent.sizing.children[parent.flowIndex]
                stack[top].flowIndex += 1
            }
            var key = PlacementKey(proposal: plan.key, visibility: visibility)
            if childStyle.position == .static && visibility != .excluded {
                let block = parent.block
                key.inherited = LayoutFrame(
                    x: coordinate(block.x - plan.x), y: coordinate(block.y - plan.y),
                    size: block.size)
            }
            if host[layout: child].placement == key, let previous = host[layout: child].result {
                let result = previous.at(x: plan.x, y: plan.y)
                if result != previous {
                    host[layout: child].result = result
                    changed.append(child)
                }
                stack[top].include(result, propagation: childStyle.overflow)
            } else {
                let measured =
                    visibility == .excluded ? zero : size(child, key: plan.key, in: &host)
                stack.append(
                    Placement(
                        node: child, key: key, sizing: measured, count: host.childCount(of: child),
                        x: plan.x, y: plan.y, style: childStyle))
            }
        }
        return changed
    }
}
