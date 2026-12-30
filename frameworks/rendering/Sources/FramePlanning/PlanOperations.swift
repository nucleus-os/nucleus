internal import RenderModel

/// The commands in drawing order. Build flat during emission and culling.
/// A retained list has bounded leaves, so a later version shares unchanged
/// ranges with its readers. Each branch bounds all its writes. A filter
/// always needs a visit because it can add reads lower in the stack.
package struct PlanOperations: RandomAccessCollection, Sendable {
    private static let capacity = 16
    /// An immutable leaf and the binding selected for this repair. Only
    /// the small leaf is borrowed. No copy of the command or the tree.
    struct Location: Sendable {
        let geometry: [PlanOp]
        let slot: Int
        let texture: PlanTextureHandle?

        var command: PlanOp {
            let op = geometry[slot]
            if case .textureQuad(var quad) = op {
                quad.texture = texture
                return .textureQuad(quad)
            }
            return op
        }
    }

    func locate(_ index: Int, in run: Run) -> Location? {
        // A flat stream already addresses the bound command directly.
        guard root != nil else { return nil }
        let slot = index - run.start
        let texture: PlanTextureHandle?
        if case .textureQuad(let quad) = run.geometry[slot] {
            texture = paint(quad.layerId)
        } else {
            texture = nil
        }
        return Location(geometry: run.geometry, slot: slot, texture: texture)
    }

    /// A leaf to examine back to front, or a disjoint branch to skip.
    struct Run: Sendable {
        var start: Int
        var geometry: [PlanOp] = []
        var selection: UInt32?

        func previous(before end: Int) -> Int? {
            guard !geometry.isEmpty else { return nil }
            guard let selection else { return end - 1 }
            // A stationary prefix can split a leaf.
            let width = UInt32.bitWidth
            let remaining = selection & (UInt32.max >> (width - (end - start)))
            return remaining == 0 ? nil : start + width - 1 - remaining.leadingZeroBitCount
        }
    }

    /// One bit per command. Project its footprint onto both axes so even
    /// repairs that cross every leaf can skip most of the command storage.
    /// Sharing a band only nominates a command for the exact visibility test.
    private struct Coverage: Sendable {
        static let bands = 64
        private var slots: [UInt32]

        private static func span(
            _ origin: Int32, _ size: Int32, in base: Int32, _ length: Int32
        ) -> ClosedRange<Int> {
            let first = Int64(origin) - Int64(base)
            let last = first + Int64(size) - 1
            let scale = Int64(bands)
            return Int(first * scale / Int64(length))...Int(last * scale / Int64(length))
        }

        init?(_ commands: [PlanOp], within bounds: RegionRect) {
            guard commands.count >= 4, commands.count <= UInt32.bitWidth else { return nil }
            slots = [UInt32](repeating: 0, count: 2 * Self.bands)
            for (offset, op) in commands.enumerated() {
                guard let area = op.footprint else { continue }
                guard area.intersection(bounds) == area else { return nil }
                let bit = UInt32(1) << offset
                for x in Self.span(area.x, area.width, in: bounds.x, bounds.width) {
                    slots[x] |= bit
                }
                for y in Self.span(area.y, area.height, in: bounds.y, bounds.height) {
                    slots[Self.bands + y] |= bit
                }
            }
        }

        func touching(_ rect: RegionRect, within bounds: RegionRect) -> UInt32 {
            guard let area = rect.intersection(bounds) else { return 0 }
            var horizontal = UInt32.max
            if area.width < bounds.width {
                horizontal = 0
                for x in Self.span(area.x, area.width, in: bounds.x, bounds.width) {
                    horizontal |= slots[x]
                }
            }
            guard horizontal != 0, area.height < bounds.height else { return horizontal }
            var vertical: UInt32 = 0
            for y in Self.span(area.y, area.height, in: bounds.y, bounds.height) {
                vertical |= slots[Self.bands + y]
            }
            return horizontal & vertical
        }
    }

    static func coverageBytes(appearances: Int) -> Int {
        let leaves = (appearances + capacity - 1) / capacity
        return leaves * 2 * Coverage.bands * MemoryLayout<UInt32>.stride
    }
    /// A placement in the retained order and its new slice of commands.
    struct Edit {
        let owner: Int
        let source: Range<Int>
    }
    private struct Page: Sendable {
        var geometry: [PlanOp] = []
        var coverage: Coverage?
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
                geometry = commands.map { $0.unbound }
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
            count = geometry.count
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
            for op in geometry {
                if let area = op.footprint { bounds = bounds?.union(area) ?? area }
                if case .backdrop = op { filter = true }
                enabledBackdrop = enabledBackdrop || op.enabledBackdrop
                opaque = opaque && op.preservesOpacity
            }
            coverage = nil
            if children.isEmpty, !filter, let bounds {
                coverage = Coverage(geometry, within: bounds)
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

        /// Return whether geometry changed in this subtree. A change of
        /// paint alone cannot affect bounds or opacity.
        mutating func replace(
            _ edits: ArraySlice<Edit>, from patch: PlanOperations, start: Int,
            work: inout FramePlan.Work
        ) -> Bool {
            var geometryChanged = false
            if children.isEmpty {
                var end = count
                for edit in edits.reversed() {
                    while end > 0 && owners[end - 1] > edit.owner { end -= 1 }
                    var first = end
                    while first > 0 && owners[first - 1] == edit.owner { first -= 1 }
                    if end - first == edit.source.count {
                        for (offset, source) in edit.source.enumerated() {
                            let index = first + offset
                            let op = patch[source].unbound
                            if case .textureQuad(let old) = geometry[index],
                                case .textureQuad(let new) = op, old == new
                            {
                                continue
                            }
                            geometry[index] = op
                            geometryChanged = true
                        }
                    } else {
                        geometry.removeSubrange(first..<end)
                        for (offset, source) in edit.source.enumerated() {
                            geometry.insert(patch[source].unbound, at: first + offset)
                        }
                        geometryChanged = true
                        owners.replaceSubrange(
                            first..<end, with: repeatElement(edit.owner, count: edit.source.count))
                    }
                    end = first
                }
                let slots = Swift.max(count, geometry.count)
                if geometryChanged { work.copied += slots }
            } else {
                var rest = edits
                while let first = rest.first {
                    let child = (first.owner - start) / stride
                    let base = start + child * stride
                    let group = rest.prefix { $0.owner < base + stride }
                    if children[child].replace(group, from: patch, start: base, work: &work) {
                        geometryChanged = true
                    }
                    rest = rest.dropFirst(group.count)
                }
            }
            if geometryChanged { measure() }
            return geometryChanged
        }

        func run(
            at index: Int, start: Int, touching pixels: Region?,
            pending: [(source: Int, reads: RegionRect)]
        ) -> Run {
            if let pixels, let coverage, let bounds {
                // Only filters add reads during the walk, and a leaf with
                // a filter never has an index. Include reads already queued
                // even if they only take effect partway through this leaf.
                var selection: UInt32 = 0
                for rect in pixels.rectangles {
                    selection |= coverage.touching(rect, within: bounds)
                }
                for read in pending {
                    selection |= coverage.touching(read.reads, within: bounds)
                }
                return Run(start: start, geometry: geometry, selection: selection)
            }
            if let pixels, !filter, let bounds,
                !pixels.rectangles.contains(where: { $0.intersection(bounds) != nil }),
                !pending.contains(where: { $0.reads.intersection(bounds) != nil })
            {
                return Run(start: start)
            }
            guard !children.isEmpty else {
                return Run(start: start, geometry: geometry)
            }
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
    /// A retained list borrows just the immutable handle index. No
    /// command leaf owns bindings, and no plan extends a scene lease.
    var bindings = ContentBindings()

    func paint(_ id: UInt64) -> PlanTextureHandle {
        guard case .paint(let handle) = bindings[id] else {
            preconditionFailure("Retained command lost its paint")
        }
        return .fromRaw(handle.raw)
    }

    func bound(_ op: PlanOp) -> PlanOp {
        if root != nil, case .textureQuad(var quad) = op {
            quad.texture = paint(quad.layerId)
            return .textureQuad(quad)
        }
        return op
    }
    package private(set) var endIndex = 0
    package var startIndex: Int { 0 }
    package var hasBackdrop: Bool {
        root?.enabledBackdrop ?? flat.contains(where: \.enabledBackdrop)
    }
    package var preservesOpacity: Bool { root?.opaque ?? flat.allSatisfy(\.preservesOpacity) }
    package subscript(position: Int) -> PlanOp {
        guard let leaf = root?.leaf(at: position) else { return flat[position] }
        return bound(leaf.page.geometry[leaf.offset])
    }

    func owner(at position: Int) -> Int? {
        guard let leaf = root?.leaf(at: position) else { return nil }
        return leaf.page.owners[leaf.offset]
    }

    func range(of owner: Int) -> Range<Int> { root!.range(of: owner) }

    func paintOfOwner(_ owner: Int) -> PlanTextureHandle? {
        for index in range(of: owner) {
            if case .textureQuad(let quad) = self[index] { return quad.texture }
        }
        return nil
    }

    func visitPaints(_ visit: (TextureQuad, PlanTextureHandle) -> Void) {
        func walk(_ page: Page) {
            for command in page.geometry {
                if case .textureQuad(let quad) = command {
                    visit(quad, paint(quad.layerId))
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

    mutating func replace(_ edits: [Edit], from patch: PlanOperations, work: inout FramePlan.Work) {
        guard !edits.isEmpty else { return }
        let ordered = edits.sorted { $0.owner < $1.owner }
        _ = root!.replace(ordered[...], from: patch, start: 0, work: &work)
        endIndex = root!.count
    }

    func run(
        endingAt end: Int, touching pixels: Region?,
        pending: [(source: Int, reads: RegionRect)]
    ) -> Run {
        root?.run(at: end - 1, start: 0, touching: pixels, pending: pending)
            ?? Run(start: 0, geometry: flat)
    }
}

extension PlanOp {
    fileprivate var unbound: PlanOp {
        guard case .textureQuad(var quad) = self else { return self }
        quad.texture = nil
        return .textureQuad(quad)
    }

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
