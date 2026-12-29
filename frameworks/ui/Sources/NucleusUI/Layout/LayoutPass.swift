/// What one traversal is for.
struct LayoutPass {
    /// Place descendants as well as answering.
    var places: Bool
    /// The question came from outside layout and may not displace answers
    /// that layout will ask for again.
    var query: Bool
    /// The offer is the one layout will commit, not a step towards it.
    var final: Bool
    /// An ancestor hides everything below it.
    var hidden = false
    var depth = 0
    let store: LayoutStore

    @inline(always) func visibility(_ own: LayoutVisibility) -> LayoutVisibility {
        hidden && own == .visible ? .hidden : own
    }
    @inline(always) func inside(_ visibility: LayoutVisibility) -> LayoutPass {
        var pass = self
        pass.hidden = visibility == .hidden
        return pass
    }
}

/// A question too deep for the machine stack. The traversal unwinds without
/// storing anything, `solve` answers the question from the bottom of the
/// stack, and the traversal then finds the answer in the cache.
struct DeepRequest {
    static let initialLimit = 128
    var limit = initialLimit
    var isPending = false
    var node: Int32 = 0
    var offer = Offer()
    var places = false
    var final = false
    var hidden = false
}

extension LayoutTree {
    mutating func layout(_ root: Int32, _ offer: Offer, base: Extent, _ store: LayoutStore) {
        let visibility = styles[Int(root)].visibility
        if visibility == .excluded {
            exclude(root)
            return
        }
        let offer = resolve(root, offer, base: base)
        prepare(root, visibility)
        let pass = LayoutPass(
            places: true, query: false, final: true, hidden: visibility == .hidden, store: store)
        let metrics = solve(root, offer, pass)
        _ = publish(
            root, Placed(x: 0, y: 0, width: metrics.size.width, height: metrics.size.height),
            metrics, visibility)
    }

    mutating func measure(_ node: Int32, _ offer: Offer, base: Extent, _ store: LayoutStore)
        -> Metrics
    {
        if styles[Int(node)].visibility == .excluded { return Metrics() }
        let pass = LayoutPass(places: false, query: true, final: false, store: store)
        return solve(node, resolve(node, offer, base: base), pass)
    }

    private mutating func solve(_ node: Int32, _ offer: Offer, _ pass: LayoutPass) -> Metrics {
        let metrics = evaluate(node, offer, pass)
        return deep.isPending ? solveDeep(node, offer, pass) : metrics
    }

    private mutating func solveDeep(_ node: Int32, _ offer: Offer, _ pass: LayoutPass) -> Metrics {
        defer { deep.limit = DeepRequest.initialLimit }
        var requests = UniqueArray<DeepRequest>()
        var attempts = 0
        while true {
            let metrics: Metrics
            if deep.isPending {
                deep.isPending = false
                requests.append(deep)
                attempts += 1
                // A subtree asked more questions than it can remember makes
                // no progress. Descending further needs fewer restarts.
                if attempts > 8 * requests.count {
                    attempts = 0
                    deep.limit *= 2
                }
            }
            if requests.isEmpty {
                metrics = evaluate(node, offer, pass)
            } else {
                let request = requests[requests.count - 1]
                metrics = evaluate(
                    request.node, request.offer,
                    LayoutPass(
                        places: request.places, query: pass.query, final: request.final,
                        hidden: request.hidden, store: pass.store))
            }
            if deep.isPending { continue }
            if requests.isEmpty { return metrics }
            _ = requests.removeLast()
        }
    }

