import Foundation
import Layers
import NucleusGeometry
import NucleusUI

#if os(Linux)
import Glibc
#else
import Darwin
#endif

@main
enum LayoutBenchmarks {
    private typealias Checkpoint = @convention(c) (Int64) -> Void
    private typealias Shape = @convention(c) (Int64) -> Int64

    private static func symbol(_ name: String) -> UnsafeMutableRawPointer {
        #if os(Linux)
        let handle: UnsafeMutableRawPointer? = nil
        #else
        let handle = unsafe UnsafeMutableRawPointer(bitPattern: -2)
        #endif
        // Collider loads the fixture libraries for the process lifetime.
        return unsafe dlsym(handle, name)!
    }

    enum Kind: Int {
        case item, row, column, measured, flexible, grid, cell, limits
        case shaped = 10
    }

    struct Spec {
        let parent: Int
        let size: Size
        let kind: Kind
    }

    struct Edit {
        let action: Int
        let viewport: Double
        let changes: [(Int, Size)]
    }

    @MainActor
    private class Item: View, ~Sendable {
        isolated deinit {}
        var metrics = Size.zero
        static var shape: Shape?
        override var intrinsicContentSize: Size {
            guard let shape = Item.shape else { return metrics }
            return Size(width: Double(shape(Int64(metrics.width))), height: metrics.height)
        }
    }

    @MainActor
    private final class CountedItem: Item, ~Sendable {
        isolated deinit {}
        static var measurements: Int64 = 0
        override var intrinsicContentSize: Size {
            Self.measurements += 1
            return super.intrinsicContentSize
        }
    }

    @MainActor
    private static func mount(_ specs: [Spec], wrap: Bool, diagnostic: Bool) -> [View] {
        var views: [View] = []
        views.reserveCapacity(specs.count)
        for (index, spec) in specs.enumerated() {
            let view: View
            switch spec.kind {
            case .item, .measured, .cell, .shaped:
                let leaf =
                    diagnostic && (spec.kind == .measured || spec.kind == .shaped)
                    ? CountedItem() : Item()
                leaf.metrics = spec.size
                view = leaf
            case .grid:
                let grid = GridView(columns: [.content(), .flexible(), .flexible()])
                grid.columnGap = 8
                view = grid
            case .row, .column, .flexible, .limits:
                let container = FlexView()
                if spec.kind == .limits { container.columnGap = 8 }
                container.direction = spec.kind == .column ? .column : .row
                container.wrap = wrap ? .wrap : .noWrap
                container.itemAlignment = .leading
                view = container
            }
            if spec.kind == .flexible {
                view.growFactor = 1
                view.layoutBasis = 0
            } else if spec.kind != .measured && spec.kind != .shaped {
                view.layoutBasis =
                    specs[spec.parent].kind == .column ? spec.size.height : spec.size.width
            }
            view.shrinkFactor = 0
            if index > 0 && specs[spec.parent].kind == .limits {
                view.shrinkFactor = 1
                view.growFactor = 1
                if index == 1 {
                    view.minimumLayoutExtent = 90
                    view.maximumLayoutExtent = 110
                }
            }
            if index > 0, let grid = views[spec.parent] as? GridView {
                grid.addArrangedSubview(view)
            } else if index > 0 {
                (views[spec.parent] as! FlexView).addArrangedSubview(view)
            }
            views.append(view)
        }
        return views
    }

    @MainActor
    private static func mutate(_ views: [View], specs: [Spec], edit: Edit) {
        if edit.action >= 3 {
            let root = views[0] as! FlexView
            let last = views.last!
            switch edit.action {
            case 3: root.replaceArrangedSubviews(with: [last] + views.dropFirst().dropLast())
            case 4: root.removeArrangedSubview(last)
            case 5: root.addArrangedSubview(last)
            case 6: root.replaceArrangedSubviews(with: Array(views.dropFirst()))
            default: preconditionFailure()
            }
        }
        for (index, size) in edit.changes {
            let spec = specs[index]
            let view = views[index]
            if let leaf = view as? Item {
                leaf.metrics = size
                if spec.kind == .measured || spec.kind == .shaped {
                    leaf.invalidateIntrinsicContentSize()
                    continue
                }
            }
            view.layoutBasis = specs[spec.parent].kind == .column ? size.height : size.width
        }
        let root = views[0]
        if root.frame.size.width != edit.viewport {
            root.frame = Rect(x: 0, y: 0, width: edit.viewport, height: specs[0].size.height)
        }
    }

