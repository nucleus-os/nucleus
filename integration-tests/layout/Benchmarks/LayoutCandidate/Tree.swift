/// The answers a node has given. One belongs to its placement. The rest
/// hold the last answer for each kind of question, so that offers which
/// change every pass do not displace the ones that repeat. Layout asks five
/// kinds. Outside queries have three more and share what is free.
struct Cache: BitwiseCopyable {
    private struct Answer: BitwiseCopyable {
        var offer = Offer()
        var size = Metrics()
        var kind: UInt8 = 0
    }
    private var placed = Answer()
    private var answers = InlineArray<5, Answer>(repeating: Answer())
    private var isPlaced = false
    private var count: UInt8 = 0
    private var next: UInt8 = 0

    @inline(always) func lookup(_ offer: Offer, placed requiresPlacement: Bool) -> Metrics? {
        if isPlaced, placed.offer.asks(offer) { return placed.size }
        if requiresPlacement { return nil }
        for i in 0..<Int(count) where answers[i].offer.asks(offer) { return answers[i].size }
        return nil
    }

    @inline(always)
    mutating func store(_ offer: Offer, _ size: Metrics, placed: Bool, query: Bool) {
        if placed {
            self.placed = Answer(offer: offer, size: size)
            isPlaced = true
            return
        }
        var kind: UInt8 = 0
        if offer.width.limit.present || offer.height.limit.present {
            kind = query ? 5 : 1
            if offer.width.fixed >= 0 { kind += 1 }
            if offer.height.fixed >= 0 { kind += 2 }
        }
        let answer = Answer(offer: offer, size: size, kind: kind)
        for i in 0..<Int(count) where answers[i].kind == kind {
            answers[i] = answer
            return
        }
        if count < 5 {
            answers[Int(count)] = answer
            count += 1
        } else {
            answers[Int(next)] = answer
            next = next == 4 ? 0 : next + 1
        }
    }

    @inline(always) mutating func clear() {
        isPlaced = false
        count = 0
    }

    /// Place again even for the same offer, but keep the sizes.
    mutating func unplace() {
        if isPlaced { store(placed.offer, placed.size, placed: false, query: false) }
        isPlaced = false
    }
}

/// Links are separate from styles and frames so that invalidation and
/// traversal touch little else.
struct Link: ~Copyable {
    var parent: Int32 = -1
    /// Position among the items of the parent's line, or -1 outside flow.
    var ordinal: Int32 = 0
    /// Built-in containers run directly. Only a custom one pays for a
    /// callback.
    enum Kind: UInt8 { case leaf, line, custom }
    var kind = Kind.leaf
    /// Index of a container's line. A custom container keeps only its
    /// children's reach there.
    var line: Int32 = -1
    /// Index of published details, or -1 while there are only defaults.
    var details: Int32 = -1
    /// The whole subtree has been published as excluded.
    var excluded = false
    var children = UniqueArray<Int32>()
}

/// The whole solver state. One owner holds it and passes it down by
/// `inout`, so the compiler proves every access exclusive.
struct Tree: ~Copyable {
    var links = UniqueArray<Link>()
    var styles = UniqueArray<FlexStyle>()
    var frames = UniqueArray<Frame>()
    var caches = UniqueArray<Cache>()
    var lines = UniqueArray<Line>()
    var details = UniqueArray<Details>()
    /// Containing blocks that boxes without one of their own inherit.
    var blocks: [Int: Frame] = [:]
    var rightToLeft = false
    var views: [CandidateView] = []
    /// Nodes whose published geometry changed, children first.
    var changed = UniqueArray<Int32>()

    mutating func reserve(_ count: Int) {
        links.reserveCapacity(count)
        styles.reserveCapacity(count)
        frames.reserveCapacity(count)
        caches.reserveCapacity(count)
        views.reserveCapacity(count)
    }