    /// Answer an offer. During placement this also places and publishes
    /// the node's descendants.
    mutating func evaluate(_ node: Int32, _ offer: Offer, _ pass: LayoutPass) -> Metrics {
        let kind = links[Int(node)].kind
        let isLeaf = kind == .leaf
        var offer = offer
        if isLeaf {
            // Content sees the same open bounds for both questions.
            if offer.width.space == OfferAxis.maxContent { offer.width.space = OfferAxis.unbounded }
            if offer.height.space == OfferAxis.maxContent {
                offer.height.space = OfferAxis.unbounded
            }
        }
        if let metrics = lookup(node, offer, placed: pass.places && !isLeaf) {
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.current.hits += 1
            #endif
            return metrics
        }
        if deep.isPending { return Metrics() }
        #if LAYOUT_DIAGNOSTICS
        LayoutDiagnostics.current.misses += 1
        if pass.places, !isLeaf { LayoutDiagnostics.current.placements += 1 }
        #endif
        let metrics: Metrics
        if isLeaf {
            metrics = leaf(node, offer, pass.store)
        } else {
            if pass.depth == deep.limit {
                deep.isPending = true
                deep.node = node
                deep.offer = offer
                deep.places = pass.places
                deep.final = pass.final
                deep.hidden = pass.hidden
                return Metrics()
            }
            var inner = pass
            inner.depth += 1
            switch kind {
            case .line: metrics = flex(node, offer, inner)
            case .grid: metrics = grid(node, offer, inner)
            case .custom: metrics = customLayout(node, offer, inner)
            default: preconditionFailure("Expected a layout container")
            }
            if deep.isPending { return Metrics() }
        }
        store(node, offer, metrics, placed: isLeaf ? pass.final : pass.places, query: pass.query)
        return metrics
    }

    /// Ask a child for its size without placing it. Placement follows in
    /// the parent's order.
    @inline(always)
    mutating func ask(_ node: Int32, _ offer: Offer, _ pass: LayoutPass, final: Bool) -> Metrics {
        var inner = pass
        inner.places = false
        inner.final = pass.final && final
        inner.hidden = false
        return evaluate(node, offer, inner)
    }

    private mutating func leaf(_ node: Int32, _ offer: Offer, _ store: LayoutStore) -> Metrics {
        let edges = edges(node)
        let insets = edges.total
        let content = views[Int(node)].borrow { view in
            unsafe store.outside(&self) {
                view.measureLeaf(LayoutConstraints(offer.inset(insets)))
            }
        }
        return insets == Extent() ? content : outer(content, edges, offer)
    }

    // MARK: Boxes

    @inline(always) func edges(_ node: Int32) -> LayoutInsets {
        let extra = styles[Int(node)].rare
        return extra < 0 ? LayoutInsets() : rare[extra].edges
    }

    /// A content answer with the box's insets around it.
    @inline(always)
    func outer(_ content: Metrics, _ edges: LayoutInsets, _ offer: Offer) -> Metrics {
        let insets = edges.total
        return Metrics(
            offer.constrain(
                Extent(
                    width: sum(content.size.width, insets.width),
                    height: sum(content.size.height, insets.height))),
            first: content.first.present ? sum(edges.top, content.first) : .absent,
            last: content.last.present ? sum(edges.top, content.last) : .absent)
    }

    /// This box's own size and limits applied to an offer.
    @inline(always)
    func resolve(
        _ node: Int32, _ offer: Offer, base: Extent, width: LayoutLength, height: LayoutLength
    ) -> Offer {
        let extra = styles[Int(node)].rare
        if extra < 0 {
            return Offer(
                width: offer.width.resolving(width, .auto, .auto, base: base.width),
                height: offer.height.resolving(height, .auto, .auto, base: base.height))
        }
        var result = Offer(
            width: offer.width.resolving(
                width, rare[extra].minWidth, rare[extra].maxWidth, base: base.width),
            height: offer.height.resolving(
                height, rare[extra].minHeight, rare[extra].maxHeight, base: base.height))
        let ratio = rare[extra].aspectRatio
        if ratio.present {
            if result.width.fixed >= 0, result.height.fixed < 0, height.isAuto {
                result.height = result.height.fixing(coordinate(result.width.fixed / ratio))
            } else if result.height.fixed >= 0, result.width.fixed < 0, width.isAuto {
                result.width = result.width.fixing(coordinate(result.height.fixed * ratio))
            }
        }
        return result
    }
    @inline(always) func resolve(_ node: Int32, _ offer: Offer, base: Extent) -> Offer {
        resolve(
            node, offer, base: base, width: styles[Int(node)].width,
            height: styles[Int(node)].height)
    }

    // MARK: Positioned boxes

    func shift(_ origin: inout Extent, _ child: Int32, _ content: Extent) {
        let offsets = rare[styles[Int(child)].rare].offsets
        let left = offsets.left.offset(content.width)
        let right = offsets.right.offset(content.width)
        let top = offsets.top.offset(content.height)
        let bottom = offsets.bottom.offset(content.height)
        let x = rightToLeft ? -right.or(-left.or(0)) : left.or(-right.or(0))
        let y = top.or(-bottom.or(0))
        origin.width = coordinate(origin.width + x)
        origin.height = coordinate(origin.height + y)
    }

