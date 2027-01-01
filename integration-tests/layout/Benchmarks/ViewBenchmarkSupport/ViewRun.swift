import Foundation
import Layers
import BitmeadowGeometry
#if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
package import BitmeadowUI
#else
internal import BitmeadowUI
#endif

#if os(Linux)
import Glibc
#else
import Darwin
#endif

#if LAYOUT_PHASES
// Run before verification in the same executable. Keep reconstruction,
// CSV formatting and callback recording out of the timed history.
@MainActor
package struct PhaseTrace {
    private var rows: [(ViewLayoutDiagnostics, Int, Int, Int, Int, Int)] = []
    private var viewport: Double?
    fileprivate var slowestFlush: (wall: Int, cpu: Int, solve: Int, delivery: Int, hooks: Int)?

    package init(count: Int) {
        rows.reserveCapacity(count)
    }

    package mutating func capture(
        _ stats: ViewLayoutDiagnostics, _ views: [View], _ edit: Edit,
        _ ready: UInt64, _ mutated: UInt64, _ done: UInt64
    ) {
        var clock = 0
        var setter = 0
        var constructed = 0
        if edit.action == 0, edit.changes.isEmpty, viewport == edit.viewport,
            let root = views.first
        {
            let frame = root.frame
            let x = frame.x, y = frame.y, width = frame.width, height = frame.height
            // Pair the empty interval with the unchanged setter. Neither
            // interval includes layoutIfNeeded or rectangle construction.
            for _ in 0..<256 {
                let a = DispatchTime.now().uptimeNanoseconds
                let b = DispatchTime.now().uptimeNanoseconds
                root.frame = frame
                let c = DispatchTime.now().uptimeNanoseconds
                root.frame = Rect(x: x, y: y, width: width, height: height)
                let d = DispatchTime.now().uptimeNanoseconds
                clock += Int(b - a)
                setter += Int(c - b)
                constructed += Int(d - c)
            }
        }
        viewport = edit.action == 2 ? nil : edit.viewport
        rows.append(
            (
                stats, Int(mutated - ready), Int(done - mutated), clock / 256, setter / 256,
                constructed / 256
            ))
    }

    // One fresh line per process, after the complete measured history.
    // Pair the first allocation of accessibility properties with a
    // second write on the same child. Charge neither to ranked layout.
    package func write(_ path: String, in context: UIContext) throws {
        // Keep the capability probe out of the last operation's counters.
        _ = ViewLayoutDiagnostics.begin()
        let probe = context.construct {
            let row = View(flow: .row, alignment: .start)
            let items = (0..<4).map { _ in View() }
            for child in items {
                child.layoutStyle.width = .points(16)
                child.layoutStyle.height = .points(12)
                child.layoutStyle.shrink = 0
                row.addArrangedSubview(child)
            }
            let first = items[0]
            let size = row.measure(.unconstrained)
            precondition(size.width == 64 && first.frame == .zero)
            row.arrange(in: Rect(x: 0, y: 0, width: 80, height: 16))
            precondition(first.frame.size.width == 16 && first.accessibilityLabel == nil)
            let start = DispatchTime.now().uptimeNanoseconds
            first.accessibilityLabel = "First"
            let middle = DispatchTime.now().uptimeNanoseconds
            first.accessibilityLabel = "Second"
            let end = DispatchTime.now().uptimeNanoseconds
            precondition(first.accessibilityLabel == "Second")
            let manual = View()
            row.addSubview(manual)
            row.layoutIfNeeded()
            // Neither display nor another layout hook should run here.
            @MainActor func clean(_ view: View) -> Int {
                let before = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<256 { view.layoutIfNeeded() }
                return Int(DispatchTime.now().uptimeNanoseconds - before) / 256
            }
            return (Int(middle - start), Int(end - middle), clean(row), clean(first), clean(manual))
        }
        var output = ""
        for (stats, mutation, flush, clock, setter, constructed) in rows {
            let fields =
                stats.counters([]) + [
                    ("mutationNs", mutation), ("flushNs", flush),
                    ("clockNs", clock), ("unchangedFrameNs", setter),
                    ("constructedFrameNs", constructed),
                    ("firstLabelNs", output.isEmpty ? probe.0 : 0),
                    ("secondLabelNs", output.isEmpty ? probe.1 : 0),
                    ("cleanRootNs", output.isEmpty ? probe.2 : 0),
                    ("cleanMemberNs", output.isEmpty ? probe.3 : 0),
                    ("cleanManualNs", output.isEmpty ? probe.4 : 0),
                    ("slowFlushNs", output.isEmpty ? slowestFlush?.wall ?? 0 : 0),
                    ("slowThreadNs", output.isEmpty ? slowestFlush?.cpu ?? 0 : 0),
                    ("slowSolveNs", output.isEmpty ? slowestFlush?.solve ?? 0 : 0),
                    ("slowDeliveryNs", output.isEmpty ? slowestFlush?.delivery ?? 0 : 0),
                    ("slowHooksNs", output.isEmpty ? slowestFlush?.hooks ?? 0 : 0),
                ]
            if output.isEmpty { output = fields.map { $0.0 }.joined(separator: ",") + "\n" }
            output += fields.map { String($0.1) }.joined(separator: ",") + "\n"
        }
        try output.write(toFile: path + ".work", atomically: false, encoding: .utf8)
    }
}
#endif

