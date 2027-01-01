public import BitmeadowGeometry

/// A parent-local arrangement. Return the size of the content, placing
/// each in-flow child once, including on size queries. The solver may
/// repeat or skip the calculation. Keep it free of other side effects.
@MainActor
public protocol LayoutContainer {
    /// The constraints and origins are inside the parent's border and padding.
    func layout(in constraints: LayoutConstraints, children: borrowing LayoutChildren) -> Size
}

/// A child's answer to one offer. Both baselines are measured from its top.
public struct LayoutMeasurement: Sendable {
    public let size: Size
    public let firstBaseline: Double?
    public let lastBaseline: Double?

    fileprivate init(_ metrics: Metrics) {
        size = Size(width: metrics.size.width, height: metrics.size.height)
        firstBaseline = metrics.first.optional
        lastBaseline = metrics.last.optional
    }
}

/// Borrowed for one calculation. The indices follow native order and
/// omit collapsed and absolutely positioned children. No view escapes
/// through this interface.
@MainActor
public struct LayoutChildren: ~Copyable, ~Sendable {
    fileprivate let plan: PlacementPlan
    fileprivate let pass: LayoutPass
    fileprivate let base: Extent
    /// Inline direction. Origins use physical coordinates in both directions.
    public let direction: LayoutDirection

    /// The number of participants.
    public var count: Int { plan.items.count }
    /// The indices accepted by measurement and placement.
    public var indices: Range<Int> { plan.items.indices }

    /// Space to allow outside a child's measured box.
    public func margins(at index: Int) -> LayoutInsets { plan.items[index].margin }

    /// Ask without moving the child. Repeated offers share the solver's answers.
    public func measure(_ index: Int, in constraints: LayoutConstraints = .unconstrained)
        -> LayoutMeasurement
    {
        LayoutMeasurement(answer(index, constraints).1)
    }

    /// Choose a final offer and the origin of the child's box. Only a
    /// placement pass delivers frames, in native order after this callback.
    @discardableResult
    public func place(
        _ index: Int, at origin: Point, in constraints: LayoutConstraints = .unconstrained
    ) -> LayoutMeasurement {
        precondition(plan.items[index].origin == nil, "Place each layout child once")
        let (offer, metrics) = answer(index, constraints)
        plan.items[index].origin = Extent(width: coordinate(origin.x), height: coordinate(origin.y))
        plan.items[index].offer = offer
        plan.items[index].metrics = metrics
        return LayoutMeasurement(metrics)
    }

    private func answer(_ index: Int, _ constraints: LayoutConstraints) -> (Offer, Metrics) {
        pass.store.measureChild(
            plan.items[index].node, constraints.proposal.offer, base: base, pass: pass)
    }
}

/// Only a custom callback needs a plan. Nested measurements have independent
/// plans and borrow the same tree. Nothing here survives the calculation.
@MainActor
private final class PlacementPlan {
    struct Item {
        let node: Int32
        let margin: LayoutInsets
        var origin: Extent?
        var offer = Offer()
        var metrics = Metrics()
    }

    var items: [Item] = []
    var asides: [Aside] = []

    init(_ parent: View, _ tree: inout LayoutTree) {
        items.reserveCapacity(parent.layoutMemberCount)
        for (native, child) in parent.childViews.enumerated() where child.childSlot.participates {
            let node = child.layoutAttachment!.slot
            let i = Int(node)
            tree.links[i].native = Int32(native)
            tree.links[i].ordinal = -1
            let style = tree.styles[i]
            if style.inFlow {
                let margin = style.rare < 0 ? LayoutInsets() : tree.rare[style.rare].margin
                items.append(Item(node: node, margin: margin))
            } else {
                asides.append(Aside(node: node, before: items.count))
            }
        }
    }
}

extension LayoutTree {
    mutating func customLayout(_ node: Int32, _ offer: Offer, _ pass: LayoutPass) -> Metrics {
        let parent = views[Int(node)].view
        let layout = parent.layoutContainer!
        let edges = edges(node)
        let inner = offer.inset(edges.total)
        let plan = PlacementPlan(parent, &self)
        let direction = self.direction
        let requested = unsafe pass.store.outside(&self) {
            layout.layout(
                in: LayoutConstraints(inner),
                children: LayoutChildren(
                    plan: plan, pass: pass, base: inner.definite, direction: direction))
        }
        if deep.isPending { return Metrics() }
        let size = inner.constrain(Extent(width: requested.width, height: requested.height))
        var first = Double.absent
        var last = Double.absent
        for item in plan.items {
            guard let origin = item.origin else {
                preconditionFailure("Place every layout child")
            }
            if !first.present, item.metrics.first.present {
                first = coordinate(origin.height + item.metrics.first)
            }
            if item.metrics.last.present { last = coordinate(origin.height + item.metrics.last) }
        }
        let metrics = outer(Metrics(size, first: first, last: last), edges, offer)
        if pass.places {
            place(plan, node, size, metrics.size, edges.start, pass)
        }
        return metrics
    }

    private mutating func place(
        _ plan: PlacementPlan, _ node: Int32, _ content: Extent, _ size: Extent,
        _ start: Extent, _ pass: LayoutPass
    ) {
        let block = containingBlock(node, size)
        var reach = Reach()
        var aside = 0
        for index in 0...plan.items.count {
            while aside < plan.asides.count, plan.asides[aside].before == index {
                placeAside(plan.asides[aside].node, block, &reach, pass)
                if deep.isPending { return }
                aside += 1
            }
            if index == plan.items.count { break }
            let item = plan.items[index]
            let child = item.node
            let style = styles[Int(child)]
            var origin = item.origin!
            if style.position == .relative, style.rare >= 0, rare[style.rare].hasOffsets {
                shift(&origin, child, content)
            }
            let frame = Placed(
                x: coordinate(start.width + origin.width),
                y: coordinate(start.height + origin.height),
                width: item.metrics.size.width, height: item.metrics.size.height)
            let i = Int(child)
            let unplaced = !caches[i].isPlaced || !caches[i].placed.offer.asks(item.offer)
            let overflow = placeMeasuredChild(
                child, frame, item.offer, item.metrics, visibility: style.visibility,
                leaf: links[i].kind == .leaf, isStatic: style.position == .static,
                unplaced: unplaced, block: block, pass: pass)
            if deep.isPending { return }
            reach.include(frame, style.propagatesOverflow ? overflow : LayoutInsets())
        }
        customOverflows[links[Int(node)].container] = reach.overflow(size)
    }
}
