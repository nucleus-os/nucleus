import LayoutCandidate
import NucleusUI
import Testing
import UITestSupport

/// Content that wraps: a narrower offer makes it taller.
private func wrap(_ length: Double, _ maxWidth: Double) -> Extent {
    if maxWidth >= length { return Extent(width: length, height: 10) }
    let line = max(10, maxWidth)
    return Extent(width: line, height: 10 * (length / line).rounded(.up))
}

private final class Text: CandidateView {
    var length: Double
    var onMeasure: (() -> Void)?
    private(set) var measurements = 0
    init(_ length: Double, _ style: FlexStyle = FlexStyle(), hasBaselines: Bool = false) {
        self.length = length
        super.init(style, hasBaselines: hasBaselines)
    }
    override func baselines(for size: Extent) -> (Double, Double) { (7, 3) }
    override func measure(_ bounds: Bounds) -> Extent {
        measurements += 1
        if let callback = onMeasure {
            onMeasure = nil
            callback()
        }
        return wrap(length, bounds.maxWidth)
    }
}

/// Views delivered by a pass, in order.
@MainActor
private final class Delivered {
    var views: [ObjectIdentifier] = []
}

private class Box: View {
    var delivered: Delivered?
    override func arrange(in rect: Rect) {
        delivered?.views.append(ObjectIdentifier(self))
        super.arrange(in: rect)
    }
}

/// The same content in a real view.
private class TextView: Box {
    var length = 0.0
    private(set) var measurements = 0
    override func measure(_ constraints: LayoutConstraints) -> Size {
        measurements += 1
        let size = wrap(length, constraints.maxWidth)
        return Size(width: size.width, height: size.height)
    }
}

private final class LabelView: TextView, LayoutBaselineProviding {
    func layoutBaselines(for size: Size) -> LayoutBaselineMetrics {
        LayoutBaselineMetrics(firstFromTop: 7, lastFromBottom: 3)
    }
}

extension Length {
    fileprivate var length: LayoutLength {
        switch self {
        case .auto: .auto
        case .points(let value): .points(value)
        case .fraction(let value): .percent(value)
        case .minContent: .minContent
        case .maxContent: .maxContent
        }
    }
    fileprivate var distance: LayoutDistance {
        switch self {
        case .points(let value): .points(value)
        case .fraction(let value): .percent(value)
        default: .auto
        }
    }
}
extension Alignment {
    fileprivate var view: LayoutAlignment {
        switch self {
        case .start: .start
        case .end: .end
        case .center: .center
        case .stretch: .stretch
        case .firstBaseline: .firstBaseline
        case .lastBaseline: .lastBaseline
        }
    }
}
extension Insets {
    fileprivate var view: LayoutInsets {
        LayoutInsets(top: top, right: right, bottom: bottom, left: left)
    }
}
extension Distribution {
    fileprivate var view: LayoutDistribution {
        switch self {
        case .start: .start
        case .end: .end
        case .center: .center
        case .spaceBetween: .spaceBetween
        case .spaceAround: .spaceAround
        case .spaceEvenly: .spaceEvenly
        case .stretch: .stretch
        }
    }
}
extension Visibility {
    fileprivate var view: LayoutVisibility {
        switch self {
        case .visible: .visible
        case .hidden: .hidden
        case .excluded: .excluded
        }
    }
}
extension FlexStyle {
    fileprivate var view: LayoutStyle {
        var style = LayoutStyle(
            flow: row ? .row : .column, width: width.length, height: height.length,
            padding: padding.view)
        style.rowGap = rowGap
        style.columnGap = columnGap
        style.alignItems = alignItems.view
        style.alignSelf = alignSelf?.view
        style.justifyContent = justify.view
        style.alignContent = alignContent.view
        style.reverse = reverse
        style.wrap = [.none: .noWrap, .forward: .wrap, .reverse: .wrapReverse][wrap]!
        style.flexSizing =
            switch sharing {
            case .flexible: .flexible
            case .equal: .equal
            case .proportional: .proportional
            case .equalSpacing: .equalSpacing
            }
        style.aspectRatio = aspectRatio
        style.position = [.static: .static, .relative: .relative, .absolute: .absolute][position]!
        style.offsets = LayoutOffsets(
            top: offsets.top.distance, right: offsets.right.distance,
            bottom: offsets.bottom.distance, left: offsets.left.distance)
        style.visibility = visibility.view
        style.overflow = propagatesOverflow ? .visible : .clip
        style.minWidth = minWidth.distance
        style.maxWidth = maxWidth.distance
        style.minHeight = minHeight.distance
        style.maxHeight = maxHeight.distance
        style.basis = basis.length
        style.grow = grow
        style.shrink = shrink
        style.margin = margin.view
        style.border = border.view
        return style
    }
}

