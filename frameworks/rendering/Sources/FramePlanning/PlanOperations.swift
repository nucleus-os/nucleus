internal import RenderModel

/// The commands in drawing order. Build flat during emission and culling.
/// A retained list has bounded leaves, so a later version shares unchanged
/// ranges with its readers. Each branch bounds all its writes. A filter
/// always needs a visit because it can add reads lower in the stack.
package struct PlanOperations: RandomAccessCollection, Sendable {
    private static let capacity = 16
    /// A leaf to examine back to front, or a disjoint branch to skip.
    struct Run {
        var start: Int
        var commands: [PlanOp]
    }
    /// A slot in the retained order and the command that replaces it.
    struct Edit {
        let slot: Int
        let source: Int
    }
    private struct Page: Sendable {
        var commands: [PlanOp] = []
        var children: [Page] = []
        var stride = 0
        var bounds: RegionRect?
        var filter = false
        var enabledBackdrop = false
        var opaque = true

        init(_ commands: ArraySlice<PlanOp>) {
            if commands.count <= capacity {
                self.commands = Array(commands)
            } else {
                stride = capacity
                while stride * capacity < commands.count { stride *= capacity }
                var remaining = commands
                while !remaining.isEmpty {
                    children.append(Page(remaining.prefix(stride)))
                    remaining = remaining.dropFirst(stride)
                }
            }
            measure()
        }

        mutating func measure() {
            bounds = nil
            filter = false
            enabledBackdrop = false
            opaque = true
            for child in children {
                if let area = child.bounds { bounds = bounds?.union(area) ?? area }
                filter = filter || child.filter
                enabledBackdrop = enabledBackdrop || child.enabledBackdrop
                opaque = opaque && child.opaque
            }
            for op in commands {
                if let area = op.footprint { bounds = bounds?.union(area) ?? area }
                if case .backdrop = op { filter = true }
                enabledBackdrop = enabledBackdrop || op.enabledBackdrop
                opaque = opaque && op.preservesOpacity
            }
        }

        subscript(index: Int) -> PlanOp {
            if children.isEmpty { return commands[index] }
            return children[index / stride][index % stride]
        }

        /// Consume the ordered edits in this subtree. Copy and measure each
        /// affected leaf once, then recompute this branch from its children.
        mutating func replace(
            _ edits: ArraySlice<Edit>, from patch: PlanOperations, start: Int, copied: inout Int
        ) {
            if children.isEmpty {
                copied += commands.count
                for edit in edits { commands[edit.slot - start] = patch[edit.source] }
            } else {
                var rest = edits
                while let first = rest.first {
                    let child = (first.slot - start) / stride
                    let base = start + child * stride
                    let group = rest.prefix { $0.slot < base + stride }
                    children[child].replace(group, from: patch, start: base, copied: &copied)
                    rest = rest.dropFirst(group.count)
                }
            }
            measure()
        }

        func run(
            at index: Int, start: Int, touching pixels: Region?,
            pending: [(source: Int, reads: RegionRect)]
        ) -> Run {
            if let pixels, !filter, let bounds,
                !pixels.rectangles.contains(where: { $0.intersection(bounds) != nil }),
                !pending.contains(where: { $0.reads.intersection(bounds) != nil })
            {
                return Run(start: start, commands: [])
            }
            guard !children.isEmpty else { return Run(start: start, commands: commands) }
            let child = index / stride
            return children[child].run(
                at: index % stride, start: start + child * stride,
                touching: pixels, pending: pending)
        }
    }

    private var flat: [PlanOp] = []
    private var root: Page?
    package private(set) var endIndex = 0
    package var startIndex: Int { 0 }
    package var hasBackdrop: Bool {
        root?.enabledBackdrop ?? flat.contains(where: \.enabledBackdrop)
    }
    package var preservesOpacity: Bool { root?.opaque ?? flat.allSatisfy(\.preservesOpacity) }
    package subscript(position: Int) -> PlanOp { root?[position] ?? flat[position] }

    init() {}
    init(_ commands: [PlanOp]) {
        flat = commands
        endIndex = commands.count
    }

    mutating func append(_ op: PlanOp) {
        precondition(root == nil)
        flat.append(op)
        endIndex += 1
    }

    mutating func indexForRepair() -> Int {
        guard count > Self.capacity, root == nil else { return 0 }
        root = Page(flat[...])
        flat = []
        return count
    }

    mutating func replace(_ edits: [Edit], from patch: PlanOperations, copied: inout Int) {
        guard !edits.isEmpty else { return }
        if root != nil {
            // Changed subtrees can be lowered in any order.
            let ordered = edits.sorted { $0.slot < $1.slot }
            root!.replace(ordered[...], from: patch, start: 0, copied: &copied)
        } else {
            copied += flat.count
            for edit in edits { flat[edit.slot] = patch[edit.source] }
        }
    }

    func run(
        endingAt end: Int, touching pixels: Region?,
        pending: [(source: Int, reads: RegionRect)]
    ) -> Run {
        root?.run(at: end - 1, start: 0, touching: pixels, pending: pending)
            ?? Run(start: 0, commands: flat)
    }
}

extension PlanOp {
    fileprivate var enabledBackdrop: Bool {
        if case .backdrop(let spec) = self { spec.enabled } else { false }
    }

    fileprivate var preservesOpacity: Bool {
        switch self {
        case .textureQuad(let quad): quad.blendMode == .srcOver
        case .fillQuad(let quad): quad.blendMode == .srcOver || quad.color.3 == 1
        case .visualStyle, .shadowQuad: true
        case .backdrop: false
        }
    }
}
