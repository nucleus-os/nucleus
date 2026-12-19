/// The answers a node has given. One belongs to its placement. The rest
/// hold the last answer for each kind of question, so that offers which
/// change every pass do not displace the ones that repeat. Layout asks five
/// kinds. Outside queries have three more and share what is free.
struct Cache: BitwiseCopyable {
    private struct Answer: BitwiseCopyable {
        var offer = Offer()
        var size = Extent()
        var kind: UInt8 = 0
    }
    private var placed = Answer()
    private var answers = InlineArray<5, Answer>(repeating: Answer())
    private var isPlaced = false
    private var count: UInt8 = 0
    private var next: UInt8 = 0

    @inline(always) func lookup(_ offer: Offer, placed requiresPlacement: Bool) -> Extent? {
        if isPlaced, placed.offer.asks(offer) { return placed.size }
        if requiresPlacement { return nil }
        for i in 0..<Int(count) where answers[i].offer.asks(offer) { return answers[i].size }
        return nil
    }

    @inline(always)
    mutating func store(_ offer: Offer, _ size: Extent, placed: Bool, query: Bool) {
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
}

/// Links are separate from styles and frames so that invalidation and
/// traversal touch little else.
struct Link: ~Copyable {
    var parent: Int32 = -1
    var ordinal: Int32 = 0
    /// Built-in containers run directly. Only a custom one pays for a
    /// callback.
    enum Kind: UInt8 { case leaf, line, custom }
    var kind = Kind.leaf
    /// Index of a built-in container's line.
    var line: Int32 = -1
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
    var views: [CandidateView] = []
    /// Nodes whose frame changed, parents first.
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
        if view is CustomContainer { link.kind = .custom }
        if let parent {
            if links[parent].kind == .leaf {
                links[parent].kind = .line
                links[parent].line = Int32(lines.count)
                lines.append(Line())
            }
            link.parent = Int32(parent)
            link.ordinal = Int32(links[parent].children.count)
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
        styles[node] = style
        if links[node].line >= 0 { lines[Int(links[node].line)].valid = false }
        invalidate(node)
    }

    /// Forget every answer that depended on a node, and tell each ancestor
    /// line which of its items to read again.
    mutating func invalidate(_ node: Int) {
        var node = node
        while true {
            caches[node].clear()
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
    package func layout(width: Double, height: Double) {
        guard !running else { return }
        running = true
        work = Work()
        withTree { tree in
            tree.changed.removeAll()
            tree.layout(width: width, height: height, host: self)
        }
        work.changed = tree.changed.count
    }

    /// Give each view its changed frame, parents first, then apply the
    /// edits the pass held back.
    package func deliver() {
        let count = tree.changed.count
        for i in 0..<count {
            let node = Int(tree.changed[i])
            let frame = tree.frames[node]
            tree.views[node].frame = frame
        }
        finish()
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
        var result = Extent()
        let nested = running
        running = true
        withTree { tree in
            let open = Offer(width: width.map { Axis(space: extent($0)) } ?? Axis())
            let offer = tree.styles[view.node].resolve(
                open, base: Extent(width: .absent, height: .absent))
            result = tree.evaluate(
                view.node, offer, Pass(places: false, query: true, final: false, host: self))
        }
        if !nested { finish() }
        return result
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

    func call(_ view: CandidateView, _ tree: inout Tree, _ bounds: Bounds) -> Extent {
        work.measurements += 1
        return outside(&tree) { view.measure(bounds) }
    }

    /// Run view code with no access to the tree open.
    @inline(always)
    func outside<Result>(_ tree: inout Tree, _ body: () -> Result) -> Result {
        swap(&tree, &self.tree)
        defer { swap(&tree, &self.tree) }
        return body()
    }

    func measureChild(_ index: Int, of node: Int, _ limit: Extent) -> Extent {
        var size = Extent()
        withTree { size = $0.measureChild(index, of: node, limit, self) }
        return size
    }

    func placeChild(_ index: Int, of node: Int, _ frame: Frame) {
        withTree { $0.placeChild(index, of: node, frame, self) }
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

    package init(_ style: FlexStyle = FlexStyle()) {
        self.style = style
    }

    package func contentChanged() { host?.contentChanged(self) }

    /// The content's size within bounds.
    open func measure(_ bounds: Bounds) -> Extent { Extent() }
}
