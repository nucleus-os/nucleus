private extension LayoutAxis {
    func resolving(_ length: LayoutLength) -> LayoutAxis {
        let target: Double?
        switch length {
        case .auto: target = nil
        case .points(let value): target = extent(value)
        case .percent(let fraction):
            target = percentageBase.map { min(.greatestFiniteMagnitude, extent(fraction) * $0) }
        }
        // Consume the base here. A change to an unused base cannot reflow text.
        return LayoutAxis(
            minimum: minimum, available: available, definite: target.map(constrain) ?? definite)
    }

    func inset(_ amount: Double) -> LayoutAxis {
        var space = available
        if case .limited(let upper) = space { space = .limited(upper - amount) }
        return LayoutAxis(
            minimum: minimum - amount, available: space, definite: definite.map { $0 - amount })
    }

    func child(main: Bool) -> LayoutAxis {
        let space: LayoutSpace
        switch available {
        case .minContent, .maxContent: space = available
        default: space = main ? .unbounded : definite.map(LayoutSpace.limited) ?? available
        }
        return LayoutAxis(available: space, percentageBase: definite)
    }
}

/// A single resolved key keeps resize history bounded. Local changes discard
/// the entry, so its lifetime also identifies the current subtree revision.
struct Sizing: Sendable {
    let key: LayoutProposal
    let metrics: LayoutMetrics
}

private struct Box {
    let style: LayoutStyle
    let key: LayoutProposal

    init(_ style: LayoutStyle, _ proposal: LayoutProposal) {
        self.style = style
        var resolved = proposal
        resolved.width = proposal.width.resolving(style.width)
        resolved.height = proposal.height.resolving(style.height)
        key = resolved
    }

    var content: LayoutProposal {
        var inner = key
        inner.width = key.width.inset(style.padding.horizontal)
        inner.height = key.height.inset(style.padding.vertical)
        return inner
    }

    var children: LayoutProposal {
        var offer = content
        offer.width = offer.width.child(main: style.flow == .row)
        offer.height = offer.height.child(main: style.flow == .column)
        return offer
    }

    func resolve(_ inner: LayoutMetrics) -> LayoutMetrics {
        let padding = style.padding
        let width = key.width.constrain(sum(inner.size.width, padding.horizontal))
        let height = key.height.constrain(sum(inner.size.height, padding.vertical))
        return LayoutMetrics(
            size: LayoutSize(width: width, height: height),
            firstBaseline: inner.firstBaseline.map { sum(padding.top, $0) },
            lastBaseline: inner.lastBaseline.map { sum(padding.top, $0) })
    }
}

private struct Measurement<Node> {
    let node: Node
    let box: Box
    let count: Int
    var index = 0
    var width = 0.0
    var height = 0.0
    var first: Double?
    var last: Double?

    mutating func append(_ child: LayoutMetrics) {
        let row = box.style.flow == .row
        let gap = index == 0 ? 0 : extent(box.style.gap)
        let y = row ? 0 : sum(height, gap)
        if first == nil, let value = child.firstBaseline { first = sum(y, value) }
        if let value = child.lastBaseline { last = sum(y, value) }
        width = row ? sum(sum(width, gap), child.size.width) : max(width, child.size.width)
        height = row ? max(height, child.size.height) : sum(y, child.size.height)
        index += 1
    }

    var metrics: LayoutMetrics {
        LayoutMetrics(
            size: LayoutSize(width: width, height: height), firstBaseline: first, lastBaseline: last
        )
    }
}

private struct Placement<Node> {
    let node: Node
    let box: Box
    let metrics: LayoutMetrics
    let count: Int
    var x = 0.0
    var y = 0.0
    var index = 0
    var cursor = 0.0
    var overflow = LayoutInsets()

    mutating func position(_ child: LayoutSize) -> (Double, Double) {
        let row = box.style.flow == .row
        let padding = box.style.padding
        if index != 0 { cursor = sum(cursor, extent(box.style.gap)) }
        let inline = row ? cursor : 0
        let x =
            box.key.direction == .leftToRight
            ? sum(padding.left, inline)
            : metrics.size.width - sum(sum(padding.right, inline), child.width)
        let y = sum(padding.top, row ? 0 : cursor)
        cursor = sum(cursor, row ? child.width : child.height)
        index += 1
        return (x, y)
    }

    mutating func include(_ child: LayoutResult) {
        let frame = child.frame
        let extra = child.overflow
        overflow = LayoutInsets(
            top: max(overflow.top, extra.top - frame.y),
            right: max(
                overflow.right,
                sum(sum(frame.x, frame.size.width), extra.right) - metrics.size.width),
            bottom: max(
                overflow.bottom,
                sum(sum(frame.y, frame.size.height), extra.bottom) - metrics.size.height),
            left: max(overflow.left, sum(extra.left, -frame.x)))
    }

