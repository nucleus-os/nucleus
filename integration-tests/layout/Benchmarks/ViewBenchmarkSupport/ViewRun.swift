import Foundation
import Layers
import NucleusGeometry
#if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
package import NucleusUI
#else
internal import NucleusUI
#endif

#if os(Linux)
import Glibc
#else
import Darwin
#endif

@MainActor
package enum ViewRun {
    package typealias Checkpoint = @convention(c) (Int64) -> Void

    package static func memoryProbe() -> Checkpoint {
        // Matches layout_checkpoint in the process-local allocation probe.
        unsafe unsafeBitCast(symbol("layout_checkpoint"), to: Checkpoint.self)
    }

    #if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
    package static func append(
        _ stats: ViewLayoutDiagnostics, views: [View], to output: inout String,
        events: inout String
    ) {
        let fields = stats.counters(views)
        if output.isEmpty { output = fields.map { $0.0 }.joined(separator: ",") + "\n" }
        output += fields.map { String($0.1) }.joined(separator: ",") + "\n"
        #if LAYOUT_DIAGNOSTICS
        // Stable fixture indices, never addresses. Capture the actual callbacks
        // before constructing a fresh hierarchy in a separate diagnostics scope.
        events += "step\n"
        let ids = Dictionary(
            uniqueKeysWithValues: views.indices.map {
                (ObjectIdentifier(views[$0]), $0)
            })
        for callback in stats.callbacks {
            switch callback {
            case .measure(let id, let p):
                events += "measure \(ids[id]!) \(p)\n"
            case .arrange(let id): events += "arrange \(ids[id]!)\n"
            case .layout(let id): events += "layout \(ids[id]!)\n"
            }
        }
        for (index, view) in views.enumerated()
        where index == 0 || stats.delivered.contains(ObjectIdentifier(view)) {
            let r = view.layoutResult!
            let f = view.frame
            events += "result \(index) \(r.visibility) \(f.origin.x) \(f.origin.y) "
            events += "\(f.size.width) \(f.size.height) "
            for edges in [r.contentInsets, r.overflow] {
                events += "\(edges.top) \(edges.right) \(edges.bottom) \(edges.left) "
            }
            events += "\(number(r.firstBaseline)) \(number(r.lastBaseline))\n"
        }
        #endif
    }

    private static func number(_ value: Double?) -> String {
        value.map { String($0) } ?? "-"
    }

    #endif

    private static func symbol(_ name: String) -> UnsafeMutableRawPointer {
        #if os(Linux)
        let handle: UnsafeMutableRawPointer? = nil
        #else
        let handle = unsafe UnsafeMutableRawPointer(bitPattern: -2)
        #endif
        // Collider loads the fixture libraries for the process lifetime.
        return unsafe dlsym(handle, name)!
    }

    private final class Item: View, ~Sendable {
        isolated deinit {}
        let trace: Trace
        let index: Int
        let verify: Bool
        var delivered = false

        init(_ trace: Trace, _ index: Int, _ verify: Bool) {
            self.trace = trace
            self.index = index
            self.verify = verify
            super.init()
            layoutStyle = trace.style(index)
        }

        override var intrinsicContentSize: Size {
            let size = trace.measure(index)
            return Size(width: size.width, height: size.height)
        }

        override func arrange(in rect: Rect) {
            if verify {
                precondition(!delivered)
                delivered = true
            }
            super.arrange(in: rect)
        }
    }

    // Reconstruct only from fixture data. No retained style, child order,
    // measurement cache or frame is an input to the expected result.
    private static func reconstruct(
        _ trace: Trace, width: Double, front: Bool, count: Int
    ) -> [Item] {
        let items = (0..<count).map { Item(trace, $0, false) }
        for index in items.indices.dropFirst() {
            items[trace.specs[index].parent].addArrangedSubview(items[index])
        }
        let root = items[0]
        if front { root.insertSubview(items.last!, at: 0) }
        root.frame = Rect(x: 0, y: 0, width: width, height: trace.sizes[0].height)
        root.layoutIfNeeded()
        return items
    }

    package static func run() throws {
        let args = CommandLine.arguments
        let verify = args[3] == "verify"
        let checkpoint = args[3] == "memory" ? memoryProbe() : nil
        let trace = try Trace(args[1], diagnostic: checkpoint != nil)
        let context = UIContext(services: .inMemory(), runtimeHost: .inMemory())
        var output = ""
        var changes = ""
        #if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
        var work = ""
        var events = ""
        #endif
        context.construct {
            var views: [View] = []
            var previous: [LayoutResult?] = []
            var front = false
            weak var mountedRoot: View?
            #if LAYOUT_SOLVE
            var samples: [(UInt64, UInt64, UInt64, UInt64, UInt64, Int)] = []
            #else
            var samples: [(UInt64, UInt64, UInt64)] = []
            #endif
            samples.reserveCapacity(trace.edits.count)
            checkpoint?(-1)
            for edit in trace.edits {
                #if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
                let stats = ViewLayoutDiagnostics.begin()
                #endif
                #if LAYOUT_SOLVE
                LayoutSolveTiming.reset()
                #endif
                trace.measurements = 0
                let start = DispatchTime.now().uptimeNanoseconds
                var ready = start
                var mutated = start
                if edit.action == 2 {
                    views = []
                    trace.sizes = []
                } else {
                    if edit.action == 1 {
                        trace.sizes = trace.specs.map(\.size)
                        views.reserveCapacity(trace.specs.count)
                        for index in trace.specs.indices {
                            let spec = trace.specs[index]
                            let item = Item(trace, index, verify)
                            views.append(item)
                            if index > 0 {
                                views[spec.parent].addArrangedSubview(item)
                            }
                        }
                        ready = DispatchTime.now().uptimeNanoseconds
                    }
                    let root = views[0]
                    if edit.action >= 3 {
                        let last = views.last!
                        switch edit.action {
                        case 3: root.insertSubview(last, at: 0)
                        case 4: last.removeFromSuperview()
                        case 5:
                            root.addArrangedSubview(last)
                        case 6: root.addSubview(last)
                        default: preconditionFailure()
                        }
                    }
                    for (index, size) in edit.changes {
                        trace.sizes[index] = size
                        let measured = trace.specs[index].measured
                        if measured {
                            views[index].invalidateIntrinsicContentSize()
                        } else {
                            views[index].layoutStyle = trace.style(index)
                        }
                    }
                    root.frame = Rect(
                        x: 0, y: 0, width: edit.viewport, height: trace.sizes[0].height)
                    mutated = DispatchTime.now().uptimeNanoseconds
                    root.layoutIfNeeded()
                }
                let done = DispatchTime.now().uptimeNanoseconds
                #if LAYOUT_SOLVE
                let split = LayoutSolveTiming.result(finished: done)
                samples.append(
                    (
                        ready - start, mutated - ready, split.end - mutated,
                        split.delivered - split.end, done - split.delivered, split.passes
                    ))
                #else
                samples.append((ready - start, mutated - ready, done - mutated))
                #endif
                checkpoint?(trace.measurements)
                #if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
                append(stats, views: views, to: &work, events: &events)
                _ = ViewLayoutDiagnostics.begin()
                #endif
                if verify {
                    if edit.action == 1 {
                        mountedRoot = views[0]
                        previous = Array(repeating: nil, count: views.count)
                        front = false
                    }
                    if edit.action == 2 { precondition(mountedRoot == nil) }
                    if edit.action >= 3 { front = edit.action == 3 }
                    let count = views.count - (edit.action == 4 ? 1 : 0)
                    if edit.action == 4 {
                        let removed = views.last! as! Item
                        precondition(removed.superview == nil && !removed.delivered)
                    }
                    let expected =
                        count == 0
                        ? [] : reconstruct(trace, width: edit.viewport, front: front, count: count)
                    var changed: [String] = []
                    output += "\(count)\n"
                    for index in 0..<count {
                        let item = views[index] as! Item
                        let f = item.frame
                        let result = expected[index].layoutResult!
                        precondition(f == expected[index].frame, "Stale frame at view \(index)")
                        precondition(
                            item.layoutResult == result, "Stale result at view \(index)")
                        let differs = previous[index] != result
                        if differs { changed.append(String(index)) }
                        precondition(item.delivered == (index != 0 && differs))
                        previous[index] = result
                        item.delivered = false
                        output += "\(f.origin.x) \(f.origin.y) \(f.size.width) \(f.size.height)\n"
                    }
                    changes += changed.joined(separator: ",") + "\n"
                }
            }
            precondition(views.isEmpty)
            checkpoint?(-2)
            if !verify && checkpoint == nil {
                #if LAYOUT_SOLVE
                output = samples.map {
                    "\($0.0) \($0.1) \($0.2) \($0.3) \($0.4) \($0.5)\n"
                }.joined()
                #else
                output = samples.map { "\($0.0) \($0.1) \($0.2) 0\n" }.joined()
                #endif
            }
        }
        #if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
        try work.write(toFile: args[2] + ".work", atomically: false, encoding: .utf8)
        #endif
        #if LAYOUT_DIAGNOSTICS
        try events.write(toFile: args[2] + ".events", atomically: false, encoding: .utf8)
        if args.count > 4 {
            var types = "type,size,stride,alignment\n"
            for (type, size, stride, alignment) in ViewLayoutDiagnostics.typeSizes {
                types += "\(type),\(size),\(stride),\(alignment)\n"
            }
            try types.write(toFile: args[4], atomically: false, encoding: .utf8)
        }
        #endif
        if verify {
            try changes.write(toFile: args[2] + ".changes", atomically: false, encoding: .utf8)
        }
        try output.write(toFile: args[2], atomically: false, encoding: .utf8)
    }
}
