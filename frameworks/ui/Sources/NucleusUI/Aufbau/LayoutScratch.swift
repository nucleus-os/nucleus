// One contiguous buffer for all depths. A suspended frame remembers
// only an index. Growth may move every element during a child solve.
struct ScratchRange<Element>: ~Copyable {
    private var storage = UniqueArray<Element>()
    private var base = 0

    var count: Int { storage.count - base }
    var indices: Range<Int> { 0..<count }
    var bytes: Int { storage.capacity * MemoryLayout<Element>.stride }

    mutating func push() -> Int {
        let previous = base
        base = storage.count
        return previous
    }

    mutating func pop(_ previous: Int) {
        storage.removeLast(count)
        base = previous
    }

    mutating func reserveCapacity(_ count: Int) {
        let needed = base + count
        if needed > storage.capacity {
            storage.reserveCapacity(max(needed, storage.capacity * 2))
        }
    }

    mutating func append(_ value: consuming Element) {
        storage.append(value)
    }

    subscript(index: Int) -> Element {
        _read {
            assert(index >= 0)
            yield storage[base + index]
        }
        _modify {
            assert(index >= 0)
            yield &storage[base + index]
        }
    }
}

struct SizingFrame {
    let node: View
    let intent: SizingIntent
    let style: LayoutRules
    let key: LayoutProposal
    let inner: LayoutProposal
    let parentItems: Int
    let parentLines: Int
    var mainSize = 0.0
    var crossSize = 0.0
    var fixedLine = false
    var wrapping = false
    var independent = true
    var dense = true
    var canResize = false
    var assigned: AssignedLine?
    var phase = 0
    var cursor = 0
}

// A sparse traversal of affected containers. Siblings form a contiguous
// range, so a parent can resume after each child without native recursion.
struct LayoutBranch {
    let node: View
    let parent: Int
    let ordinal: Int
    let first: Int
    var children = 0..<0
    var redistribute = false
    var overflowChanged = false
    var plans: Range<Int>?
    var refit: LineRefit?
}

// Indices into this pass are only propagated from a finished child
// to its parent. No attachment keeps a reference into the buffer.
struct LayoutPass: ~Copyable {
    var plans = UniqueArray<ChildPlan>()
    var bytes: Int { plans.capacity * MemoryLayout<ChildPlan>.stride }

    mutating func reserve(_ count: Int) {
        let end = plans.count + count
        if end > plans.capacity { plans.reserveCapacity(max(end, plans.capacity * 2)) }
    }
}

struct SizingScratch: ~Copyable {
    var frames = UniqueArray<SizingFrame>()
    var items = ScratchRange<Item>()
    var lines = ScratchRange<FlexLine>()
    var grids = UniqueArray<GridMark>()
    var columns = Tracks()
    var rows = Tracks()
    var rowBaselines = ScratchRange<Baselines>()
    var occupancy = UniqueArray<UInt64>()

    var frame: SizingFrame {
        _read { yield frames[frames.count - 1] }
        _modify { yield &frames[frames.count - 1] }
    }

    var style: LayoutRules { frame.style }
    var inner: LayoutProposal { frame.inner }
    var bufferBytes: Int {
        frames.capacity * MemoryLayout<SizingFrame>.stride + items.bytes + lines.bytes
            + grids.capacity * MemoryLayout<GridMark>.stride + columns.bytes + rows.bytes
            + rowBaselines.bytes + occupancy.capacity * MemoryLayout<UInt64>.stride
    }
}

struct PlacementScratch: ~Copyable {
    var frames = UniqueArray<Placement>()
    var nodes = UniqueArray<View>()
    var bufferBytes: Int {
        frames.capacity * MemoryLayout<Placement>.stride + nodes.capacity
            * MemoryLayout<View>.stride
    }
}