private struct Random {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Int(state % UInt64(bound))
    }
    mutating func length(intrinsic: Bool = false) -> Length {
        switch next(10) {
        case 0, 1: .points(Double(next(80)))
        case 2, 3: .fraction(Double(1 + next(4)) / 4)
        case 4 where intrinsic: next(2) == 0 ? .minContent : .maxContent
        default: .auto
        }
    }
    mutating func alignment() -> Alignment { Alignment(rawValue: UInt8(next(6)))! }
    mutating func offset() -> Length {
        next(3) == 0 ? .fraction(Double(next(5) - 2) / 8) : .points(Double(next(60) - 20))
    }
    mutating func style() -> FlexStyle {
        var style = FlexStyle()
        style.row = next(2) == 0
        style.alignItems = alignment()
        if next(4) == 0 { style.alignSelf = alignment() }
        style.justify = Distribution(rawValue: UInt8(next(6)))!
        style.width = length(intrinsic: true)
        style.height = length(intrinsic: true)
        if next(3) == 0 { style.minWidth = length() }
        if next(4) == 0 { style.maxWidth = length() }
        if next(4) == 0 { style.minHeight = length() }
        if next(5) == 0 { style.maxHeight = length() }
        if next(4) == 0 { style.basis = length(intrinsic: true) }
        style.grow = Double(next(3))
        style.shrink = Double(next(3))
        style.rowGap = Double(next(6))
        style.columnGap = Double(next(6))
        if next(4) == 0 { style.wrap = next(3) == 0 ? .reverse : .forward }
        if next(4) == 0 { style.alignContent = Distribution(rawValue: UInt8(next(7)))! }
        if next(6) == 0 { style.sharing = Sharing(rawValue: UInt8(next(4)))! }
        if next(6) == 0 { style.reverse = true }
        if next(8) == 0 { style.aspectRatio = Double(1 + next(4)) / 2 }
        if next(6) == 0 { style.visibility = next(2) == 0 ? .hidden : .excluded }
        if next(5) == 0 { style.position = next(3) == 0 ? .static : .absolute }
        if next(5) == 0 { style.offsets.left = offset() }
        if next(5) == 0 { style.offsets.right = offset() }
        if next(5) == 0 { style.offsets.top = offset() }
        if next(5) == 0 { style.offsets.bottom = offset() }
        if next(5) == 0 { style.propagatesOverflow = false }
        if next(3) == 0 { style.margin = Insets(left: Double(next(5)), bottom: Double(next(5))) }
        if next(3) == 0 { style.padding = Insets(right: Double(next(5)), top: Double(next(5))) }
        if next(5) == 0 { style.border = Insets(left: 1, right: 1, top: 1, bottom: 1) }
        return style
    }
}

/// A tree described by values, so that a fresh copy can be laid out.
private struct Plan {
    var parents: [Int] = []
    var styles: [FlexStyle] = []
    var lengths: [Double?] = []
    /// Whether a text has baselines.
    var labels: [Bool] = []

    init(_ random: inout Random, count: Int) {
        var containers = [0]
        for i in 0..<count {
            parents.append(i == 0 ? -1 : containers[random.next(containers.count)])
            styles.append(random.style())
            let text = i > 0 && random.next(2) == 0
            lengths.append(text ? Double(random.next(120)) : nil)
            labels.append(random.next(2) == 0)
            if i > 0, !text { containers.append(i) }
        }
    }
    func build() -> (LayoutHost, [CandidateView]) {
        let host = LayoutHost()
        var views: [CandidateView] = []
        for i in parents.indices {
            let view =
                lengths[i].map { Text($0, styles[i], hasBaselines: labels[i]) }
                ?? CandidateView(styles[i])
            host.add(view, to: i == 0 ? nil : views[parents[i]])
            views.append(view)
        }
        return (host, views)
    }
    @MainActor func buildViews(_ delivered: Delivered) -> [View] {
        var views: [View] = []
        for i in parents.indices {
            let view: Box
            if let length = lengths[i] {
                let text = labels[i] ? LabelView() : TextView()
                text.length = length
                view = text
            } else {
                view = Box()
            }
            view.layoutStyle = styles[i].view
            if i > 0 {
                view.delivered = delivered
                views[parents[i]].addArrangedSubview(view)
            }
            views.append(view)
        }
        return views
    }
}