    mutating func append(_ view: CandidateView, style: FlexStyle, to parent: Int?) -> Int {
        let node = links.count
        var link = Link()
        if view is CustomContainer {
            link.kind = .custom
            link.line = Int32(lines.count)
            lines.append(Line())
        }
        if let parent {
            if links[parent].kind == .leaf {
                links[parent].kind = .line
                links[parent].line = Int32(lines.count)
                lines.append(Line())
            }
            link.parent = Int32(parent)
            links[parent].children.append(Int32(node))
            if links[parent].kind == .line { lines[Int(links[parent].line)].built = false }
            invalidate(parent)
        }
        links.append(link)
        styles.append(style)
        frames.append(Frame(x: .absent, y: .absent, width: .absent, height: .absent))
        caches.append(Cache())
        views.append(view)
        return node
    }

    mutating func restyle(_ node: Int, _ style: FlexStyle) {
        // Entering or leaving the flow changes the parent's items.
        let parent = Int(links[node].parent)
        if parent >= 0, styles[node].inFlow != style.inFlow {
            lines[Int(links[parent].line)].built = false
        }
        styles[node] = style
        if links[node].line >= 0 { lines[Int(links[node].line)].valid = false }
        invalidate(node)
    }

    /// Every answer can depend on the direction.
    mutating func setDirection(rightToLeft: Bool) {
        if self.rightToLeft == rightToLeft { return }
        self.rightToLeft = rightToLeft
        for i in caches.indices { caches[i].clear() }
        for i in lines.indices { lines[i].built = false }
    }

    /// Forget every answer that depended on a node, and tell each ancestor
    /// line which of its items to read again.
    mutating func invalidate(_ node: Int) {
        var node = node
        while true {
            caches[node].clear()
            links[node].excluded = false
            let parent = Int(links[node].parent)
            guard parent >= 0 else { return }
            if links[parent].kind == .line,
                !lines[Int(links[parent].line)].invalidate(Int(links[node].ordinal))
            {
                return
            }
            node = parent
        }
    }
}

