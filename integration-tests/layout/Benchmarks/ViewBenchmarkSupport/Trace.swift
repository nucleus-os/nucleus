package import BitmeadowUI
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
        case wrapped, resolvedGrid, contentGrid, basis, limited, spanGrid, area, paragraph, fixedRow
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
    package let wrap: Bool
    package let edits: [Edit]
    private let shape: Shape?
    private let diagnostic: Bool
    package var measurements: Int64 = 0
    #if LAYOUT_SUBSTITUTION
    var deliveryOrder: [Int] = []
    #endif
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

    package func measure(_ id: Int) -> LayoutSize {
        guard specs[id].measured else { return LayoutSize() }
        if diagnostic { measurements += 1 }
        let size = sizes[id]
        if let shape {
            return LayoutSize(width: Double(shape(Int64(size.width))), height: size.height)
        }
        return size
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