private func frames(_ views: [CandidateView]) -> [Rect] {
    views.map {
        Rect(x: $0.frame.x, y: $0.frame.y, width: $0.frame.width, height: $0.frame.height)
    }
}

private func run(
    _ host: LayoutHost, _ width: Double, _ height: Double = 200, rightToLeft: Bool = false
) {
    host.layout(width: width, height: height, rightToLeft: rightToLeft)
    host.deliver()
}

/// Everything a view can observe about its own layout.
private struct Published: Equatable {
    var frame: Rect
    var visibility: LayoutVisibility
    var insets: LayoutInsets
    var overflow: LayoutInsets
    var first: Double?
    var last: Double?
    init(_ view: CandidateView) {
        frame = frames([view])[0]
        visibility = view.details.visibility.view
        insets = view.details.contentInsets.view
        overflow = view.details.overflow.view
        first = view.details.firstBaseline.isNaN ? nil : view.details.firstBaseline
        last = view.details.lastBaseline.isNaN ? nil : view.details.lastBaseline
    }
    @MainActor init(_ view: View) {
        let result = view.layoutResult!
        let size = result.frame.size
        frame = Rect(x: result.frame.x, y: result.frame.y, width: size.width, height: size.height)
        visibility = result.visibility
        insets = result.contentInsets
        overflow = result.overflow
        first = result.firstBaseline
        last = result.lastBaseline
    }
}

@MainActor
@Suite(.uiContext) struct LayoutCandidateTests {
    /// Real views are the reference for geometry and for how often content
    /// may be measured.
    @Test func generatedTreesMatchRealViews() {
        var candidate = 0
        var reference = 0
        for seed in 1...400 {
            var random = Random(state: UInt64(seed) &* 0x9E37_79B9_7F4A_7C15)
            var plan = Plan(&random, count: 2 + random.next(24))
            let (host, views) = plan.build()
            let delivered = Delivered()
            let real = plan.buildViews(delivered)
            var width = 300.0
            var rightToLeft = false
            for step in 0..<12 {
                if step > 0 {
                    for _ in 0..<(1 + random.next(3)) {
                        let i = random.next(views.count)
                        switch random.next(3) {
                        case 0 where random.next(5) == 0: rightToLeft.toggle()
                        case 0: width = Double(60 + random.next(300))
                        case 1 where plan.lengths[i] != nil:
                            let length = Double(random.next(120))
                            plan.lengths[i] = length
                            (views[i] as! Text).length = length
                            views[i].contentChanged()
                            (real[i] as! TextView).length = length
                            real[i].invalidateIntrinsicContentSize()
                        default:
                            plan.styles[i] = random.style()
                            views[i].style = plan.styles[i]
                            real[i].layoutStyle = plan.styles[i].view
                        }
                    }
                }
                let before = zip(views, real).map {
                    (($0 as? Text)?.measurements ?? 0, ($1 as? TextView)?.measurements ?? 0)
                }
                delivered.views = []
                run(host, width, rightToLeft: rightToLeft)
                real[0].layoutDirection = rightToLeft ? .rightToLeft : .leftToRight
                real[0].arrange(in: Rect(x: 0, y: 0, width: width, height: 200))
                real[0].layoutIfNeeded()
                for i in views.indices where Published(views[i]) != Published(real[i]) {
                    // A fresh tree shows which engine kept something stale.
                    let (freshHost, fresh) = plan.build()
                    run(freshHost, width, rightToLeft: rightToLeft)
                    let freshReal = plan.buildViews(Delivered())
                    freshReal[0].layoutDirection = rightToLeft ? .rightToLeft : .leftToRight
                    freshReal[0].arrange(in: Rect(x: 0, y: 0, width: width, height: 200))
                    freshReal[0].layoutIfNeeded()
                    Issue.record(
                        """
                        seed \(seed) step \(step) node \(i), parents \(plan.parents)
                        candidate \(Published(views[i]))
                        real \(Published(real[i]))
                        fresh candidate \(Published(fresh[i]))
                        fresh real \(Published(freshReal[i]))
                        \(plan.styles[i])
                        parent \(i == 0 ? nil : plan.styles[plan.parents[i]])
                        """)
                    return
                }
                let order = host.delivered.compactMap { changed in
                    changed === views[0]
                        ? nil : ObjectIdentifier(real[views.firstIndex { $0 === changed }!])
                }
                guard order == delivered.views else {
                    let names = { (ids: [ObjectIdentifier]) in
                        ids.map { id in real.firstIndex { ObjectIdentifier($0) == id }! }
                    }
                    Issue.record(
                        "seed \(seed) step \(step) order \(names(order)), expected \(names(delivered.views)), parents \(plan.parents)"
                    )
                    return
                }
                for i in views.indices {
                    let a = ((views[i] as? Text)?.measurements ?? 0) - before[i].0
                    let b = ((real[i] as? TextView)?.measurements ?? 0) - before[i].1
                    candidate += a
                    reference += b
                }
            }
        }
        // Both keep a bounded number of answers and can drop different ones,
        // so compare the whole run.
        #expect(candidate <= reference)
    }

