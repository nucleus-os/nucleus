import Aufbau
import Testing

@Test func compareEditsWithColdLayoutAndExactDiffs() throws {
    let tree = LayoutTree()
    let root = tree.create(style: LayoutStyle(flow: .row, gap: 3))
    let left = tree.create()
    let right = tree.create()
    let label = tree.create { _ in
        LayoutMetrics(size: LayoutSize(width: 34, height: 15), firstBaseline: 10)
    }
    let fixed = LayoutStyle(width: .points(40), height: .points(20))
    let a = tree.create(style: fixed)
    let b = tree.create(style: fixed)
    let nodes = [root, left, right, label, a, b]
    try tree.insert(left, into: root)
    try tree.insert(right, into: root)
    try tree.insert(label, into: left)
    try tree.insert(a, into: left)
    try tree.insert(b, into: right)
    var previous = [LayoutNode: LayoutResult]()
    func check(_ proposal: LayoutProposal = .init()) throws {
        let changes = try tree.layout(root, proposal: proposal)
        let actual = try nodes.map { try tree.result(of: $0) }
        tree.evictCaches()
        let corrections = try tree.layout(root, proposal: proposal)
        #expect(corrections.isEmpty)
        let cold = try nodes.map { try tree.result(of: $0) }
        #expect(actual == cold)
        let expected = try nodes.filter { try tree.result(of: $0) != previous[$0] }
        #expect(Set(changes) == Set(expected))
        #expect(changes.count == expected.count)
        for node in nodes { previous[node] = try tree.result(of: node) }
    }

    try check()
    try check()
    try tree.insert(label, into: right, at: 0)
    try check()
    #expect(try tree.result(of: left)?.frame.size.height == 20)
    #expect(try tree.result(of: right)?.frame.size.height == 35)
    try tree.insert(label, into: right)
    try check()
    #expect(try tree.children(of: right) == [b, label])
    try tree.setStyle(LayoutStyle(width: .points(66), height: .points(13)), for: a)
    try check()
    try tree.setMeasure({ _ in LayoutMetrics(size: LayoutSize(width: 77, height: 24)) }, for: label)
    try check()
    try check(LayoutProposal(width: LayoutAxis(definite: 50), direction: .rightToLeft))
    for width in 0..<128 {
        try check(LayoutProposal(width: LayoutAxis(available: .limited(Double(width)))))
    }
}

@Test func reinsertingAtTheSamePositionPreservesCachedLayout() throws {
    let tree = LayoutTree()
    let root = tree.create()
    let first = tree.create()
    let last = tree.create()
    try tree.insert(first, into: root)
    try tree.insert(last, into: root)
    try tree.layout(root)
    try tree.insert(first, into: root, at: 0)
    try tree.insert(last, into: root)
    #expect(try tree.children(of: root) == [first, last])
    #expect(try tree.layout(root).isEmpty)
}

@Test func insetsOverflowAndBaselinesCanChangeIndependentlyOfFrames() throws {
    let tree = LayoutTree()
    var style = LayoutStyle(flow: .row, width: .points(30), height: .points(20))
    let root = tree.create(style: style)
    let group = tree.create(style: style)
    let leaf = tree.create { _ in
        LayoutMetrics(size: LayoutSize(width: 50, height: 20), firstBaseline: 8)
    }
    try tree.insert(group, into: root)
    try tree.insert(leaf, into: group)
    try tree.layout(root)
    let frame = try tree.result(of: root)?.frame
    #expect(try tree.result(of: root)?.overflow.right == 20)
    style.padding = LayoutInsets(right: 2)
    try tree.setStyle(style, for: group)
    #expect(try tree.layout(root) == [group])
    try tree.setMeasure(
        { _ in LayoutMetrics(size: LayoutSize(width: 50, height: 20), firstBaseline: 12) },
        for: leaf)
    #expect(try Set(tree.layout(root)) == [root, group, leaf])
    #expect(try tree.result(of: root)?.firstBaseline == 12)
    try tree.setMeasure(
        { _ in LayoutMetrics(size: LayoutSize(width: 60, height: 20), firstBaseline: 12) },
        for: leaf)
    #expect(try Set(tree.layout(root)) == [root, group, leaf])
    #expect(try tree.result(of: root)?.overflow.right == 30)
    #expect(try tree.result(of: root)?.frame == frame)
    try tree.layout(root, proposal: LayoutProposal(direction: .rightToLeft))
    #expect(try tree.result(of: root)?.overflow.left == 32)
    #expect(try tree.result(of: root)?.overflow.right == 0)
}