    /// The box that absolute children of this container are placed against,
    /// in the container's coordinates.
    func containingBlock(_ node: Int32, _ size: Extent) -> Placed {
        if styles[Int(node)].position == .static, let inherited = blocks[node] { return inherited }
        let extra = styles[Int(node)].rare
        let border = extra < 0 ? LayoutInsets() : rare[extra].border
        return Placed(
            x: border.left, y: border.top, width: extent(size.width - border.total.width),
            height: extent(size.height - border.total.height))
    }

    mutating func inherit(_ child: Int32, _ block: Placed, _ frame: Placed) {
        let inherited = Placed(
            x: coordinate(block.x - frame.x), y: coordinate(block.y - frame.y), width: block.width,
            height: block.height)
        if blocks[child] == inherited { return }
        blocks[child] = inherited
        unplace(child)
    }

    mutating func placeAside(
        _ child: Int32, _ block: Placed, _ reach: inout Reach, _ pass: LayoutPass
    ) {
        let i = Int(child)
        if styles[i].visibility == .excluded {
            exclude(child)
            return
        }
        let extra = styles[i].rare
        let offsets = extra < 0 ? LayoutOffsets() : rare[extra].offsets
        let margin = extra < 0 ? LayoutInsets() : rare[extra].margin
        let left = offsets.left.offset(block.width)
        let right = offsets.right.offset(block.width)
        let top = offsets.top.offset(block.height)
        let bottom = offsets.bottom.offset(block.height)
        let width = max(
            0, coordinate(block.width - left.or(0) - right.or(0) - margin.total.width))
        let height = max(
            0, coordinate(block.height - top.or(0) - bottom.or(0) - margin.total.height))
        let fillsWidth = styles[i].width.isAuto
        let fillsHeight = styles[i].height.isAuto
        let offer = resolve(
            child,
            Offer(
                width: OfferAxis(
                    space: fillsWidth ? width : OfferAxis.unbounded,
                    definite: fillsWidth && left.present && right.present ? width : .absent),
                height: OfferAxis(
                    space: fillsHeight ? height : OfferAxis.unbounded,
                    definite: fillsHeight && top.present && bottom.present ? height : .absent)),
            base: Extent(width: block.width, height: block.height))
        let visibility = pass.visibility(styles[i].visibility)
        prepare(child, visibility)
        let answer = evaluate(child, offer, pass.inside(visibility))
        if deep.isPending { return }
        let size = answer.size
        let fromRight =
            rightToLeft ? right.present || !left.present : right.present && !left.present
        let x =
            fromRight
            ? block.width - right.or(0) - margin.right - size.width : left.or(0) + margin.left
        let y =
            !top.present && bottom.present
            ? block.height - bottom.or(0) - margin.bottom - size.height : top.or(0) + margin.top
        let frame = Placed(
            x: coordinate(block.x + x), y: coordinate(block.y + y), width: size.width,
            height: size.height)
        let overflow = publish(child, frame, answer, visibility)
        reach.include(frame, styles[i].propagatesOverflow ? overflow : LayoutInsets())
    }

    /// Finish a box whose parent already chose its offer and position.
    /// A leaf has answered in full. A container may still need to place
    /// descendants or propagate an inherited containing block.
    @inline(always)
    mutating func placeMeasuredChild(
        _ child: Int32, _ frame: Placed, _ offer: Offer, _ answer: Metrics,
        visibility: LayoutVisibility, leaf: Bool, isStatic: Bool, unplaced: Bool,
        block: Placed, pass: LayoutPass
    ) -> LayoutInsets {
        let visibility = pass.visibility(visibility)
        if leaf {
            if unplaced { store(child, offer, answer, placed: true, query: false) }
        } else {
            if isStatic { inherit(child, block, frame) }
            if prepare(child, visibility) || isStatic || unplaced {
                _ = evaluate(child, offer, pass.inside(visibility))
                if deep.isPending { return LayoutInsets() }
            }
        }
        return publish(child, frame, answer, visibility)
    }

    /// Make a container place its children again when they inherit a
    /// different visibility. Returns whether it must.
    @discardableResult
    mutating func prepare(_ node: Int32, _ visibility: LayoutVisibility) -> Bool {
        if links[Int(node)].kind == .leaf || self.visibility(node) == visibility { return false }
        unplace(node)
        return true
    }
}
