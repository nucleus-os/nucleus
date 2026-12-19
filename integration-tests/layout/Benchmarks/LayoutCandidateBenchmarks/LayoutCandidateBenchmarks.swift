import Dispatch
import Foundation
import LayoutCandidate
import ViewBenchmarkSupport

/// Content with a fixed size, behind the virtual call a real view needs.
private final class Content: CandidateView {
    var size = Extent()
    override func measure(_ bounds: Bounds) -> Extent { size }
}

/// Replays the traces the reference engines read, for the traces whose
/// rules the candidate implements.
@main
private struct LayoutCandidateBenchmarks {
    static func main() throws {
        let arguments = CommandLine.arguments
        let verify = arguments[3] == "verify"
        let trace = try Trace(arguments[1], diagnostic: false)
        let kinds = trace.specs.map(\.kind)
        precondition(trace.edits.allSatisfy { $0.action < 3 })
        let initial = trace.specs.map { Extent(width: $0.size.width, height: $0.size.height) }
        let edits = trace.edits.map { edit in
            (edit, edit.changes.map { ($0.0, Extent(width: $0.1.width, height: $0.1.height)) })
        }
        var styles = trace.specs.indices.map { style($0, trace.specs, initial[$0]) }
        if trace.wrap { styles[0].wrap = .forward }
        var host = LayoutHost()
        var views: [CandidateView] = []
        var times: [(UInt64, UInt64, UInt64, UInt64)] = []
        times.reserveCapacity(edits.count)
        var output = ""
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        for (edit, changes) in edits {
            let start = now()
            if edit.action == 2 {
                host = LayoutHost()
                views = []
                times.append((0, 0, now() - start, 0))
                if verify { output += "0\n" }
                continue
            }
            var ready = start
            if edit.action == 1 {
                host = LayoutHost()
                host.reserve(kinds.count)
                views = []
                views.reserveCapacity(kinds.count)
                for i in kinds.indices {
                    let view: CandidateView
                    if kinds[i] == .measured {
                        let content = Content(styles[i])
                        content.size = initial[i]
                        view = content
                    } else {
                        view = CandidateView(styles[i])
                    }
                    host.add(view, to: i == 0 ? nil : views[trace.specs[i].parent])
                    views.append(view)
                }
                ready = now()
            }
            for (i, size) in changes {
                if let content = views[i] as? Content {
                    content.size = size
                    content.contentChanged()
                } else {
                    var style = views[i].style
                    style.width = .points(size.width)
                    style.height = .points(size.height)
                    views[i].style = style
                }
            }
            let mutated = now()
            host.layout(width: edit.viewport, height: initial[0].height)
            let solved = now()
            host.deliver()
            times.append((ready - start, mutated - ready, solved - mutated, now() - solved))
            guard verify else { continue }
            output += "\(views.count)\n"
            for view in views {
                let frame = view.frame
                output += "\(frame.x) \(frame.y) \(frame.width) \(frame.height)\n"
            }
        }
        if !verify { for t in times { output += "\(t.0) \(t.1) \(t.2) \(t.3)\n" } }
        try output.write(toFile: arguments[2], atomically: false, encoding: .utf8)
    }

    private static func style(_ i: Int, _ specs: [Spec], _ size: Extent) -> FlexStyle {
        let kind = specs[i].kind
        var style = FlexStyle()
        style.row = kind != .column
        if kind == .limits { style.columnGap = 8 }
        if i > 0, specs[specs[i].parent].kind == .limits {
            style.grow = 1
            style.shrink = 1
            if i == 1 {
                style.minWidth = .points(90)
                style.maxWidth = .points(110)
            }
        }
        if kind == .measured { return style }
        style.height = .points(size.height)
        switch kind {
        case _ where i == 0: break
        case .percentage: style.width = .fraction(size.width / 100)
        case .flexible:
            style.width = .points(0)
            style.grow = 1
        case .item, .row, .column: style.width = .points(size.width)
        default: preconditionFailure("the candidate does not implement \(kind)")
        }
        return style
    }
}