/// The boundary between the solver and its views. Edits made while a pass
/// runs wait for its end, so a pass never sees its own tree change.
package final class LayoutHost {
    private var tree = Tree()
    private var running = false
    private var pending: [() -> Void] = []
    /// Lines resolved and items read again, for the work tests.
    package private(set) var work = Work()

    package struct Work: Equatable {
        package var lines = 0
        package var items = 0
        package var measurements = 0
        package var changed = 0
        package init() {}
    }

    package init() {}

    package func reserve(_ count: Int) { tree.reserve(count) }

    package func add(_ view: CandidateView, to parent: CandidateView? = nil) {
        precondition(!running, "insertion is not deferred yet")
        view.host = self
        view.node = tree.append(
            view, style: view.style, to: parent?.node)
    }

    func restyled(_ view: CandidateView) {
        if running {
            pending.append { [unowned self] in tree.restyle(view.node, view.style) }
        } else {
            tree.restyle(view.node, view.style)
        }
    }

    func contentChanged(_ view: CandidateView) {
        if running {
            pending.append { [unowned self] in tree.invalidate(view.node) }
        } else {
            tree.invalidate(view.node)
        }
    }

    /// Lay out from the root. A layout requested by a callback is already
    /// under way and does nothing.
    package func layout(width: Double, height: Double, rightToLeft: Bool = false) {
        guard !running else { return }
        running = true
        work = Work()
        withTree { tree in
            tree.changed.removeAll()
            tree.setDirection(rightToLeft: rightToLeft)
            tree.layout(width: width, height: height, host: self)
        }
        work.changed = tree.changed.count
    }

    /// Give each view its changed frame, children first, then apply the
    /// edits the pass held back.
    package func deliver() {
        let count = tree.changed.count
        for i in 0..<count {
            let node = Int(tree.changed[i])
            let frame = tree.frames[node]
            let details = published(node)
            tree.views[node].accept(frame, details)
        }
        finish()
    }

    /// The views the last layout changed, in the order they were told.
    package var delivered: [CandidateView] {
        var views: [CandidateView] = []
        for i in tree.changed.indices { views.append(tree.views[Int(tree.changed[i])]) }
        return views
    }

    private func published(_ node: Int) -> Details {
        let index = Int(tree.links[node].details)
        return index < 0 ? Details() : tree.details[index]
    }

    private func finish() {
        running = false
        guard !pending.isEmpty else { return }
        let edits = pending
        pending = []
        for edit in edits { edit() }
    }

    /// Measure one subtree. Callbacks may use this for any branch that is
    /// not already being measured.
    package func measure(_ view: CandidateView, width: Double? = nil) -> Extent {
        var result = Metrics()
        if view.style.visibility == .excluded { return Extent() }
        let nested = running
        running = true
        withTree { tree in
            let open = Offer(width: width.map { Axis(space: extent($0)) } ?? Axis())
            let offer = tree.styles[view.node].resolve(
                open, base: Extent(width: .absent, height: .absent))
            result = tree.evaluate(
                view.node, offer,
                Pass(places: false, query: true, final: false, hidden: false, host: self))
        }
        if !nested { finish() }
        return result.size
    }

    /// Move the tree out of the host for the traversal. The traversal moves
    /// it back around every callback, which is what makes reentry sound:
    /// no access to it is ever open while view code runs.
    private func withTree(_ body: (inout Tree) -> Void) {
        var tree = Tree()
        swap(&tree, &self.tree)
        body(&tree)
        swap(&tree, &self.tree)
    }

    func call(_ view: CandidateView, _ tree: inout Tree, _ bounds: Bounds) -> Metrics {
        work.measurements += 1
        return outside(&tree) {
            let size = bounds.constrain(view.measure(bounds))
            guard view.hasBaselines else { return Metrics(size) }
            let (first, fromBottom) = view.baselines(for: size)
            return Metrics(size, first: first, last: size.height - fromBottom)
        }
    }

    /// Run view code with no access to the tree open.
    @inline(always)
    func outside<Result>(_ tree: inout Tree, _ body: () -> Result) -> Result {
        swap(&tree, &self.tree)
        defer { swap(&tree, &self.tree) }
        return body()
    }

    func measureChild(_ index: Int, of node: Int, _ limit: Extent) -> Extent {
        var size = Metrics()
        withTree { size = $0.measureChild(index, of: node, limit, self) }
        return size.size
    }

    func placeChild(_ index: Int, of node: Int, _ frame: Frame, hidden: Bool) {
        withTree { $0.placeChild(index, of: node, frame, hidden: hidden, self) }
    }

    @inline(always) func count(lines: Int = 0, items: Int = 0) {
        work.lines += lines
        work.items += items
    }
}

/// A stand-in for a view: an object with an overridable measurement.
open class CandidateView {
    fileprivate(set) var node = -1
    fileprivate unowned var host: LayoutHost?
    package internal(set) var frame = Frame(x: 0, y: 0, width: 0, height: 0)
    package var style: FlexStyle { didSet { host?.restyled(self) } }

    package internal(set) var details = Details()
    let hasBaselines: Bool

    package init(_ style: FlexStyle = FlexStyle(), hasBaselines: Bool = false) {
        self.style = style
        self.hasBaselines = hasBaselines
    }

    package func contentChanged() { host?.contentChanged(self) }

    /// The content's size within bounds.
    open func measure(_ bounds: Bounds) -> Extent { Extent() }

    /// The first baseline from the top and the last from the bottom, for a
    /// view created with baselines.
    open func baselines(for size: Extent) -> (Double, Double) { (0, 0) }

    func accept(_ frame: Frame, _ details: Details) {
        self.frame = frame
        self.details = details
        arranged()
    }

    /// Called once for each change of published geometry, in order.
    open func arranged() {}
}
