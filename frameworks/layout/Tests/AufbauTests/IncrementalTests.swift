import Aufbau
import Testing

// Keep stable integer identities outside both trees. Rebuild a separate
// tree after each edit, so no cache or handle can leak into the oracle.
@Test(arguments: [UInt64(7), 37, 541])
func mixedTreesMatchFreshGeometryAndChangedIdentities(seed: UInt64) throws {
    var random = seed
    func next(_ bound: Int) -> Int {
        random = random &* 6364136223846793005 &+ 1442695040888963407
        return Int(random >> 32) % bound
    }
    let tree = LayoutTree()
    var styles = Array(repeating: LayoutStyle(), count: 19)
    styles[0].grid = LayoutGrid(columns: [.fraction(2), .fraction(1)])
    styles[0].columnGap = 3
    styles[1].flow = .row
    styles[1].wrap = .wrap
    styles[2].grid = LayoutGrid(columns: [.auto, .fraction(1)])
    var order = [[1, 2], Array(3..<11), Array(11..<19)]
    func create(_ tree: LayoutTree, _ id: Int) -> LayoutNode {
        tree.create(style: styles[id]) { proposal in
            let width = proposal.width.constrain(Double(10 + id * 3))
            let height = proposal.height.constrain(width < 36 ? 24 : 12)
            return LayoutMetrics(
                size: LayoutSize(width: width, height: height),
                firstBaseline: 8, lastBaseline: height - 3)
        }
    }
    func mount(_ target: LayoutTree) throws -> [Int: LayoutNode] {
        var nodes = [0: create(target, 0)]
        for parent in order.indices {
            for id in order[parent] {
                nodes[id] = create(target, id)
                try target.insert(nodes[id]!, into: nodes[parent]!)
            }
        }
        return nodes
    }
    var nodes = try mount(tree)
    var previous: [Int: LayoutResult] = [:]
    var offer = LayoutProposal(width: LayoutAxis(definite: 160))
    for step in 0..<160 {
        let id = 3 + next(styles.count - 3)
        let parent = 1 + next(2)
        let action = next(7)
        if let node = nodes[id] {
            switch action {
            case 0, 1:
                for index in 1...2 { order[index].removeAll { $0 == id } }
                let position = next(order[parent].count + 1)
                order[parent].insert(id, at: position)
                try tree.insert(node, into: nodes[parent]!, at: position)
            case 2:
                for index in 1...2 { order[index].removeAll { $0 == id } }
                try tree.remove(node)
                nodes[id] = nil
            case 3:
                offer.width = LayoutAxis(definite: Double(80 + next(200)))
                offer.direction = next(2) == 0 ? .leftToRight : .rightToLeft
            default:
                var style = LayoutStyle()
                if action != 4 {
                    style.width = .percent(Double(next(5)) / 4)
                    style.padding = LayoutInsets(top: Double(next(6)))
                    style.gridColumn = LayoutPlacement(span: 1 + next(2))
                    style.visibility = [.visible, .excluded, .hidden][next(3)]
                    style.position = [.relative, .absolute][next(2)]
                    style.offsets.right = .points(Double(next(20)))
                }
                styles[id] = style
                try tree.setStyle(style, for: node)
            }
        } else {
            let node = create(tree, id)
            nodes[id] = node
            order[parent].append(id)
            try tree.insert(node, into: nodes[parent]!)
        }
        if step % 13 == 0 { tree.evictCaches() }
        if step % 7 == 0 { _ = try tree.measure(nodes[0]!) }
        let changed = try tree.layout(nodes[0]!, proposal: offer)
        let fresh = LayoutTree()
        let reference = try mount(fresh)
        try fresh.layout(reference[0]!, proposal: offer)
        var expected: [Int: LayoutResult] = [:]
        var delta: [LayoutNode] = []
        for id in nodes.keys.sorted() {
            let result = try fresh.result(of: reference[id]!)!
            expected[id] = result
            if previous[id] != result { delta.append(nodes[id]!) }
            let actual = try tree.result(of: nodes[id]!)
            #expect(actual == result, "step \(step), node \(id)")
            #expect(result.frame.x.isFinite && result.frame.y.isFinite)
        }
        #expect(Set(changed) == Set(delta) && changed.count == delta.count, "step \(step)")
        previous = expected
    }
}
