/// The answers a node has given. One belongs to its placement and one is
/// the latest. Offers which change every pass must not displace the ones
/// that repeat, so a node asked more kinds of question keeps the last
/// answer to each kind in the tree's pool.
struct AnswerCache {
    struct Answer {
        var offer = Offer()
        var metrics = Metrics()
        /// Which axes are bounded and definite, and whether layout asked.
        var kind: UInt8 = 0

        init(_ offer: Offer = Offer(), _ metrics: Metrics = Metrics(), query: Bool = false) {
            self.offer = offer
            self.metrics = metrics
            if offer.width.limit.present || offer.height.limit.present {
                kind = query ? 5 : 1
                if offer.width.fixed >= 0 { kind += 1 }
                if offer.height.fixed >= 0 { kind += 2 }
            }
        }
    }

    /// An answer to one more kind of question, and where the next one is.
    /// Layout asks five kinds and outside queries three more.
    struct Other {
        var answer: Answer
        var isLive = true
        var next: Int32
    }

    var placed = Answer()
    var latest = Answer()
    var isPlaced = false
    var hasLatest = false
    /// The first of the other kinds, or -1. A node that needed them once
    /// keeps the entries.
    var others: Int32 = -1

    var isEmpty: Bool { !isPlaced && !hasLatest }
}

/// Where a node sits. Separate from styles and frames so that invalidation
/// and traversal touch little else.
struct LayoutLink {
    enum Kind: UInt8 { case free, leaf, line, grid, custom }

    /// The parent node. A free slot links to the next free one.
    var parent: Int32 = -1
    /// Position among the parent's items, or -1 outside flow.
    var ordinal: Int32 = -1
    /// Position among all the children of the parent's view.
    var native: Int32 = -1
    /// Index in the pool for this container's kind.
    var container: Int32 = -1
    /// Index of published details, or -1 while there are only defaults.
    var details: Int32 = -1
    var kind = Kind.leaf
    /// The whole subtree has been published as excluded.
    var excluded = false
}

/// What a node publishes beyond its frame. Most nodes publish nothing more.
struct PublishedDetails {
    var visibility = LayoutVisibility.visible
    var contentInsets = LayoutInsets()
    /// How far descendants extend beyond each edge.
    var overflow = LayoutInsets()
    var firstBaseline = Double.absent
    var lastBaseline = Double.absent

    func matches(_ other: PublishedDetails) -> Bool {
        visibility == other.visibility && contentInsets == other.contentInsets
            && overflow == other.overflow && firstBaseline.matches(other.firstBaseline)
            && lastBaseline.matches(other.lastBaseline)
    }
}

/// A node whose published geometry changed, with what it published before.
/// Views keep seeing the previous result until the pass ends.
struct LayoutRevision {
    let node: Int32
    /// Index into the replaced details, -1 for none, or -2 when unchanged.
    var details: Int32
    let frame: Placed
}

/// A fixed-index pool. Freed entries are reused before it grows.
struct LayoutPool<Element: ~Copyable>: ~Copyable {
    private var entries = UniqueArray<Element>()
    private var vacant = UniqueArray<Int32>()

    mutating func insert(_ value: consuming Element) -> Int32 {
        if vacant.isEmpty {
            entries.append(value)
            return Int32(entries.count - 1)
        }
        let index = vacant.removeLast()
        entries[Int(index)] = value
        return index
    }
    /// Release the entry's storage by replacing its value.
    mutating func remove(_ index: Int32, leaving value: consuming Element) {
        entries[Int(index)] = value
        vacant.append(index)
    }
    subscript(index: Int32) -> Element {
        @inline(always) _read { yield entries[Int(index)] }
        @inline(always) _modify { yield &entries[Int(index)] }
    }
    mutating func reserveCapacity(_ count: Int) { entries.reserveCapacity(count) }
    var indices: Range<Int32> { 0..<Int32(entries.count) }
    var bytes: Int {
        entries.capacity * MemoryLayout<Element>.stride
            + vacant.capacity * MemoryLayout<Int32>.stride
    }
}

