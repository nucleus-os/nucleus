import Foundation
import Layers
import BitmeadowGeometry
import BitmeadowUI
import ViewBenchmarkSupport

// Use the actual View initializers. Only explicit constraints and grid
// placement override a view's default layout style.
private final class Leaf: View, ~Sendable {
    isolated deinit {}
    let paragraph: Bool
    let counter: Trace?
    var content: LayoutSize

    init(_ size: LayoutSize, paragraph: Bool, counter: Trace?) {
        self.content = size
        self.paragraph = paragraph
        self.counter = counter
        super.init()
    }

    override func measure(_ constraints: LayoutConstraints) -> Size {
        counter?.measurements += 1
        var height = content.height
        if paragraph, let width = constraints.proposedWidth, width > 0 {
            height *= max(1, (content.width / width).rounded(.up))
        }
        return constraints.constrain(Size(width: content.width, height: height))
    }
}

@main
@MainActor
private enum Workloads {
    static func update(_ view: View, _ kind: Spec.Kind, _ size: LayoutSize, _ index: Int) {
        switch kind {
        case .fixedRow:
            view.layoutStyle.height = .points(size.height)
        case .basis:
            view.layoutStyle.basis = .points(size.width)
        case .limited:
            // Each item can take half of the remaining width. Its preferred
            // share is about three quarters, so just one cap binds per round.
            view.layoutStyle.maxWidth = .points(
                size.width * Double(sign: .plus, exponent: -index, significand: 1))
        case .measured, .paragraph:
            (view as! Leaf).content = size
            view.invalidateIntrinsicContentSize()
        default: preconditionFailure()
        }
    }

    static func mount(_ trace: Trace, counter: Trace?) -> [View] {
        var views: [View] = []
        views.reserveCapacity(trace.specs.count)
        for (index, spec) in trace.specs.enumerated() {
            let size = trace.sizes[index]
            let view: View
            switch spec.kind {
            case .column: view = View(flow: .column)
            case .row:
                view =
                    trace.wrap ? View(flow: .row, alignment: .start, wrap: .wrap) : View(flow: .row)
            case .fixedRow:
                view = View(flow: .row, alignment: .start)
                update(view, spec.kind, size, index)
            case .limits:
                view = View(flow: .row, gap: 8)
            case .item:
                view = View()
                view.layoutStyle.width = .points(size.width)
                view.layoutStyle.grow = 1
                if index == 1 {
                    view.layoutStyle.minWidth = .points(90)
                    view.layoutStyle.maxWidth = .points(110)
                }
            case .percentage:
                view = View(flow: .row)
                view.layoutStyle.width = .percent(size.width / 100)
            case .wrapped:
                view = View(flow: .row, wrap: .wrap)
                view.layoutStyle.alignContent = .stretch
            case .resolvedGrid:
                view = View(grid: LayoutGrid(columns: [.fraction(1)], rows: [.fraction(1)]))
            case .contentGrid:
                view = View(grid: LayoutGrid(columns: [.maxContent, .fraction(1)]))
                view.layoutStyle.alignContent = .stretch
            case .spanGrid:
                view = View(grid: LayoutGrid(autoColumn: .fixed(1), autoRow: .fixed(1)))
            case .area:
                view = View()
                view.layoutStyle.gridColumn = LayoutPlacement(start: 0, span: Int(size.width))
                view.layoutStyle.gridRow = LayoutPlacement(start: 0, span: Int(size.height))
            case .limited:
                view = View()
                view.layoutStyle.grow = Double(
                    sign: .plus, exponent: 2 * (trace.specs.count - index - 1), significand: 1)
                view.layoutStyle.basis = .points(0)
                update(view, spec.kind, size, index)
            case .measured, .basis, .paragraph:
                let content = spec.kind == .basis ? spec.size : size
                view = Leaf(content, paragraph: spec.kind == .paragraph, counter: counter)
                if trace.wrap { view.layoutStyle.shrink = 0 }
                if spec.kind == .basis { update(view, spec.kind, size, index) }
            default: preconditionFailure()
            }
            if index > 0 { views[spec.parent].addArrangedSubview(view) }
            views.append(view)
        }
        return views
    }

    static func main() throws {
        let verify = CommandLine.arguments[3] == "verify"
        #if LAYOUT_PHASES
        if verify { try replay(verify: false) }
        #endif
        try replay(verify: verify)
    }

