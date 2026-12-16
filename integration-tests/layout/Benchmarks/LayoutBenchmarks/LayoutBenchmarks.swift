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

    private static func observer() -> Checkpoint {
        #if os(Linux)
        let handle: UnsafeMutableRawPointer? = nil
        #else
        let handle = unsafe UnsafeMutableRawPointer(bitPattern: -2)
        #endif
        // Collider loads memory.c for the diagnostic process lifetime. The
        // checkpoint takes one signed 64-bit argument with the C calling convention.
        let symbol = unsafe dlsym(handle, "layout_checkpoint")!
        return unsafe unsafeBitCast(symbol, to: Checkpoint.self)
    }

    enum Kind: Int {
        case item, row, column, measured, flexible, grid, cell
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
        override var intrinsicContentSize: Size { metrics }
    }

    @MainActor
    private final class CountedItem: Item, ~Sendable {
        isolated deinit {}
        static var measurements: Int64 = 0
        override var intrinsicContentSize: Size {
            Self.measurements += 1
            return metrics
        }
    }

    @MainActor
    private static func mount(_ specs: [Spec], wrap: Bool, diagnostic: Bool) -> [View] {
        var views: [View] = []
        views.reserveCapacity(specs.count)
        for (index, spec) in specs.enumerated() {
            let view: View
            switch spec.kind {
            case .item, .measured, .cell:
                let leaf = diagnostic && spec.kind == .measured ? CountedItem() : Item()
                leaf.metrics = spec.size
                view = leaf
            case .grid:
                let grid = GridView(columns: [.content(), .flexible(), .flexible()])
                grid.columnGap = 8
                view = grid
            case .row, .column, .flexible:
                let container = FlexView()
                container.direction = spec.kind == .column ? .column : .row
                container.wrap = wrap ? .wrap : .noWrap
                container.itemAlignment = .leading
                view = container
            }
            if spec.kind == .flexible {
                view.growFactor = 1
                view.layoutBasis = 0
            } else if spec.kind != .measured {
                view.layoutBasis =
                    specs[spec.parent].kind == .column ? spec.size.height : spec.size.width
            }
            view.shrinkFactor = 0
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
                if spec.kind == .measured {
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
        let checkpoint = arguments[3] == "memory" ? observer() : nil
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