/// A node's view, held without ownership. A view leaves its tree before it
/// is destroyed, so a node in the tree always names a live view.
@safe struct NodeView {
    private let reference: Unmanaged<View>
    init(_ view: View) { unsafe reference = Unmanaged.passUnretained(view) }
    @inline(always) var view: View { unsafe reference.takeUnretainedValue() }
    /// Use the view without retaining it. It stays alive while it stays in
    /// the tree, which is at least until the pass ends.
    @inline(always) func borrow<Result>(_ body: (View) -> Result) -> Result {
        unsafe reference._withUnsafeGuaranteedRef(body)
    }
}

/// Everything layout derives for one connected root. The views own the
/// hierarchy. The traversal holds this value by `inout`, so the compiler
/// proves every access exclusive.
@MainActor
struct LayoutTree: ~Copyable {
    var links = UniqueArray<LayoutLink>()
    /// Published frames. An absent x means the node has none yet.
    var frames = UniqueArray<Placed>()
    var views = UniqueArray<NodeView>()

    /// Whether the nodes have styles, caches and containers. The first pass
    /// makes them all at once, with exactly the storage they need, so that
    /// views are free to change before it.
    private(set) var isCompiled = false
    var styles = UniqueArray<BoxStyle>()
    var caches = UniqueArray<AnswerCache>()
    var rare = LayoutPool<RareStyle>()
    var details = LayoutPool<PublishedDetails>()
    var others = LayoutPool<AnswerCache.Other>()
    var lines = LayoutPool<FlexLine>()
    var grids = LayoutPool<GridState>()
    var customOverflows = LayoutPool<LayoutInsets>()
    /// Containing blocks that static boxes inherit for their descendants.
    var blocks: [Int32: Placed] = [:]

    var direction = LayoutDirection.leftToRight
    var environment: UInt64 = 0
    /// Nodes that published something new, children first.
    var revisions = UniqueArray<LayoutRevision>()
    var replacedDetails = UniqueArray<PublishedDetails>()
    var shares = UniqueArray<FlexShare>()
    var deep = DeepRequest()

    private(set) var count = 0
    private var free: Int32 = -1

    var rightToLeft: Bool { direction == .rightToLeft }

    // MARK: Nodes

    mutating func reserve(_ additional: Int) {
        let total = links.count + additional
        links.reserveCapacity(total)
        frames.reserveCapacity(total)
        views.reserveCapacity(total)
        guard isCompiled else { return }
        styles.reserveCapacity(total)
        caches.reserveCapacity(total)
    }

    mutating func compile() {
        if isCompiled { return }
        isCompiled = true
        styles.reserveCapacity(links.count)
        caches.reserveCapacity(links.count)
        var containers = 0
        for i in links.indices where links[i].kind != .free {
            if views[i].borrow({ $0.layoutMemberCount > 0 }) { containers += 1 }
        }
        lines.reserveCapacity(containers)
        for i in links.indices {
            caches.append(AnswerCache())
            if links[i].kind == .free {
                styles.append(BoxStyle(.initial, collapsed: false))
            } else {
                styles.append(views[i].borrow { compile(Int32(i), $0) })
            }
        }
    }

    /// The node's style and uncommon fields, with its container made.
    private mutating func compile(_ node: Int32, _ view: View) -> BoxStyle {
        var style = BoxStyle(view.authoredLayout, collapsed: view.collapsesLayout)
        if let uncommon = RareStyle(view.authoredLayout) { style.rare = rare.insert(uncommon) }
        updateKind(node, view)
        return style
    }

    mutating func insert(_ view: View, parent: Int32, published: LayoutResult?) -> Int32 {
        let frame = Placed(x: .absent, y: 0, width: 0, height: 0)
        let node: Int32
        if free >= 0 {
            node = free
            let i = Int(node)
            free = links[i].parent
            links[i] = LayoutLink(parent: parent)
            frames[i] = frame
            views[i] = NodeView(view)
            if isCompiled {
                styles[i] = compile(node, view)
                caches[i] = AnswerCache()
            }
        } else {
            node = Int32(links.count)
            links.append(LayoutLink(parent: parent))
            frames.append(frame)
            views.append(NodeView(view))
            if isCompiled {
                styles.append(compile(node, view))
                caches.append(AnswerCache())
            }
        }
        count += 1
        if let published { install(node, published) }
        return node
    }