    @MainActor
    static func main() throws {
        let arguments = CommandLine.arguments
        let verify = arguments[3] == "verify"
        // The signatures match layout_checkpoint in memory.c and layout_shape in shape.cpp.
        let checkpoint =
            arguments[3] == "memory"
            ? unsafe unsafeBitCast(symbol("layout_checkpoint"), to: Checkpoint.self) : nil
        // Collider owns the integer trace. Decode it before starting the clock.
        let input = try String(contentsOfFile: arguments[1], encoding: .utf8)
        var numbers = input.split(whereSeparator: { $0.isWhitespace }).map { Int($0)! }
            .makeIterator()
        let count = numbers.next()!
        let wrap = numbers.next()! != 0
        let steps = numbers.next()!
        func size() -> Size {
            Size(width: Double(numbers.next()!), height: Double(numbers.next()!))
        }
        let specs = (0..<count).map { _ in
            Spec(parent: numbers.next()!, size: size(), kind: Kind(rawValue: numbers.next()!)!)
        }
        if specs.contains(where: { $0.kind == .shaped }) {
            Item.shape = unsafe unsafeBitCast(symbol("layout_shape"), to: Shape.self)
            _ = Item.shape?(-1)
        }
        let edits = (0..<steps).map { _ in
            Edit(
                action: numbers.next()!, viewport: Double(numbers.next()!),
                changes: (0..<numbers.next()!).map { _ in (numbers.next()!, size()) })
        }
        let context = UIContext(services: .inMemory(), runtimeHost: .inMemory())
        var output = ""
        context.construct {
            var views: [View] = []
            weak var mountedRoot: View?
            var samples: [(UInt64, UInt64, UInt64)] = []
            samples.reserveCapacity(steps)
            checkpoint?(-1)
            for edit in edits {
                if checkpoint != nil { CountedItem.measurements = 0 }
                let start = DispatchTime.now().uptimeNanoseconds
                var ready = start
                var mutated = start
                if edit.action == 2 {
                    views.removeAll()
                } else {
                    if edit.action == 1 {
                        views = mount(specs, wrap: wrap, diagnostic: checkpoint != nil)
                        ready = DispatchTime.now().uptimeNanoseconds
                    }
                    mutate(views, specs: specs, edit: edit)
                    mutated = DispatchTime.now().uptimeNanoseconds
                    // NucleusUI solves and assigns frames in the same call.
                    views[0].layoutIfNeeded()
                }
                let done = DispatchTime.now().uptimeNanoseconds
                samples.append((ready - start, mutated - ready, done - mutated))
                checkpoint?(CountedItem.measurements)
                if verify {
                    if edit.action == 1 { mountedRoot = views[0] }
                    if edit.action == 2 { precondition(mountedRoot == nil) }
                    let attached = views.dropLast(edit.action == 4 ? 1 : 0)
                    if edit.action >= 3 {
                        precondition(
                            (views[0] as! FlexView).arrangedSubviews.count == attached.count - 1)
                    }
                    output += "\(attached.count)\n"
                    for view in attached {
                        let f = view.frame
                        output += "\(f.origin.x) \(f.origin.y) \(f.size.width) \(f.size.height)\n"
                    }
                }
            }
            precondition(views.isEmpty)
            checkpoint?(-2)
            if !verify && checkpoint == nil {
                output = samples.map { "\($0.0) \($0.1) \($0.2) 0\n" }.joined()
            }
        }
        try output.write(toFile: arguments[2], atomically: false, encoding: .utf8)
    }
}
