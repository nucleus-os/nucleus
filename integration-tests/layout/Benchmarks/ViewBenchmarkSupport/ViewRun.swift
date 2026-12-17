import Foundation
import Layers
import AufbauBenchmarkSupport
import NucleusGeometry
package import NucleusUI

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
        _ stats: ViewLayoutDiagnostics, views: [View], to output: inout String
    ) {
        let fields = stats.counters(views)
        if output.isEmpty { output = fields.map { $0.0 }.joined(separator: ",") + "\n" }
        output += fields.map { String($0.1) }.joined(separator: ",") + "\n"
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
            let size = trace.measure(index).size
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

    package static func run<Storage: ViewStorage>(_ storage: Storage.Type) throws {
        let args = CommandLine.arguments
        let verify = args[3] == "verify"
        let checkpoint = args[3] == "memory" ? memoryProbe() : nil
        let trace = try Trace(args[1], diagnostic: checkpoint != nil)
        let context = UIContext(services: .inMemory(), runtimeHost: .inMemory())
        var output = ""
        var changes = ""
        #if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
        var work = ""
        #endif
        try context.construct {
            var views: [View] = []
            var tree: Storage?
            var previous: [Rect?] = []
            weak var mountedRoot: View?
            var samples: [(UInt64, UInt64, UInt64)] = []
            samples.reserveCapacity(trace.edits.count)
            checkpoint?(-1)
            for edit in trace.edits {
                #if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
                let stats = ViewLayoutDiagnostics.begin()
                #endif
                trace.measurements = 0
                let start = DispatchTime.now().uptimeNanoseconds
                var ready = start
                var mutated = start
                if edit.action == 2 {
                    tree = nil
                    views = []
                    trace.sizes = []
                } else {
                    if edit.action == 1 {
                        trace.sizes = trace.specs.map(\.size)
                        tree = Storage()
                        views.reserveCapacity(trace.specs.count)
                        for index in trace.specs.indices {
                            let spec = trace.specs[index]
                            let item = Item(trace, index, verify)
                            views.append(item)
                            if index > 0 {
                                if Storage.direct {
                                    views[spec.parent].addArrangedSubview(item)
                                } else {
                                    views[spec.parent].addSubview(item)
                                }
                            }
                            try tree!.insert(item, parent: spec.parent, measured: spec.measured)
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
                            if Storage.direct {
                                root.addArrangedSubview(last)
                            } else {
                                root.addSubview(last)
                            }
                        case 6: root.addSubview(last)
                        default: preconditionFailure()
                        }
                        try tree!.move(edit.action)
                    }
                    for (index, size) in edit.changes {
                        trace.sizes[index] = size
                        let measured = trace.specs[index].measured
                        if measured {
                            views[index].invalidateIntrinsicContentSize()
                        } else {
                            views[index].layoutStyle = trace.style(index)
                        }
                        try tree!.update(index, views[index], measured: measured)
                    }
                    root.frame = Rect(
                        x: 0, y: 0, width: edit.viewport, height: trace.sizes[0].height)
                    mutated = DispatchTime.now().uptimeNanoseconds
                    try tree!.arrange(views)
                }
                let done = DispatchTime.now().uptimeNanoseconds
                samples.append((ready - start, mutated - ready, done - mutated))
                checkpoint?(trace.measurements)
                #if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
                append(stats, views: views, to: &work)
                #endif
                if verify {
                    if edit.action == 1 {
                        mountedRoot = views[0]
                        previous = Array(repeating: nil, count: views.count)
                    }
                    if edit.action == 2 { precondition(mountedRoot == nil) }
                    let count = views.count - (edit.action == 4 ? 1 : 0)
                    var changed: [String] = []
                    output += "\(count)\n"
                    for index in 0..<count {
                        let item = views[index] as! Item
                        let f = item.frame
                        if previous[index] != f { changed.append(String(index)) }
                        if index != 0 { precondition(item.delivered == (previous[index] != f)) }
                        previous[index] = f
                        item.delivered = false
                        output += "\(f.origin.x) \(f.origin.y) \(f.size.width) \(f.size.height)\n"
                    }
                    changes += changed.joined(separator: ",") + "\n"
                }
            }
            precondition(views.isEmpty)
            checkpoint?(-2)
            if !verify && checkpoint == nil {
                output = samples.map { "\($0.0) \($0.1) \($0.2) 0\n" }.joined()
            }
        }
        #if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
        try work.write(toFile: args[2] + ".work", atomically: false, encoding: .utf8)
        #endif
        #if LAYOUT_DIAGNOSTICS
        if args.count > 4 {
            var types = "type,size,stride,alignment\n"
            for (type, size, stride, alignment) in LayoutDiagnostics.typeSizes {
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

@MainActor
package protocol ViewStorage {
    static var direct: Bool { get }
    init()
    mutating func insert(_ view: View, parent: Int, measured: Bool) throws
    mutating func move(_ action: Int) throws
    mutating func update(_ index: Int, _ view: View, measured: Bool) throws
    mutating func arrange(_ views: [View]) throws
}