@MainActor
package enum ViewRun {
    package typealias Checkpoint = @convention(c) (Int64) -> Void

    package static func memoryProbe() -> Checkpoint {
        // Matches layout_checkpoint in the process-local allocation probe.
        unsafe unsafeBitCast(symbol("layout_checkpoint"), to: Checkpoint.self)
    }

    #if LAYOUT_DIAGNOSTICS
    package static func append(
        _ stats: ViewLayoutDiagnostics, views: [View], to output: inout String,
        events: inout String
    ) {
        let fields = stats.counters(views)
        if output.isEmpty { output = fields.map { $0.0 }.joined(separator: ",") + "\n" }
        output += fields.map { String($0.1) }.joined(separator: ",") + "\n"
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
        #if LAYOUT_SUBSTITUTION
        weak var reference: ViewReference?

        override func layout() {
            if index == 0 { reference?.layout() }
        }
        #endif

        #if LAYOUT_PHASES
        // Includes allocation and stored defaults before the initializer
        // body. Keep the timing probe out of the ranked object layout.
        static var entered = ContinuousClock.now
        #endif

        init(_ trace: Trace, _ index: Int, _ verify: Bool) {
            #if LAYOUT_PHASES
            Self.entered = .now
            #endif
            self.trace = trace
            self.index = index
            self.verify = verify
            super.init()
            #if LAYOUT_PHASES
            let start = ContinuousClock.now
            defer { ViewLayoutDiagnostics.currentStyleSample(start) }
            #endif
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
                #if LAYOUT_SUBSTITUTION
                trace.deliveryOrder.append(index)
                #endif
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

    #if LAYOUT_PHASES && os(Linux)
    // Repeat a first fixed-leaf edit after the real history. Keep all
    // components from the same slow sample. Thread time excludes descheduling.
    private static func probeFirstEdit(_ trace: Trace, into phases: inout PhaseTrace) {
        guard trace.edits.count >= 2, trace.edits[0].action == 1 else { return }
        let edit = trace.edits[1]
        guard edit.action == 0, edit.changes.count == 1, let (index, size) = edit.changes.first,
            trace.specs[index].kind == .item, edit.viewport == trace.edits[0].viewport
        else { return }
        func threadTime() -> Int {
            var stamp = timespec()
            precondition(unsafe clock_gettime(CLOCK_THREAD_CPUTIME_ID, &stamp) == 0)
            return stamp.tv_sec * 1_000_000_000 + stamp.tv_nsec
        }
        for _ in 0..<64 {
            _ = ViewLayoutDiagnostics.begin()
            trace.sizes = trace.specs.map(\.size)
            let items = reconstruct(
                trace, width: edit.viewport, front: false, count: trace.specs.count)
            let stats = ViewLayoutDiagnostics.begin()
            trace.sizes[index] = size
            items[index].layoutStyle = trace.style(index)
            items[0].frame = Rect(width: edit.viewport, height: trace.sizes[0].height)
            let cpu = threadTime()
            let start = DispatchTime.now().uptimeNanoseconds
            items[0].layoutIfNeeded()
            let wall = Int(DispatchTime.now().uptimeNanoseconds - start)
            let elapsed = threadTime() - cpu
            // Keep destruction of the hierarchy outside both clocks.
            withExtendedLifetime(items) {}
            if wall > (phases.slowestFlush?.wall ?? 0) {
                let fields = Dictionary(uniqueKeysWithValues: stats.counters([]))
                phases.slowestFlush = (
                    wall, elapsed, fields["solverNs"]!, fields["deliveryNs"]!, fields["hooksNs"]!
                )
            }
        }
        trace.sizes = []
    }
    #endif

    package static func run() throws {
        let verify = CommandLine.arguments[3] == "verify"
        #if LAYOUT_PHASES
        if verify { try replay(verify: false) }
        #endif
        try replay(verify: verify)
    }

    private static func replay(verify: Bool) throws {
        let args = CommandLine.arguments
        let checkpoint = args[3] == "memory" ? memoryProbe() : nil
        let trace = try Trace(args[1], diagnostic: checkpoint != nil)
        let context = UIContext(services: .inMemory(), runtimeHost: .inMemory())
        var output = ""
        var changes = ""
        #if LAYOUT_SUBSTITUTION
        var order = ""
        var adapter = ""
        let unrounded = args.last == "--unrounded"
        let reference = args.count > 4 ? ViewReference(unrounded: unrounded, verify: verify) : nil
        #endif
        #if LAYOUT_PHASES
        var phases = PhaseTrace(count: trace.edits.count)
        #elseif LAYOUT_DIAGNOSTICS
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
                    #if LAYOUT_SUBSTITUTION
                    reference?.destroy()
                    #endif
                    views = []
                    trace.sizes = []
                } else {
                    if edit.action == 1 {
                        trace.sizes = trace.specs.map(\.size)
                        views.reserveCapacity(trace.specs.count)
                        for index in trace.specs.indices {
                            let spec = trace.specs[index]
                            #if LAYOUT_PHASES
                            let constructing = ContinuousClock.now
                            #endif
                            let item = Item(trace, index, verify)
                            #if LAYOUT_PHASES
                            stats.constructing += constructing.duration(to: .now)
                            stats.allocating += constructing.duration(to: Item.entered)
                            #endif
                            views.append(item)
                            if index > 0 {
                                #if LAYOUT_SUBSTITUTION
                                if reference != nil {
                                    views[spec.parent].addSubview(item)
                                    continue
                                }
                                #endif
                                #if LAYOUT_PHASES
                                let attaching = ContinuousClock.now
                                #endif
                                views[spec.parent].addArrangedSubview(item)
                                #if LAYOUT_PHASES
                                stats.attaching += attaching.duration(to: .now)
                                #endif
                            }
                        }
                        #if LAYOUT_SUBSTITUTION
                        reference?.mount(views, trace)
                        #endif
                        ready = DispatchTime.now().uptimeNanoseconds
                    }
                    let root = views[0]
                    if edit.action >= 3 {
                        let last = views.last!
                        switch edit.action {
                        case 3: root.insertSubview(last, at: 0)
                        case 4: last.removeFromSuperview()
                        case 5:
                            #if LAYOUT_SUBSTITUTION
                            if reference != nil {
                                root.addSubview(last)
                                break
                            }
                            #endif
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
                    #if LAYOUT_SUBSTITUTION
                    reference?.update(edit)
                    #endif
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
                #if LAYOUT_PHASES
                if !verify {
                    phases.capture(stats, views, edit, ready, mutated, done)
                    continue
                }
                #elseif LAYOUT_DIAGNOSTICS
                append(stats, views: views, to: &work, events: &events)
                _ = ViewLayoutDiagnostics.begin()
                #endif
                if verify {
                    #if LAYOUT_SUBSTITUTION
                    order += trace.deliveryOrder.map(String.init).joined(separator: ",") + "\n"
                    trace.deliveryOrder.removeAll()
                    if let reference { adapter += reference.diagnostic() }
                    #endif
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
                        #if LAYOUT_SUBSTITUTION
                        if reference == nil { precondition(item.layoutResult == result) }
                        #else
                        precondition(item.layoutResult == result, "Stale result at view \(index)")
                        #endif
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
            #if LAYOUT_PHASES && os(Linux)
            if !verify { probeFirstEdit(trace, into: &phases) }
            #endif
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
        if args.count > 4 {
            var types = "type,size,stride,alignment\n"
            for (type, size, stride, alignment) in ViewLayoutDiagnostics.typeSizes {
                types += "\(type),\(size),\(stride),\(alignment)\n"
            }
            try types.write(toFile: args[4], atomically: false, encoding: .utf8)
        }
        #endif
        if verify {
            #if LAYOUT_SUBSTITUTION
            try order.write(toFile: args[2] + ".order", atomically: false, encoding: .utf8)
            if reference != nil {
                try adapter.write(toFile: args[2] + ".adapter", atomically: false, encoding: .utf8)
            }
            #endif
            try changes.write(toFile: args[2] + ".changes", atomically: false, encoding: .utf8)
        }
        try output.write(toFile: args[2], atomically: false, encoding: .utf8)
    }
}

#if LAYOUT_SUBSTITUTION
extension ViewRun {
    // The preloaded provider owns its tree until destroy. It borrows a
    // measurement context on the UI thread and lends four floats per node
    // until the next mutation. Only validation processes load this ABI.
    @MainActor @safe
    private final class ViewReference {
        private typealias Measure =
            @convention(c) (
                UnsafeMutableRawPointer, Int, UnsafeMutablePointer<Float>
            ) -> Void
        private typealias Mount =
            @convention(c) (
                Int, UnsafePointer<Int32>, Int32, Int32, Measure, UnsafeMutableRawPointer
            ) -> UnsafeMutableRawPointer
        private typealias Mutate =
            @convention(c) (
                UnsafeMutableRawPointer, Int32, Int, UnsafePointer<Int32>?
            ) -> Void
        private typealias Solve =
            @convention(c) (
                UnsafeMutableRawPointer, Float
            ) -> UnsafePointer<Float>
        private typealias Destroy = @convention(c) (UnsafeMutableRawPointer) -> Void

        private let create: Mount
        private let mutate: Mutate
        private let solve: Solve
        private let release: Destroy
        private let unrounded: Bool
        private var tree: UnsafeMutableRawPointer?
        private var views: [View] = []
        private var order: [Int] = []
        private var changes: [(View, Rect)] = []
        private var width: Double?
        private var dirty = false

        // The ranked fixtures have no baselines, negative offsets or
        // clipping. Right and bottom overflow can still change a delivery.
        private struct Geometry: Equatable {
            let x, y, width, height, right, bottom: Double
        }
        private struct Extent {
            var right = 0.0
            var bottom = 0.0
        }
        private var specs: [Spec] = []
        private var extent: [Extent] = []
        private var previous: [Geometry?] = []

        private let verify: Bool
        private var syncNS: UInt64 = 0
        private var solveNS: UInt64 = 0
        private var diffNS: UInt64 = 0

        func diagnostic() -> String {
            defer {
                syncNS = 0
                solveNS = 0
                diffNS = 0
            }
            return "\(syncNS),\(solveNS),\(diffNS)\n"
        }

        init(unrounded: Bool, verify: Bool) {
            self.verify = verify
            self.unrounded = unrounded
            unsafe create = unsafeBitCast(ViewRun.symbol("layout_mount"), to: Mount.self)
            unsafe mutate = unsafeBitCast(ViewRun.symbol("layout_mutate"), to: Mutate.self)
            unsafe solve = unsafeBitCast(ViewRun.symbol("layout_solve"), to: Solve.self)
            unsafe release = unsafeBitCast(ViewRun.symbol("layout_destroy"), to: Destroy.self)
        }

        func mount(_ items: [View], _ trace: Trace) {
            let start = verify ? DispatchTime.now().uptimeNanoseconds : 0
            views = items
            (views[0] as! ViewRun.Item).reference = self
            specs = trace.specs
            extent = Array(repeating: Extent(), count: items.count)
            previous = Array(repeating: nil, count: items.count)
            var words: [Int32] = []
            words.reserveCapacity(items.count * 4)
            for spec in trace.specs {
                words.append(Int32(spec.parent))
                words.append(Int32(spec.size.width))
                words.append(Int32(spec.size.height))
                words.append(Int32(spec.kind.rawValue))
            }
            // The adapter calls back synchronously from layout on the same
            // thread. It never retains the pointer past destroy.
            let measure: Measure = { ptr, index, output in
                let driver = unsafe Unmanaged<ViewReference>.fromOpaque(ptr).takeUnretainedValue()
                let size = MainActor.assumeIsolated {
                    driver.views[index].measure(.unconstrained)
                }
                unsafe output[0] = Float(size.width)
                unsafe output[1] = Float(size.height)
            }
            unsafe tree = words.withUnsafeBufferPointer { buffer in
                unsafe create(
                    items.count, buffer.baseAddress!, trace.wrap ? 1 : 0, unrounded ? 1 : 0,
                    measure, Unmanaged.passUnretained(self).toOpaque())
            }
            if verify { syncNS += DispatchTime.now().uptimeNanoseconds - start }
        }

        func update(_ edit: Edit) {
            guard edit.action != 0 || !edit.changes.isEmpty || width != edit.viewport else {
                return
            }
            let start = verify ? DispatchTime.now().uptimeNanoseconds : 0
            if edit.action != 0 {
                // Children publish before their parent, in native sibling order.
                order.removeAll(keepingCapacity: true)
                var stack = [views[0]]
                while let node = stack.popLast() {
                    order.append((node as! ViewRun.Item).index)
                    stack.append(contentsOf: node.subviews)
                }
                order.reverse()
            }
            if edit.action >= 3 || !edit.changes.isEmpty {
                var words: [Int32] = []
                words.reserveCapacity(edit.changes.count * 3)
                for (index, size) in edit.changes {
                    words.append(Int32(index))
                    words.append(Int32(size.width))
                    words.append(Int32(size.height))
                }
                words.withUnsafeBufferPointer { buffer in
                    unsafe mutate(tree!, Int32(edit.action), edit.changes.count, buffer.baseAddress)
                }
            }
            width = edit.viewport
            dirty = true
            views[0].setNeedsLayout()
            if verify { syncNS += DispatchTime.now().uptimeNanoseconds - start }
        }

        func layout() {
            guard dirty else { return }
            dirty = false
            let start = verify ? DispatchTime.now().uptimeNanoseconds : 0
            let frames = unsafe solve(tree!, Float(width!))
            let solved = verify ? DispatchTime.now().uptimeNanoseconds : 0
            // Consume descendants' far edges in postorder. A root never
            // receives an arrange callback and needs no extent.
            for index in order where index != 0 {
                let i = index * 4
                let x = unsafe Double(frames[i])
                let y = unsafe Double(frames[i + 1])
                let w = unsafe Double(frames[i + 2])
                let h = unsafe Double(frames[i + 3])
                let right = max(w, extent[index].right)
                let bottom = max(h, extent[index].bottom)
                extent[index] = Extent()
                let parent = specs[index].parent
                if parent != 0 {
                    extent[parent].right = max(extent[parent].right, x + right)
                    extent[parent].bottom = max(extent[parent].bottom, y + bottom)
                }
                let geometry = Geometry(
                    x: x, y: y, width: w, height: h, right: right, bottom: bottom)
                if geometry != previous[index] {
                    previous[index] = geometry
                    changes.append((views[index], Rect(x: x, y: y, width: w, height: h)))
                }
            }
            if verify {
                solveNS = solved - start
                diffNS = DispatchTime.now().uptimeNanoseconds - solved
            }
            let root = views[0]
            root.uiContext.deliverReferenceFrames(changes, root: root)
            changes.removeAll(keepingCapacity: true)
        }

        func destroy() {
            let start = verify ? DispatchTime.now().uptimeNanoseconds : 0
            unsafe release(tree!)
            unsafe tree = nil
            width = nil
            views = []
            order = []
            changes = []
            specs = []
            extent = []
            previous = []
            if verify { syncNS += DispatchTime.now().uptimeNanoseconds - start }
        }
    }
}
#endif