    mutating func remove(_ node: Int32) {
        let i = Int(node)
        if isCompiled {
            // Another view may take this slot before the parent rebuilds.
            let link = links[i]
            if link.parent >= 0 { forget(node, link.ordinal, in: links[Int(link.parent)]) }
            discardContainer(node)
            if styles[i].rare >= 0 { rare.remove(styles[i].rare, leaving: rare[styles[i].rare]) }
            var other = caches[i].others
            while other >= 0 {
                let entry = others[other]
                others.remove(other, leaving: entry)
                other = entry.next
            }
        }
        if links[i].details >= 0 { details.remove(links[i].details, leaving: .init()) }
        if !blocks.isEmpty { blocks[node] = nil }
        links[i] = LayoutLink(parent: free, kind: .free)
        free = node
        count -= 1
    }

    private mutating func forget(_ node: Int32, _ ordinal: Int32, in parent: LayoutLink) {
        if parent.kind == .line {
            lines[parent.container].forget(ordinal, node)
        } else if parent.kind == .grid {
            grids[parent.container].forget(ordinal, node)
        }
    }

    /// Give the node the container its style and members call for.
    mutating func updateKind(_ node: Int32, _ view: View) {
        let grid = view.authoredLayout.grid
        let kind: LayoutLink.Kind
        if view.layoutContainer != nil {
            kind = .custom
        } else {
            kind = grid != nil ? .grid : view.layoutMemberCount > 0 ? .line : .leaf
        }
        let old = links[Int(node)].kind
        if old != kind {
            discardContainer(node)
            links[Int(node)].kind = kind
            switch kind {
            case .line: links[Int(node)].container = lines.insert(FlexLine())
            case .grid: links[Int(node)].container = grids.insert(GridState(grid!))
            case .custom: links[Int(node)].container = customOverflows.insert(LayoutInsets())
            default: break
            }
        } else if kind == .grid, let grid {
            grids[links[Int(node)].container].redefine(grid)
        }
    }

    private mutating func discardContainer(_ node: Int32) {
        let container = links[Int(node)].container
        guard container >= 0 else { return }
        if links[Int(node)].kind == .line {
            lines.remove(container, leaving: FlexLine())
        } else if links[Int(node)].kind == .custom {
            customOverflows.remove(container, leaving: LayoutInsets())
        } else {
            grids.remove(container, leaving: GridState(LayoutGrid()))
        }
        links[Int(node)].container = -1
    }

    /// Discard everything but published geometry. No later pass reads a
    /// tree whose root is gone.
    mutating func retire() {
        isCompiled = false
        styles = UniqueArray()
        caches = UniqueArray()
        rare = LayoutPool()
        others = LayoutPool()
        lines = LayoutPool()
        grids = LayoutPool()
        customOverflows = LayoutPool()
        blocks = [:]
        revisions = UniqueArray()
        replacedDetails = UniqueArray()
        shares = UniqueArray()
    }

    mutating func removeRetired(_ node: Int32) {
        links[Int(node)] = LayoutLink(kind: .free)
        count -= 1
    }

    /// Whether most slots are vacant.
    var isSparse: Bool { links.count > 16 && count <= links.count / 4 }