    @Test func editedTreesMatchFreshOnes() {
        for seed in 1...400 {
            var random = Random(state: UInt64(seed) &* 0xD134_2543_DE82_EF95)
            var plan = Plan(&random, count: 2 + random.next(24))
            let (host, views) = plan.build()
            var width = 300.0
            run(host, width)
            for step in 0..<12 {
                for _ in 0..<(1 + random.next(3)) {
                    let i = random.next(views.count)
                    switch random.next(4) {
                    case 0: width = Double(60 + random.next(300))
                    case 1 where plan.lengths[i] != nil:
                        let length = Double(random.next(120))
                        plan.lengths[i] = length
                        (views[i] as! Text).length = length
                        views[i].contentChanged()
                    case 2: _ = host.measure(views[i], width: Double(random.next(200)))
                    default:
                        plan.styles[i] = random.style()
                        views[i].style = plan.styles[i]
                    }
                }
                run(host, width)
                let (freshHost, fresh) = plan.build()
                run(freshHost, width)
                guard frames(views) == frames(fresh) else {
                    Issue.record("seed \(seed) step \(step)")
                    return
                }
            }
        }
    }

    /// A row of fixed-size texts inside a column, in a root row.
    private func rows(_ count: Int) -> (LayoutHost, [[Text]]) {
        let host = LayoutHost()
        var root = FlexStyle()
        root.row = false
        root.width = .fraction(1)
        let top = CandidateView(root)
        host.add(top)
        let texts = (0..<count).map { _ in
            let row = CandidateView()
            host.add(row, to: top)
            return (0..<3).map { _ in
                let text = Text(20)
                host.add(text, to: row)
                return text
            }
        }
        return (host, texts)
    }

    @Test func anEditReadsOnlyItsOwnPath() {
        let (host, texts) = rows(50)
        run(host, 400)
        for text in texts.joined() { #expect(text.frame.width == 20) }
        let before = texts.joined().reduce(0) { $0 + $1.measurements }
        texts[20][1].length = 31
        texts[20][1].contentChanged()
        run(host, 400)
        #expect(texts[20][2].frame.x == 51)
        // The edited text, the row it widened and the text it moved.
        #expect(host.work.changed == 3)
        #expect(host.work.lines <= 4 && host.work.items <= 2)
        #expect(texts.joined().reduce(0) { $0 + $1.measurements } == before + 1)
        run(host, 400)
        #expect(host.work == LayoutHost.Work())
    }

    @Test func callbacksCanMeasureOtherBranchesAndTheirOwnAncestors() {
        let (host, texts) = rows(4)
        let (control, _) = rows(4)
        var sizes: [Double] = []
        texts[1][1].onMeasure = {
            sizes.append(host.measure(texts[3][0]).width)
            // The ancestor is being resolved now. The query gets its own
            // line and the outer evaluation keeps its place.
            sizes.append(host.measure(texts[1][2]).height)
        }
        run(host, 400)
        run(control, 400)
        #expect(sizes == [20, 10])
        #expect(texts[1][2].frame.x == 40 && texts[3][2].frame.x == 40)
    }

    @Test func editsDuringMeasurementApplyAfterThePass() {
        let (host, texts) = rows(2)
        let other = texts[0][0]
        texts[0][1].onMeasure = {
            var style = other.style
            style.margin = Insets(left: 6)
            style.width = .points(44)
            other.style = style
            // Already under way.
            host.layout(width: 10, height: 10)
        }
        run(host, 400)
        #expect(other.frame.width == 20 && texts[0][1].frame.x == 20)
        run(host, 400)
        #expect(other.frame.x == 6 && other.frame.width == 44 && texts[0][1].frame.x == 50)
        run(host, 400)
        #expect(host.work == LayoutHost.Work())
    }

    @Test func aQueryOutsideAPassAppliesTheEditsItDeferred() {
        let (host, texts) = rows(1)
        texts[0][0].onMeasure = {
            texts[0][1].length = 33
            texts[0][1].contentChanged()
        }
        _ = host.measure(texts[0][0])
        #expect(host.measure(texts[0][1]).width == 33)
    }

    /// A row of given width whose children have these widths and styles.
    private func line(_ width: Double, _ items: [(Double, (inout FlexStyle) -> Void)]) -> [Double] {
        let host = LayoutHost()
        let row = CandidateView()
        host.add(row)
        let views = items.map { item in
            var style = FlexStyle()
            style.width = .points(item.0)
            style.shrink = 1
            item.1(&style)
            let view = CandidateView(style)
            host.add(view, to: row)
            return view
        }
        run(host, width)
        return views.map(\.frame.width)
    }

    @Test func theLowestPriorityGivesWayFirst() {
        let keep: (inout FlexStyle) -> Void = { $0.compression = 1 }
        // A title truncates before its buttons, until nothing is left.
        #expect(line(100, [(80, { _ in }), (30, keep), (30, keep)]) == [40, 30, 30])
        #expect(line(40, [(80, { _ in }), (30, keep), (30, keep)]) == [0, 20, 20])
        // A limit passes the rest of the shortage on.
        #expect(
            line(100, [(80, { $0.minWidth = .points(50) }), (30, keep), (30, keep)]) == [
                50, 25, 25,
            ])
        // Equal priorities share, whatever their value.
        #expect(line(70, [(80, keep), (30, keep), (30, keep)]) == [40, 15, 15])
    }

