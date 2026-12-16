import Foundation
import Layers
import NucleusGeometry
import NucleusUI

@main
enum LayoutBenchmarks {
    enum Kind: Int {
        case item, row, column, measured, flexible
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
    private final class Item: View, ~Sendable {
        isolated deinit {}
        var metrics = Size.zero
        override var intrinsicContentSize: Size { metrics }
    }

    @MainActor
    private static func mount(_ specs: [Spec], wrap: Bool) -> [View] {
        var views: [View] = []
        views.reserveCapacity(specs.count)
        for (index, spec) in specs.enumerated() {
            let view: View
            switch spec.kind {
            case .item, .measured:
                let leaf = Item()
                leaf.metrics = spec.size
                view = leaf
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
            if index > 0 {
                (views[spec.parent] as! FlexView).addArrangedSubview(view)
            }
            views.append(view)
        }
        return views
    }

    @MainActor
    private static func arrange(_ views: [View], specs: [Spec], edit: Edit) {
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
        root.layoutIfNeeded()
    }

    @MainActor
    static func main() throws {
        let arguments = CommandLine.arguments
        let verify = arguments[3] == "verify"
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
            var samples: [(UInt64, UInt64)] = []
            samples.reserveCapacity(steps)
            for edit in edits {
                let start = DispatchTime.now().uptimeNanoseconds
                var ready = start
                if edit.action == 2 {
                    views.removeAll()
                } else {
                    if edit.action == 1 {
                        views = mount(specs, wrap: wrap)
                        ready = DispatchTime.now().uptimeNanoseconds
                    }
                    // FlexView solves and assigns frames in the same call.
                    arrange(views, specs: specs, edit: edit)
                }
                let done = DispatchTime.now().uptimeNanoseconds
                samples.append((ready - start, done - ready))
                if verify {
                    if edit.action == 1 { mountedRoot = views[0] }
                    if edit.action == 2 { precondition(mountedRoot == nil) }
                    output += "\(views.count)\n"
                    for view in views {
                        let f = view.frame
                        output += "\(f.origin.x) \(f.origin.y) \(f.size.width) \(f.size.height)\n"
                    }
                }
            }
            precondition(views.isEmpty)
            if !verify { output = samples.map { "\($0.0) \($0.1) 0\n" }.joined() }
        }
        try output.write(toFile: arguments[2], atomically: false, encoding: .utf8)
    }
}