    /// Move the survivors together, in order, and drop the rest. Answers
    /// and published geometry survive. Items are read again.
    mutating func compact(_ moved: (View, Int) -> Void) {
        var fresh = LayoutTree()
        fresh.isCompiled = isCompiled
        fresh.reserve(count)
        var target = UniqueArray<Int32>()
        target.reserveCapacity(links.count)
        var next: Int32 = 0
        for i in links.indices {
            target.append(next)
            if links[i].kind != .free { next += 1 }
        }
        for i in links.indices where links[i].kind != .free {
            var link = links[i]
            if link.parent >= 0 { link.parent = target[Int(link.parent)] }
            link.ordinal = -1
            if isCompiled {
                var style = styles[i]
                if style.rare >= 0 { style.rare = fresh.rare.insert(rare[style.rare]) }
                fresh.styles.append(style)
                var cache = caches[i]
                var other = cache.others
                cache.others = -1
                while other >= 0 {
                    var entry = others[other]
                    other = entry.next
                    entry.next = cache.others
                    cache.others = fresh.others.insert(entry)
                }
                fresh.caches.append(cache)
            }
            if link.details >= 0 { link.details = fresh.details.insert(details[link.details]) }
            if link.kind == .line {
                var line = FlexLine()
                line.overflow = lines[link.container].overflow
                link.container = fresh.lines.insert(line)
            } else if link.kind == .grid {
                var grid = GridState(grids[link.container].definition)
                grid.overflow = grids[link.container].overflow
                link.container = fresh.grids.insert(grid)
            } else if link.kind == .custom {
                link.container = fresh.customOverflows.insert(customOverflows[link.container])
            }
            if let block = blocks[Int32(i)] { fresh.blocks[target[i]] = block }
            moved(views[i].view, Int(target[i]))
            fresh.links.append(link)
            fresh.frames.append(frames[i])
            fresh.views.append(views[i])
        }
        fresh.count = count
        fresh.direction = direction
        fresh.environment = environment
        self = fresh
    }

    var bytes: Int {
        links.capacity * MemoryLayout<LayoutLink>.stride
            + styles.capacity * MemoryLayout<BoxStyle>.stride
            + frames.capacity * MemoryLayout<Placed>.stride
            + caches.capacity * MemoryLayout<AnswerCache>.stride
            + views.capacity * MemoryLayout<NodeView>.stride
            + rare.bytes + details.bytes + others.bytes + containerBytes
    }
    private var containerBytes: Int {
        var total = lines.bytes + grids.bytes + customOverflows.bytes
        for i in lines.indices { total += lines[i].bytes }
        for i in grids.indices { total += grids[i].bytes }
        return total
    }
    var scratchBytes: Int {
        revisions.capacity * MemoryLayout<LayoutRevision>.stride
            + replacedDetails.capacity * MemoryLayout<PublishedDetails>.stride
            + shares.capacity * MemoryLayout<FlexShare>.stride
    }

    // MARK: Edits

    mutating func attach(_ node: Int32, to parent: Int32) { links[Int(node)].parent = parent }

    mutating func restyle(_ node: Int32, _ view: View) {
        guard isCompiled else { return }
        let i = Int(node)
        var style = BoxStyle(view.authoredLayout, collapsed: view.collapsesLayout)
        style.rare = styles[i].rare
        if let uncommon = RareStyle(view.authoredLayout) {
            if style.rare >= 0 {
                rare[style.rare] = uncommon
            } else {
                style.rare = rare.insert(uncommon)
            }
        } else if style.rare >= 0 {
            rare.remove(style.rare, leaving: rare[style.rare])
            style.rare = -1
        }
        // Entering or leaving the flow changes the parent's items.
        let parent = links[i].parent
        if parent >= 0, styles[i].inFlow != style.inFlow { rebuild(parent) }
        let rearranges = styles[i].arrangement != style.arrangement
        styles[i] = style
        updateKind(node, view)
        // Insets may have moved the content box.
        switch links[i].kind {
        case .line: lines[links[i].container].restyle(rearranges: rearranges)
        case .grid: if rearranges { grids[links[i].container].reset() }
        default: break
        }
        invalidate(node)
    }

    /// A node's members changed in number or order.
    mutating func membersChanged(_ node: Int32, _ view: View) {
        guard isCompiled else { return }
        updateKind(node, view)
        rebuild(node)
    }

    private mutating func rebuild(_ node: Int32) {
        let link = links[Int(node)]
        if link.kind == .line {
            lines[link.container].built = false
        } else if link.kind == .grid {
            grids[link.container].built = false
        }
    }

    /// Every answer can depend on the direction and the environment.
    mutating func setEnvironment(_ direction: LayoutDirection, _ environment: UInt64) {
        if self.direction == direction, self.environment == environment { return }
        self.direction = direction
        self.environment = environment
        for i in caches.indices { clear(i) }
        for i in lines.indices { lines[i].reset() }
        for i in grids.indices { grids[i].reset() }
    }

