import Aufbau

func exercise() throws {
    let tree = LayoutTree()
    let root = tree.create(style: LayoutStyle(flow: .row, padding: LayoutInsets(left: 4), gap: 3))
    let label = tree.create()
    let trailing = tree.create { _ in
        LayoutMetrics(size: LayoutSize(width: 12, height: 14), firstBaseline: 9)
    }
    try tree.insert(trailing, into: root)
    try tree.insert(label, into: root, at: 0)
    let nodes = [root, label, trailing]
    for width in [20.0, 32.0] {
        try tree.setMeasure(
            { proposal in
                precondition(proposal.width.available == .unbounded)
                return LayoutMetrics(size: LayoutSize(width: width, height: 14), firstBaseline: 9)
            }, for: label)
        let metrics = try tree.measure(root)
        let changed = try tree.layout(root)
        precondition(changed.count == 3 && Set(changed) == Set(nodes))
        let clean = try tree.layout(root)
        precondition(clean.isEmpty)
        let results = try nodes.map { try tree.result(of: $0)! }
        precondition(metrics.size == LayoutSize(width: width + 19, height: 14))
        precondition(results[0].frame.size == metrics.size && results[0].firstBaseline == 9)
        precondition(results[1].frame.x == 4 && results[2].frame.x == width + 7)
        for result in results {
            print(
                result.frame.x, result.frame.y, result.frame.size.width, result.frame.size.height,
                result.firstBaseline!)
        }
    }
}

try exercise()