    var result: LayoutResult {
        LayoutResult(
            frame: LayoutFrame(x: x, y: y, size: metrics.size), contentInsets: box.style.padding,
            overflow: overflow, firstBaseline: metrics.firstBaseline,
            lastBaseline: metrics.lastBaseline)
    }
}

/// A synchronous solver that borrows a host for one operation at a time.
/// Traversal uses an explicit stack proportional to depth.
public enum LayoutSolver {
    /// Invalidates the changed contribution and its ancestor path. Report a
    /// membership change at both parents after moving a child.
    public static func invalidate<Host: LayoutHost>(
        _ node: Host.Node, _ change: LayoutChange, in host: inout Host
    ) {
        var current: Host.Node? = node
        while let next = current, !host[layout: next].dirty {
            host[layout: next].evict()
            host[layout: next].dirty = true
            current = host.parent(of: next)
        }
    }

    /// Queries the outer size and baselines without changing published results.
    public static func measure<Host: LayoutHost>(
        _ root: Host.Node, proposal: LayoutProposal = .init(), in host: inout Host
    ) -> LayoutMetrics {
        let box = Box(host.style(of: root), proposal)
        return size(root, box: box, in: &host)
    }

    private static func size<Host: LayoutHost>(
        _ root: Host.Node, box: Box, in host: inout Host
    ) -> LayoutMetrics {
        if let hit = host[layout: root].sizing, hit.key == box.key { return hit.metrics }
        var stack = [Measurement(node: root, box: box, count: host.childCount(of: root))]
        while true {
            let top = stack.count - 1
            let entry = stack[top]
            if entry.index < entry.count {
                let child = host.child(at: entry.index, of: entry.node)
                let childBox = Box(host.style(of: child), entry.box.children)
                if let hit = host[layout: child].sizing, hit.key == childBox.key {
                    stack[top].append(hit.metrics)
                } else {
                    stack.append(
                        Measurement(node: child, box: childBox, count: host.childCount(of: child)))
                }
                continue
            }
            let inner =
                entry.count == 0
                ? host.measure(entry.node, proposal: entry.box.content) : entry.metrics
            let metrics = entry.box.resolve(inner)
            host[layout: entry.node].sizing = Sizing(key: entry.box.key, metrics: metrics)
            host[layout: entry.node].dirty = false
            stack.removeLast()
            if stack.isEmpty { return metrics }
            stack[top - 1].append(metrics)
        }
    }

    /// Publishes parent-local results and returns each changed identity once.
    /// First placement reports the entire tree. A clean pass skips all children.
    @discardableResult
    public static func layout<Host: LayoutHost>(
        _ root: Host.Node, proposal: LayoutProposal = .init(), in host: inout Host
    ) -> [Host.Node] {
        let box = Box(host.style(of: root), proposal)
        if host[layout: root].placement == box.key, let previous = host[layout: root].result {
            if previous.frame.x == 0 && previous.frame.y == 0 { return [] }
            // A detached subtree can become a root with unchanged sizing inputs.
            host[layout: root].result = previous.at(x: 0, y: 0)
            return [root]
        }
        let metrics = size(root, box: box, in: &host)
        var stack = [
            Placement(node: root, box: box, metrics: metrics, count: host.childCount(of: root))
        ]
        var changed: [Host.Node] = []
        while !stack.isEmpty {
            let top = stack.count - 1
            let entry = stack[top]
            if entry.index < entry.count {
                let child = host.child(at: entry.index, of: entry.node)
                let childBox = Box(host.style(of: child), entry.box.children)
                if host[layout: child].placement == childBox.key,
                    let previous = host[layout: child].result
                {
                    // A translation moves only the subtree root in parent-local coordinates.
                    let (x, y) = stack[top].position(previous.frame.size)
                    let result = previous.at(x: x, y: y)
                    if result != previous {
                        host[layout: child].result = result
                        changed.append(child)
                    }
                    stack[top].include(result)
                } else {
                    // A different sizing query may have displaced this child's entry.
                    let measured = size(child, box: childBox, in: &host)
                    let (x, y) = stack[top].position(measured.size)
                    stack.append(
                        Placement(
                            node: child, box: childBox, metrics: measured,
                            count: host.childCount(of: child), x: x, y: y))
                }
                continue
            }
            let result = entry.result
            if result != host[layout: entry.node].result {
                host[layout: entry.node].result = result
                changed.append(entry.node)
            }
            host[layout: entry.node].placement = entry.box.key
            stack.removeLast()
            if top > 0 { stack[top - 1].include(result) }
        }
        return changed
    }
}