    private mutating func clear(_ i: Int) {
        caches[i].isPlaced = false
        caches[i].hasLatest = false
        var other = caches[i].others
        while other >= 0 {
            others[other].isLive = false
            other = others[other].next
        }
    }

    /// Forget every answer that depended on a node, and tell each ancestor
    /// which of its items to read again. A container that has no answers
    /// has none above it either, so a batch climbs a shared path once.
    mutating func invalidate(_ node: Int32) {
        clear(Int(node))
        links[Int(node)].excluded = false
        var node = node
        while true {
            let link = links[Int(node)]
            let parent = link.parent
            guard parent >= 0 else { return }
            let above = links[Int(parent)]
            if above.kind == .line {
                lines[above.container].invalidate(link.ordinal, node)
            } else if above.kind == .grid {
                grids[above.container].invalidate(link.ordinal, node)
            }
            #if LAYOUT_DIAGNOSTICS
            LayoutDiagnostics.current.invalidationVisits += 1
            #endif
            if caches[Int(parent)].isEmpty, !above.excluded { return }
            clear(Int(parent))
            links[Int(parent)].excluded = false
            node = parent
        }
    }

    // MARK: Answers

    @inline(always)
    func lookup(_ node: Int32, _ offer: Offer, placed requiresPlacement: Bool) -> Metrics? {
        let i = Int(node)
        if caches[i].isPlaced, caches[i].placed.offer.asks(offer) {
            return caches[i].placed.metrics
        }
        if requiresPlacement { return nil }
        if caches[i].hasLatest, caches[i].latest.offer.asks(offer) {
            return caches[i].latest.metrics
        }
        var other = caches[i].others
        while other >= 0 {
            if others[other].isLive, others[other].answer.offer.asks(offer) {
                return others[other].answer.metrics
            }
            other = others[other].next
        }
        return nil
    }

    @inline(always)
    mutating func store(
        _ node: Int32, _ offer: Offer, _ metrics: Metrics, placed: Bool, query: Bool
    ) {
        let i = Int(node)
        let answer = AnswerCache.Answer(offer, metrics, query: query)
        if placed {
            caches[i].placed = answer
            caches[i].isPlaced = true
            return
        }
        if caches[i].hasLatest, caches[i].latest.kind != answer.kind { retainLatest(i) }
        caches[i].latest = answer
        caches[i].hasLatest = true
    }

    private mutating func retainLatest(_ i: Int) {
        let answer = caches[i].latest
        var other = caches[i].others
        while other >= 0 {
            if !others[other].isLive || others[other].answer.kind == answer.kind {
                others[other].answer = answer
                others[other].isLive = true
                return
            }
            other = others[other].next
        }
        caches[i].others = others.insert(AnswerCache.Other(answer: answer, next: caches[i].others))
    }

    /// Place again even for the same offer, but keep the sizes.
    mutating func unplace(_ node: Int32) {
        let i = Int(node)
        guard caches[i].isPlaced else { return }
        caches[i].isPlaced = false
        store(node, caches[i].placed.offer, caches[i].placed.metrics, placed: false, query: false)
    }

    // MARK: Publication

    func published(_ node: Int32) -> LayoutResult? {
        var frame = frames[Int(node)]
        let index = links[Int(node)].details
        var extra = index < 0 ? PublishedDetails() : details[index]
        // Only a callback during a pass finds any of these.
        for i in revisions.indices where revisions[i].node == node {
            frame = revisions[i].frame
            let old = revisions[i].details
            if old >= 0 { extra = replacedDetails[Int(old)] } else if old == -1 { extra = .init() }
            break
        }
        guard frame.x.present else { return nil }
        return LayoutResult(
            visibility: extra.visibility,
            frame: LayoutFrame(
                x: frame.x, y: frame.y, size: LayoutSize(width: frame.width, height: frame.height)),
            contentInsets: extra.contentInsets, overflow: extra.overflow,
            firstBaseline: extra.firstBaseline.optional, lastBaseline: extra.lastBaseline.optional)
    }