    @Test func theLowestHuggingPriorityFillsFirst() {
        let grow: (inout FlexStyle) -> Void = { $0.grow = 1 }
        let hug: (inout FlexStyle) -> Void = {
            $0.grow = 1
            $0.hugging = 1
        }
        #expect(line(100, [(20, hug), (20, grow), (20, hug)]) == [20, 60, 20])
        #expect(
            line(
                100,
                [
                    (20, hug),
                    (
                        20,
                        {
                            $0.grow = 1
                            $0.maxWidth = .points(40)
                        }
                    ), (20, hug),
                ]) == [30, 40, 30])
    }

    /// A column written as a custom container.
    private final class Column: CustomContainer {
        var sizes = 0
        override func size(_ children: Children, _ bounds: Bounds) -> Extent {
            sizes += 1
            var size = Extent()
            for i in 0..<children.count {
                let child = children.measure(i, maxWidth: bounds.maxWidth)
                size.width = max(size.width, child.width)
                size.height += child.height
            }
            return size
        }
        override func place(_ children: Children, in size: Extent) {
            var y = 0.0
            for i in 0..<children.count {
                let child = children.measure(i, maxWidth: size.width)
                children.place(i, x: 0, y: y, size: child)
                y += child.height
            }
        }
    }

    @Test func aCustomContainerSkipsWhatAnEditCannotReach() {
        func tree(_ column: CandidateView) -> (LayoutHost, [CandidateView], [Text]) {
            let host = LayoutHost()
            host.add(column)
            var views = [column]
            var texts: [Text] = []
            for _ in 0..<20 {
                let row = CandidateView()
                host.add(row, to: column)
                views.append(row)
                for _ in 0..<3 {
                    let text = Text(20)
                    host.add(text, to: row)
                    views.append(text)
                    texts.append(text)
                }
            }
            run(host, 100)
            return (host, views, texts)
        }
        var flow = FlexStyle()
        flow.row = false
        let column = Column()
        let (host, views, texts) = tree(column)
        let (control, expected, peers) = tree(CandidateView(flow))
        #expect(frames(views) == frames(expected))

        let before = texts.map(\.measurements)
        let sizes = column.sizes
        for (tree, text) in [(host, texts[30]), (control, peers[30])] {
            text.length = 35
            text.contentChanged()
            run(tree, 100)
        }
        #expect(frames(views) == frames(expected))
        for i in texts.indices where i != 30 { #expect(texts[i].measurements == before[i]) }
        #expect(column.sizes == sizes + 1)
        run(host, 100)
        #expect(host.work == LayoutHost.Work())
    }
}
