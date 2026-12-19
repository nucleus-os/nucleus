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
    init(_ length: Double, _ style: FlexStyle = FlexStyle()) {
        self.length = length
        super.init(style)
    }
    override func measure(_ bounds: Bounds) -> Extent {
        measurements += 1
        if let callback = onMeasure {
            onMeasure = nil
            callback()
        }
        return wrap(length, bounds.maxWidth)
    }
}

/// The same content in a real view.
private final class TextView: View {
    var length = 0.0
    private(set) var measurements = 0
    override func measure(_ constraints: LayoutConstraints) -> Size {
        measurements += 1
        let size = wrap(length, constraints.maxWidth)
        return Size(width: size.width, height: size.height)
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
        }
    }
}
extension Insets {
    fileprivate var view: LayoutInsets {
        LayoutInsets(top: top, right: right, bottom: bottom, left: left)
    }
}
extension FlexStyle {
    fileprivate var view: LayoutStyle {
        var style = LayoutStyle(
            flow: row ? .row : .column, width: width.length, height: height.length,
            padding: padding.view, gap: gap)
        style.alignItems = alignItems.view
        style.alignSelf = alignSelf?.view
        style.justifyContent =
            switch justify {
            case .start: .start
            case .end: .end
            case .center: .center
            case .spaceBetween: .spaceBetween
            case .spaceAround: .spaceAround
            case .spaceEvenly: .spaceEvenly
            }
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
    mutating func alignment() -> Alignment { Alignment(rawValue: UInt8(next(4)))! }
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
        style.gap = Double(next(6))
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

    init(_ random: inout Random, count: Int) {
        var containers = [0]
        for i in 0..<count {
            parents.append(i == 0 ? -1 : containers[random.next(containers.count)])
            styles.append(random.style())
            let text = i > 0 && random.next(2) == 0
            lengths.append(text ? Double(random.next(120)) : nil)
            if i > 0, !text { containers.append(i) }
        }
    }
    func build() -> (LayoutHost, [CandidateView]) {
        let host = LayoutHost()
        var views: [CandidateView] = []
        for i in parents.indices {
            let view = lengths[i].map { Text($0, styles[i]) } ?? CandidateView(styles[i])
            host.add(view, to: i == 0 ? nil : views[parents[i]])
            views.append(view)
        }
        return (host, views)
    }
    @MainActor func buildViews() -> [View] {
        var views: [View] = []
        for i in parents.indices {
            let view: View
            if let length = lengths[i] {
                let text = TextView()
                text.length = length
                view = text
            } else {
                view = View(flow: .row)
            }
            view.layoutStyle = styles[i].view
            if i > 0 { views[parents[i]].addArrangedSubview(view) }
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

private func run(_ host: LayoutHost, _ width: Double, _ height: Double = 200) {
    host.layout(width: width, height: height)
    host.deliver()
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
            let real = plan.buildViews()
            var width = 300.0
            for step in 0..<12 {
                if step > 0 {
                    for _ in 0..<(1 + random.next(3)) {
                        let i = random.next(views.count)
                        switch random.next(3) {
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
                run(host, width)
                real[0].arrange(in: Rect(x: 0, y: 0, width: width, height: 200))
                real[0].layoutIfNeeded()
                let expected = real.map(\.frame)
                guard frames(views) == expected else {
                    let i = zip(frames(views), expected).enumerated().first { $1.0 != $1.1 }!.offset
                    Issue.record(
                        "seed \(seed) step \(step) node \(i) of \(views.count): \(frames(views)[i]), expected \(expected[i]); \(plan.parents) \(plan.styles[i])"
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
}