    private mutating func install(_ node: Int32, _ result: LayoutResult) {
        let frame = result.frame
        frames[Int(node)] = Placed(
            x: frame.x, y: frame.y, width: frame.size.width, height: frame.size.height)
        let extra = PublishedDetails(
            visibility: result.visibility, contentInsets: result.contentInsets,
            overflow: result.overflow, firstBaseline: result.firstBaseline ?? .absent,
            lastBaseline: result.lastBaseline ?? .absent)
        if !extra.matches(.init()) { links[Int(node)].details = details.insert(extra) }
    }

    func visibility(_ node: Int32) -> LayoutVisibility {
        let index = links[Int(node)].details
        return index < 0 ? .visible : details[index].visibility
    }

    /// Publish a node after its descendants and return its overflow.
    @inline(always)
    mutating func publish(
        _ node: Int32, _ frame: Placed, _ metrics: Metrics, _ visibility: LayoutVisibility
    ) -> LayoutInsets {
        let i = Int(node)
        let link = links[i]
        let overflow: LayoutInsets
        switch link.kind {
        case .line: overflow = lines[link.container].overflow
        case .grid: overflow = grids[link.container].overflow
        case .custom: overflow = customOverflows[link.container]
        default: overflow = LayoutInsets()
        }
        let old = frames[i]
        var changes = false
        var replaced: Int32 = -2
        links[i].excluded = false
        if link.details >= 0 || visibility != .visible || metrics.hasBaseline
            || styles[i].rare >= 0 || overflow != LayoutInsets()
        {
            replaced = replaceDetails(
                i,
                PublishedDetails(
                    visibility: visibility,
                    contentInsets: styles[i].rare < 0 ? LayoutInsets() : rare[styles[i].rare].edges,
                    overflow: overflow, firstBaseline: metrics.first, lastBaseline: metrics.last))
            changes = replaced != -2
        }
        if changes || old != frame {
            frames[i] = frame
            revisions.append(LayoutRevision(node: node, details: replaced, frame: old))
        }
        return overflow
    }

    private mutating func replaceDetails(_ i: Int, _ next: PublishedDetails) -> Int32 {
        let index = links[i].details
        if index < 0 {
            if next.matches(.init()) { return -2 }
            links[i].details = details.insert(next)
            return -1
        }
        if details[index].matches(next) { return -2 }
        replacedDetails.append(details[index])
        details[index] = next
        return Int32(replacedDetails.count - 1)
    }

    /// Publish a whole subtree as excluded, with empty frames, children
    /// before their parent.
    mutating func exclude(_ root: Int32) {
        if links[Int(root)].excluded { return }
        var stack = UniqueArray<(node: Int32, next: Int)>()
        stack.append((root, 0))
        while !stack.isEmpty {
            let (node, start) = stack[stack.count - 1]
            let link = links[Int(node)]
            if link.container >= 0 {
                let children = views[Int(node)].view.childViews
                var next = start
                while next < children.count, !children[next].childSlot.participates { next += 1 }
                if next < children.count {
                    stack[stack.count - 1].next = next + 1
                    let child = Int32(children[next].layoutAttachment!.token.slot)
                    links[Int(child)].native = Int32(next)
                    if !links[Int(child)].excluded { stack.append((child, 0)) }
                    continue
                }
                // Place everything again when the subtree returns.
                if link.kind == .line {
                    lines[link.container].reset()
                    lines[link.container].overflow = LayoutInsets()
                } else if link.kind == .custom {
                    customOverflows[link.container] = LayoutInsets()
                } else {
                    grids[link.container].reset()
                    grids[link.container].overflow = LayoutInsets()
                }
                unplace(node)
            }
            _ = stack.removeLast()
            let i = Int(node)
            links[i].excluded = true
            let old = frames[i]
            let replaced = replaceDetails(i, PublishedDetails(visibility: .excluded))
            if replaced != -2 || old != .zero {
                frames[i] = .zero
                revisions.append(LayoutRevision(node: node, details: replaced, frame: old))
            }
        }
    }
}
