import Aufbau
import AufbauCore

let style = AufbauCore.LayoutStyle(width: .points(12), height: .points(16))
let tree = Aufbau.LayoutTree()
let node = tree.create(style: style)
let metrics: AufbauCore.LayoutMetrics = try tree.measure(node)
precondition(metrics.size == LayoutSize(width: 12, height: 16))
