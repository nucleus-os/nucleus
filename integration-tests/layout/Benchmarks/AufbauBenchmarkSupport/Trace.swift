package import AufbauCore
import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

package struct Spec {
    package enum Kind: Int {
        case item, row, column, measured, flexible, grid, cell, limits, percentage, span, shaped
        // Only the native view workload driver receives these kinds.
        case wrapped, resolvedGrid, contentGrid, basis, limited, spanGrid, area, paragraph
    }
    package let parent: Int
    package let size: LayoutSize
    package let kind: Kind
    package var measured: Bool { kind == .measured || kind == .shaped }
}

package struct Edit {
    package let action: Int
    package let viewport: Double
    package let changes: [(Int, LayoutSize)]
}

private typealias Shape = @convention(c) (Int64) -> Int64
private typealias Checkpoint = @convention(c) (Int64) -> Void

private func symbol(_ name: String) -> UnsafeMutableRawPointer {
    #if os(Linux)
    let handle: UnsafeMutableRawPointer? = nil
    #else
    let handle = unsafe UnsafeMutableRawPointer(bitPattern: -2)
    #endif
    // Collider preloads the shared fixtures for the process lifetime.
    return unsafe dlsym(handle, name)!
}

package final class Trace {
    package let specs: [Spec]
    let wrap: Bool
    package let edits: [Edit]
    private let shape: Shape?
    private let diagnostic: Bool
    package var measurements: Int64 = 0
    package var sizes: [LayoutSize] = []

    package init(_ file: String, diagnostic: Bool) throws {
        let input = try String(contentsOfFile: file, encoding: .utf8)
        var numbers = input.split(whereSeparator: { $0.isWhitespace }).map { Int($0)! }
            .makeIterator()
        let count = numbers.next()!
        wrap = numbers.next()! != 0
        let steps = numbers.next()!
        func size() -> LayoutSize {
            LayoutSize(width: Double(numbers.next()!), height: Double(numbers.next()!))
        }
        specs = (0..<count).map { _ in
            Spec(parent: numbers.next()!, size: size(), kind: Spec.Kind(rawValue: numbers.next()!)!)
        }
        self.diagnostic = diagnostic
        // Signature matches layout_shape in shape.cpp.
        shape =
            specs.contains(where: { $0.kind == .shaped })
            ? unsafe unsafeBitCast(symbol("layout_shape"), to: Shape.self) : nil
        _ = shape?(-1)
        edits = (0..<steps).map { _ in
            Edit(
                action: numbers.next()!, viewport: Double(numbers.next()!),
                changes: (0..<numbers.next()!).map { _ in (numbers.next()!, size()) })
        }
    }

    package func measure(_ id: Int) -> LayoutMetrics {
        guard specs[id].measured else { return LayoutMetrics() }
        if diagnostic { measurements += 1 }
        let size = sizes[id]
        if let shape {
            return LayoutMetrics(
                size: LayoutSize(width: Double(shape(Int64(size.width))), height: size.height))
        }
        return LayoutMetrics(size: size)
    }

    package func style(_ id: Int) -> LayoutStyle {
        let node = specs[id]
        var style = LayoutStyle(flow: node.kind == .column ? .column : .row)
        if id == 0 && wrap { style.wrap = .wrap }
        if node.kind == .grid {
            style.grid = LayoutGrid(columns: [.maxContent, .fraction(1), .fraction(1)])
            style.columnGap = 8
        }
        if node.kind == .limits { style.columnGap = 8 }
        if id > 0 && specs[node.parent].kind == .limits {
            style.grow = 1
            style.shrink = 1
            if id == 1 {
                style.minWidth = .points(90)
                style.maxWidth = .points(110)
            }
        }
        if node.measured { return style }
        let size = sizes[id]
        style.height = .points(size.height)
        switch node.kind {
        case .percentage: style.width = .percent(size.width / 100)
        case .flexible:
            style.width = .points(0)
            style.grow = 1
        case .span: style.gridColumn = LayoutPlacement(span: 2)
        case .cell: break
        default: if id != 0 { style.width = .points(size.width) }
        }
        return style
    }
}

package protocol Driver {
    associatedtype Node
    init(_ trace: Trace) throws
    mutating func edit(_ edit: Edit) throws
    mutating func layout(_ proposal: LayoutProposal) throws -> [Node]
    func index(_ node: Node) -> Int
    func result(_ id: Int) throws -> LayoutResult
}

package func run<D: Driver>(_ driver: D.Type) throws {
    let args = CommandLine.arguments
    let verify = args[3] == "verify"
    // The signed step marker and count match layout_checkpoint in memory.c.
    let checkpoint =
        args[3] == "memory"
        ? unsafe unsafeBitCast(symbol("layout_checkpoint"), to: Checkpoint.self) : nil
    let trace = try Trace(args[1], diagnostic: checkpoint != nil)
    var tree: D?
    var delivered: [LayoutResult?] = []
    var samples: [(UInt64, UInt64, UInt64, UInt64)] = []
    samples.reserveCapacity(trace.edits.count)
    var output = ""
    var changes = ""
    checkpoint?(-1)
    for edit in trace.edits {
        trace.measurements = 0
        let start = DispatchTime.now().uptimeNanoseconds
        var ready = start
        var mutated = start
        let solved: UInt64
        var changed: [D.Node] = []
        if edit.action == 2 {
            tree = nil
            trace.sizes = []
            delivered = []
            solved = DispatchTime.now().uptimeNanoseconds
        } else {
            if edit.action == 1 {
                trace.sizes = trace.specs.map(\.size)
                tree = try D(trace)
                delivered = Array(repeating: nil, count: trace.specs.count)
                ready = DispatchTime.now().uptimeNanoseconds
            }
            try tree!.edit(edit)
            let offer = LayoutProposal(width: LayoutAxis(definite: edit.viewport))
            mutated = DispatchTime.now().uptimeNanoseconds
            changed = try tree!.layout(offer)
            solved = DispatchTime.now().uptimeNanoseconds
            for node in changed {
                let id = tree!.index(node)
                let result = try tree!.result(id)
                if verify { precondition(delivered[id] != result) }
                delivered[id] = result
            }
        }
        let done = edit.action == 2 ? solved : DispatchTime.now().uptimeNanoseconds
        samples.append((ready - start, mutated - ready, solved - mutated, done - solved))
        checkpoint?(trace.measurements)
        if verify {
            let count = delivered.count - (edit.action == 4 ? 1 : 0)
            output += "\(count)\n"
            changes +=
                changed.map { tree!.index($0) }.sorted().map(String.init).joined(separator: ",")
                + "\n"
            for id in 0..<count {
                let value = try tree!.result(id)
                precondition(value == delivered[id])
                let frame = value.frame
                output += "\(frame.x) \(frame.y) \(frame.size.width) \(frame.size.height)\n"
            }
        }
    }
    checkpoint?(-2)
    if verify {
        try changes.write(toFile: args[2] + ".changes", atomically: false, encoding: .utf8)
    } else if checkpoint == nil {
        output = samples.map { "\($0.0) \($0.1) \($0.2) \($0.3)\n" }.joined()
    }
    try output.write(toFile: args[2], atomically: false, encoding: .utf8)
}
