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
    /// A placement in the retained order and its new slice of commands.
    struct Edit {
        let owner: Int
        let source: Range<Int>
    }
    private struct Page: Sendable {
        var commands: [PlanOp] = []
        var owners: [Int] = []
        var children: [Page] = []
        var count = 0
        var stride = 0
        var bounds: RegionRect?
        var filter = false
        var enabledBackdrop = false
        var opaque = true

        // Divide by appearance, including those with no visible pixels.
        // Crossing a clip changes a leaf's length, never its siblings' keys.
        init(_ commands: ArraySlice<PlanOp>, _ owners: ArraySlice<Int?>, span: Range<Int>) {
            if span.count <= capacity {
                self.commands = Array(commands)
                self.owners = owners.map { $0! }
            } else {
                stride = capacity
                while stride * capacity < span.count { stride *= capacity }
                var cursor = owners.startIndex
                for start in Swift.stride(from: span.lowerBound, to: span.upperBound, by: stride) {
                    let end = Swift.min(start + stride, span.upperBound)
                    let first = cursor
                    while cursor < owners.endIndex && owners[cursor]! < end { cursor += 1 }
                    children.append(
                        Page(commands[first..<cursor], owners[first..<cursor], span: start..<end))
                }
            }
            measure()
        }

        mutating func measure() {
            count = commands.count
            bounds = nil
            filter = false
            enabledBackdrop = false
            opaque = true
            for child in children {
                count += child.count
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

        func leaf(at index: Int) -> (page: Page, offset: Int) {
            if children.isEmpty { return (self, index) }
            var offset = index
            for child in children {
                if offset < child.count { return child.leaf(at: offset) }
                offset -= child.count
            }
            preconditionFailure("No command at index")
        }

        func range(of owner: Int, start: Int = 0, base: Int = 0) -> Range<Int> {
            if children.isEmpty {
                let first = owners.firstIndex { $0 >= owner } ?? owners.count
                var end = first
                while end < owners.count && owners[end] == owner { end += 1 }
                return (base + first)..<(base + end)
            }
            let child = (owner - start) / stride
            let offset = children[..<child].reduce(base) { $0 + $1.count }
            return children[child].range(of: owner, start: start + child * stride, base: offset)
        }

        /// Consume the ordered edits in this subtree. Copy and measure each
        /// affected leaf once, then recompute this branch from its children.
        mutating func replace(
            _ edits: ArraySlice<Edit>, from patch: PlanOperations, start: Int, copied: inout Int
        ) {
            if children.isEmpty {
                let before = commands.count
                var end = before
                for edit in edits.reversed() {
                    while end > 0 && owners[end - 1] > edit.owner { end -= 1 }
                    var first = end
                    while first > 0 && owners[first - 1] == edit.owner { first -= 1 }
                    if end - first == edit.source.count {
                        for (offset, source) in edit.source.enumerated() {
                            commands[first + offset] = patch[source]
                        }
                    } else {
                        commands.replaceSubrange(first..<end, with: patch[edit.source])
                        owners.replaceSubrange(
                            first..<end, with: repeatElement(edit.owner, count: edit.source.count))
                    }
                    end = first
                }
                copied += Swift.max(before, commands.count)
            } else {
                var rest = edits
                while let first = rest.first {
                    let child = (first.owner - start) / stride
                    let base = start + child * stride
                    let group = rest.prefix { $0.owner < base + stride }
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
            var offset = index
            for child in children {
                if offset < child.count {
                    return child.run(
                        at: offset, start: start + index - offset, touching: pixels,
                        pending: pending)
                }
                offset -= child.count
            }
            preconditionFailure("No command at index")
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
    package subscript(position: Int) -> PlanOp {
        guard let leaf = root?.leaf(at: position) else { return flat[position] }
        return leaf.page.commands[leaf.offset]
    }

    func owner(at position: Int) -> Int? {
        guard let leaf = root?.leaf(at: position) else { return nil }
        return leaf.page.owners[leaf.offset]
    }

    func range(of owner: Int) -> Range<Int> { root!.range(of: owner) }

    func visitPaints(_ visit: (TextureQuad, PlanTextureHandle) -> Void) {
        func walk(_ page: Page) {
            for command in page.commands {
                if case .textureQuad(let quad) = command, let handle = quad.texture {
                    visit(quad, handle)
                }
            }
            for child in page.children { walk(child) }
        }
        walk(root!)
    }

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

    mutating func indexForRepair(owners: [Int?], appearances: Int) -> Int {
        root = Page(flat[...], owners[...], span: 0..<appearances)
        flat = []
        return count
    }

    mutating func replace(_ edits: [Edit], from patch: PlanOperations, copied: inout Int) {
        guard !edits.isEmpty else { return }
        let ordered = edits.sorted { $0.owner < $1.owner }
        root!.replace(ordered[...], from: patch, start: 0, copied: &copied)
        endIndex = root!.count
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