    private static func replay(verify: Bool) throws {
        let args = CommandLine.arguments
        let checkpoint = args[3] == "memory" ? ViewRun.memoryProbe() : nil
        let trace = try Trace(args[1], diagnostic: checkpoint != nil)
        let context = UIContext(services: .inMemory(), runtimeHost: .inMemory())
        var output = ""
        var samples: [(UInt64, UInt64, UInt64)] = []
        samples.reserveCapacity(trace.edits.count)
        #if LAYOUT_PHASES
        var phases = PhaseTrace(count: trace.edits.count)
        #elseif LAYOUT_DIAGNOSTICS
        var work = ""
        var events = ""
        #endif
        context.construct {
            var views: [View] = []
            weak var mountedRoot: View?
            var previous: [LayoutResult?] = []
            var reordered = false
            checkpoint?(-1)
            for edit in trace.edits {
                #if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
                let stats = ViewLayoutDiagnostics.begin()
                #endif
                trace.measurements = 0
                var query: Size?
                let start = DispatchTime.now().uptimeNanoseconds
                var ready = start
                var mutated = start
                if edit.action == 2 {
                    views = []
                    trace.sizes = []
                } else {
                    if edit.action == 1 {
                        trace.sizes = trace.specs.map(\.size)
                        views = mount(trace, counter: checkpoint == nil ? nil : trace)
                        ready = DispatchTime.now().uptimeNanoseconds
                    }
                    let root = views[0]
                    for (index, size) in edit.changes {
                        trace.sizes[index] = size
                        update(views[index], trace.specs[index].kind, size, index)
                    }
                    switch edit.action {
                    case 3: root.insertSubview(views.last!, at: 0)
                    case 6: root.addSubview(views.last!)
                    case 8: root.setNeedsLayout()
                    default: break
                    }
                    if edit.action == 7 {
                        mutated = DispatchTime.now().uptimeNanoseconds
                        query = root.measure(
                            LayoutConstraints(minWidth: edit.viewport, maxWidth: edit.viewport))
                    } else {
                        root.frame = Rect(
                            x: 0, y: 0, width: edit.viewport, height: trace.sizes[0].height)
                        mutated = DispatchTime.now().uptimeNanoseconds
                        root.layoutIfNeeded()
                    }
                }
                let done = DispatchTime.now().uptimeNanoseconds
                samples.append((ready - start, mutated - ready, done - mutated))
                checkpoint?(trace.measurements)
                #if LAYOUT_PHASES
                if !verify { phases.capture(stats, views, edit, ready, mutated, done) }
                #endif
                guard verify else { continue }
                #if LAYOUT_DIAGNOSTICS
                ViewRun.append(stats, views: views, to: &work, events: &events)
                // Keep the independent reconstruction out of the observed step.
                _ = ViewLayoutDiagnostics.begin()
                #endif
                if edit.action == 2 {
                    precondition(mountedRoot == nil)
                    output += "removed\n"
                    continue
                }
                if edit.action == 1 {
                    mountedRoot = views[0]
                    previous = Array(repeating: nil, count: views.count)
                    reordered = false
                }
                if edit.action == 3 || edit.action == 6 { reordered = edit.action == 3 }
                let fresh = mount(trace, counter: nil)
                if reordered { fresh[0].insertSubview(fresh.last!, at: 0) }
                if let query {
                    let expected = fresh[0].measure(
                        LayoutConstraints(minWidth: edit.viewport, maxWidth: edit.viewport))
                    precondition(query == expected)
                    output += "size \(query.width) \(query.height)\n"
                } else {
                    fresh[0].frame = Rect(
                        x: 0, y: 0, width: edit.viewport, height: trace.sizes[0].height)
                    fresh[0].layoutIfNeeded()
                    output += "layout\n"
                }
                for (i, view) in views.enumerated() {
                    let expected = query == nil ? fresh[i].layoutResult : previous[i]
                    guard let result = view.layoutResult, result == expected else {
                        preconditionFailure(
                            "Retained layout diverged from fresh layout at view \(i)")
                    }
                    let frame = result.frame
                    if i == 1 && trace.specs[0].kind == .limits {
                        let share = (edit.viewport - 16) / 3
                        precondition(abs(frame.size.width - min(110, max(90, share))) < 0.000001)
                    }
                    if trace.specs[i].kind == .percentage {
                        let parent = views[trace.specs[i].parent]
                        precondition(
                            frame.size.width == parent.frame.size.width * trace.sizes[i].width / 100
                        )
                    }
                    if trace.specs[i].kind == .limited && trace.sizes[1].width == 1024 {
                        precondition(
                            frame.size.width
                                == Double(sign: .plus, exponent: 10 - i, significand: 1))
                    }
                    precondition(
                        view.frame
                            == Rect(
                                x: frame.x, y: frame.y, width: frame.size.width,
                                height: frame.size.height))
                    let changed = previous[i] != result
                    #if LAYOUT_DIAGNOSTICS
                    precondition(
                        stats.delivered.contains(ObjectIdentifier(view)) == (i != 0 && changed))
                    #endif
                    if changed {
                        output +=
                            "\(i) \(frame.x) \(frame.y) \(frame.size.width) \(frame.size.height)\n"
                    }
                    previous[i] = result
                }
            }
            checkpoint?(-2)
            precondition(views.isEmpty)
        }
        #if LAYOUT_PHASES
        if !verify {
            try phases.write(args[2], in: context)
            return
        }
        #elseif LAYOUT_DIAGNOSTICS
        try work.write(toFile: args[2] + ".work", atomically: false, encoding: .utf8)
        #endif
        #if LAYOUT_DIAGNOSTICS
        try events.write(toFile: args[2] + ".events", atomically: false, encoding: .utf8)
        #endif
        if !verify && checkpoint == nil {
            output = samples.map { "\($0.0) \($0.1) \($0.2) 0\n" }.joined()
        }
        try output.write(toFile: args[2], atomically: false, encoding: .utf8)
    }
}