@Test func badEditsAreAtomicAndRemovedHandlesStayInvalid() throws {
    let tree = LayoutTree()
    let root = tree.create(style: LayoutStyle(padding: LayoutInsets(top: 3)))
    let child = tree.create()
    let grandchild = tree.create()
    try tree.insert(child, into: root)
    try tree.insert(grandchild, into: child)
    #expect(throws: LayoutTreeError.cycle) { try tree.insert(root, into: grandchild) }
    #expect(throws: LayoutTreeError.cycle) { try tree.insert(child, into: child) }
    #expect(throws: LayoutTreeError.invalidIndex) { try tree.insert(child, into: root, at: 1) }
    #expect(throws: LayoutTreeError.invalidNode) {
        try tree.insert(LayoutTree().create(), into: root)
    }
    #expect(throws: LayoutTreeError.notRoot) { try tree.layout(child) }
    #expect(try tree.children(of: root) == [child])
    #expect(try tree.layout(root).count == 3)
    #expect(try tree.result(of: child)?.frame.y == 3)
    try tree.detach(child)
    #expect(try tree.layout(child) == [child])
    #expect(try tree.result(of: child)?.frame.y == 0)
    try tree.remove(child)
    let replacement = tree.create()
    #expect(replacement != child)
    #expect(throws: LayoutTreeError.invalidNode) { try tree.result(of: grandchild) }
    #expect(throws: LayoutTreeError.invalidNode) { try tree.remove(child) }
    #expect(try tree.measure(replacement).size == LayoutSize())
}

@Test func reusedStoragePreservesSnapshotsAndRejectsRemovedHandles() throws {
    let tree = LayoutTree()
    let root = tree.create()
    let original = tree.create()
    let sibling = tree.create()
    try tree.insert(original, into: root)
    try tree.insert(sibling, into: root)
    let snapshot = try tree.children(of: root)
    try tree.layout(root)
    try tree.remove(original)
    tree.evictCaches()
    let replacement = tree.create()
    try tree.insert(replacement, into: root)
    #expect(try tree.layout(root) == [replacement])
    #expect(try tree.children(of: root) == [sibling, replacement])
    #expect(snapshot == [original, sibling])
    #expect(throws: LayoutTreeError.invalidNode) { try tree.detach(original) }
    try tree.remove(root)
    let nextRoot = tree.create()
    #expect(throws: LayoutTreeError.invalidNode) { try tree.insert(root, into: nextRoot) }
    #expect(try tree.layout(nextRoot) == [nextRoot])
}

@Test func deepTreesSolveInvalidateAndRemoveWithoutRecursion() throws {
    let tree = LayoutTree()
    let root = tree.create()
    var tail = root
    for _ in 0..<8192 {
        let node = tree.create()
        try tree.insert(node, into: tail)
        tail = node
    }
    #expect(try tree.layout(root).count == 8193)
    try tree.setMeasure({ _ in LayoutMetrics(size: LayoutSize(width: 17, height: 16)) }, for: tail)
    #expect(try tree.layout(root).count == 8193)
    #expect(try tree.result(of: root)?.frame.size.width == 17)
    #expect(try tree.layout(root).isEmpty)
    try tree.remove(root)
    #expect(throws: LayoutTreeError.invalidNode) { try tree.result(of: tail) }
}
