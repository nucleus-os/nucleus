import BenchmarkSupport
import Layers
import NucleusUI

@MainActor
func publicationBenchmarks() -> [BenchmarkWorkload] {
    [
        flatPublicationWorkload(nodeCount: 1_000),
        flatPublicationWorkload(nodeCount: 10_000),
        arrangedPublicationWorkload(),
        siblingTranslationWorkload(),
        viewLifetimeWorkload(),
        leafLineWorkload(),
        deepPublicationWorkload(nodeCount: 4_096),
    ]
}

@MainActor
private func siblingTranslationWorkload() -> BenchmarkWorkload {
    BenchmarkWorkload(
        category: "publication", name: "sibling-translations", inputSize: 256,
        seed: 0x5348_4946_54, budgets: [.exact("lines", 4)],
        body: {
            var phases = BenchmarkPhaseRecorder()
            let context = Application.makeInMemoryVisualContext()
            return try Application.withContext(context) {
                var checksum: UInt64 = 0
                for (name, count) in [("first", 256), ("bar", 48), ("window", 32), ("wrap", 256)] {
                    let publisher = ViewLayerPublisher(context: context)
                    let wraps = name == "wrap"
                    let root = View(flow: .row, alignment: .start, wrap: wraps ? .wrap : .noWrap)
                    root.frame = Rect(width: wraps ? 192 : 4096, height: 512)
                    let items = (0..<count).map { _ in View() }
                    for item in items {
                        item.layoutStyle.width = .points(12)
                        item.layoutStyle.height = .points(16)
                        item.layoutStyle.shrink = 0
                    }
                    let rotated = Array(items.dropFirst()) + [items[0]]
                    var reordered = items
                    reordered.insert(reordered.removeLast(), at: 4)
                    root.replaceArrangedSubviews(with: items)
                    _ = try publisher.publish(roots: [root])
                    @MainActor func edit(_ forward: Bool) {
                        switch name {
                        case "bar": root.replaceArrangedSubviews(with: forward ? reordered : items)
                        case "window": root.replaceArrangedSubviews(with: forward ? rotated : items)
                        case "wrap": root.frame.width = forward ? 180 : 192
                        default: items[0].layoutStyle.width = .points(forward ? 13.5 : 12)
                        }
                        root.layoutIfNeeded()
                    }
                    for mode in ["none", "sparse", "all"] {
                        phases.measure(name + "_" + mode) {
                            for step in 0..<128 {
                                edit(step.isMultiple(of: 2))
                                if mode == "none" { continue }
                                let stepSize = mode == "all" ? 1 : count / 4
                                for i in stride(from: 0, to: count, by: stepSize) {
                                    let frame = items[i].frame
                                    checksum.mix(frame.x.bitPattern)
                                    checksum.mix(frame.y.bitPattern)
                                }
                            }
                        }
                    }
                    _ = try publisher.publish(roots: [root])
                    try phases.measure(name + "_publish") {
                        for step in 0..<64 {
                            edit(step.isMultiple(of: 2))
                            _ = try publisher.publish(roots: [root])
                            for item in items {
                                guard publisher.visualLayer(for: item)?.frame == item.frame else {
                                    throw BenchmarkFailure.semantic("stale translated layer")
                                }
                            }
                        }
                    }
                    for (i, item) in items.enumerated() {
                        let columns = wraps ? 16 : count
                        guard item.frame.x == Double(i % columns * 12),
                            item.frame.y == Double(i / columns * 16)
                        else { throw BenchmarkFailure.semantic("stale reversed origin") }
                    }
                    try publisher.invalidate()
                }
                return BenchmarkSample(
                    metrics: ["lines": 4], semanticChecksum: checksum,
                    phaseNanoseconds: phases.phaseNanoseconds)
            }
        })
}

@MainActor
private func leafLineWorkload() -> BenchmarkWorkload {
    let counts = [1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 32, 63, 64, 65, 128]
    let repetitions = 256
    return BenchmarkWorkload(
        category: "publication", name: "leaf-lines", inputSize: UInt64(repetitions),
        seed: 0x4c49_4e45,
        budgets: [.exact("lines", UInt64(counts.count))],
        body: {
            var phases = BenchmarkPhaseRecorder()
            let context = Application.makeInMemoryVisualContext()
            return try Application.withContext(context) {
                var checksum: UInt64 = 0
                for count in counts {
                    let root = View(flow: .row, alignment: .start)
                    let width = Double(count * 24)
                    let bounds = Rect(width: width, height: 20)
                    let items = (0..<count).map { _ in View() }
                    for child in items {
                        child.layoutStyle = LayoutStyle(width: .points(16), height: .points(16))
                    }
                    root.replaceArrangedSubviews(with: items)
                    root.arrange(in: bounds)
                    for index in count == 1 ? [0] : [0, count - 1] {
                        let phase = index == 0 ? "first" : "last"
                        phases.measure("\(phase)_\(count)") {
                            for step in 0..<repetitions {
                                let w = step.isMultiple(of: 2) ? 20.0 : 16.0
                                items[index].layoutStyle.width = .points(w)
                                root.layoutIfNeeded()
                            }
                        }
                        guard items.last?.frame.x == Double(16 * (count - 1)) else {
                            throw BenchmarkFailure.semantic("stale fixed line")
                        }
                    }
                    for child in items {
                        child.layoutStyle.grow = 1
                        child.layoutStyle.shrink = 1
                    }
                    root.layoutIfNeeded()
                    phases.measure("resize_\(count)") {
                        for step in 0..<repetitions {
                            let w = step.isMultiple(of: 2) ? width / 2 : width
                            root.arrange(in: Rect(width: w, height: 20))
                        }
                    }
                    guard let last = items.last, last.frame.width == 24,
                        last.frame.x == Double(24 * (count - 1))
                    else { throw BenchmarkFailure.semantic("stale balanced line") }
                    checksum.mix(last.frame.x.bitPattern)
                }
                return BenchmarkSample(
                    metrics: ["lines": UInt64(counts.count)], semanticChecksum: checksum,
                    phaseNanoseconds: phases.phaseNanoseconds)
            }
        })
}

@MainActor
private func viewLifetimeWorkload() -> BenchmarkWorkload {
    let count = 512
    return BenchmarkWorkload(
        category: "publication",
        name: "view-lifetime-512",
        inputSize: UInt64(count),
        seed: 0x4c49_4645,
        budgets: [.exact("attached", UInt64(count)), .exact("surviving", 0)],
        body: {
            var phases = BenchmarkPhaseRecorder()
            let context = Application.makeInMemoryVisualContext()
            return try Application.withContext(context) {
                let row = View(flow: .row, alignment: .start)
                var items = phases.measure("empty_views") { (0..<count).map { _ in View() } }
                weak let first = items.first
                phases.measure("layout_style") {
                    for view in items {
                        view.layoutStyle.width = .points(4)
                    }
                }
                phases.measure("attach") { row.replaceArrangedSubviews(with: items) }
                let attached = row.arrangedSubviews.count
                phases.measure("arrange") {
                    row.arrange(in: Rect(width: 2048, height: 20))
                }
                phases.measure("detach") { row.replaceArrangedSubviews(with: []) }
                guard items.last?.frame.x == 2044 else {
                    throw BenchmarkFailure.semantic("detached view lost its frame")
                }
                phases.measure("release") { items.removeAll() }
                let surviving = first == nil ? 0 : 1
                let probes = (0..<count).map { _ in View() }
                phases.measure("interaction") {
                    for view in probes { view.contextMenuProvider = { Menu(items: []) } }
                }
                phases.measure("presentation") {
                    for view in probes { view.layerPresentation.creationOpacity = 0.5 }
                }
                phases.measure("style") {
                    for view in probes { view.cornerRadius = 4 }
                }
                phases.measure("palette") {
                    for view in probes { view.palette = .standard(for: .light) }
                }
                phases.measure("animation") {
                    for view in probes { view.animate(.opacity, from: 0, to: 1) }
                }
                phases.measure("reset") {
                    for view in probes {
                        view.contextMenuProvider = nil
                        view.layerPresentation = .default
                        view.style = .none
                        view.palette = nil
                        view.cancelOwnedAnimationHandles()
                    }
                }
                phases.measure("transform") {
                    for view in probes { view.transform = .translation(x: 1, y: 2) }
                }
                phases.measure("shadow") {
                    for view in probes { view.shadow = .init(opacity: 1) }
                }
                let source = DragSourceConfiguration(payloadProviders: ["text/plain": { [] }])
                let destination = DropDestinationConfiguration(
                    acceptedContentTypes: ["text/plain"],
                    proposal: { _ in nil },
                    perform: { _, _ in false })
                phases.measure("drag") {
                    for view in probes { view.setDragSource(source) }
                }
                phases.measure("clear_drag") {
                    for view in probes { view.setDragSource(nil) }
                }
                phases.measure("drop") {
                    for view in probes { view.setDropDestination(destination) }
                }
                phases.measure("reset_extra") {
                    for view in probes {
                        view.setDropDestination(nil)
                        view.transform = .identity
                        view.shadow = .none
                    }
                }
                phases.measure("accessibility") {
                    for view in probes { view.accessibilityLabel = "Item" }
                }
                for view in probes { view.frame = Rect(width: 24, height: 24) }
                phases.measure("display_empty") {
                    for view in probes { view.displayIfNeeded() }
                }
                for view in probes { view.backgroundColor = .init(0, 0, 0, 1) }
                phases.measure("display_painted") {
                    for view in probes { view.displayIfNeeded() }
                }
                guard probes.allSatisfy({ !$0.cachedRecording.isEmpty }) else {
                    throw BenchmarkFailure.semantic("missing styled content")
                }
                for view in probes {
                    view.accessibilityLabel = nil
                    view.style = .none
                }
                phases.measure("display_reset") {
                    for view in probes { view.displayIfNeeded() }
                }
                guard
                    probes.allSatisfy({
                        !$0.needsDisplay && $0.accessibilityLabel == nil
                            && $0.cachedRecording.isEmpty
                    })
                else { throw BenchmarkFailure.semantic("view reset retained content") }
                return BenchmarkSample(
                    metrics: ["attached": UInt64(attached), "surviving": UInt64(surviving)],
                    semanticChecksum: UInt64(attached),
                    phaseNanoseconds: phases.phaseNanoseconds)
            }
        })
}

@MainActor
private func arrangedPublicationWorkload() -> BenchmarkWorkload {
    BenchmarkWorkload(
        category: "publication",
        name: "arranged-first-256",
        inputSize: 256,
        seed: 0x4652_414d_4553,
        budgets: [
            .exact("initial_snapshots", 257),
            .exact("changed_snapshots", 256),
            .exact("changed_properties", 256),
            .exact("clean_snapshots", 0),
            .exact("clean_commits", 0),
            .exact("retained_after_teardown", 0),
        ],
        body: {
            var phases = BenchmarkPhaseRecorder()
            let context = Application.makeInMemoryVisualContext()
            return try Application.withContext(context) {
                let publisher = ViewLayerPublisher(context: context)
                let root = View(flow: .row, alignment: .start)
                root.frame = Rect(width: 4096, height: 48)
                let children = (0..<256).map { _ in View() }
                for child in children {
                    child.layoutStyle.width = .points(12)
                    child.layoutStyle.height = .points(16)
                }
                root.replaceArrangedSubviews(with: children)
                _ = try phases.measure("initial_publication") {
                    try publisher.publish(roots: [root])
                }
                let initial = publisher.lastMetrics
                phases.measure("layout") {
                    children[0].layoutStyle.width = .points(13.5)
                    root.layoutIfNeeded()
                }
                let frames = phases.measure("first_reads") { children.map(\.frame) }
                _ = try phases.measure("changed_publication") {
                    try publisher.publish(roots: [root])
                }
                let changed = publisher.lastMetrics
                var checksum: UInt64 = 0
                try phases.measure("consume_layers") {
                    for (index, child) in children.enumerated() {
                        let frame = frames[index]
                        guard let layer = publisher.visualLayer(for: child),
                            layer.frame == frame,
                            frame.x == (index == 0 ? 0 : Double(index) * 12 + 1.5)
                        else { throw BenchmarkFailure.semantic("stale arranged frame") }
                        checksum.mix(frame.x.bitPattern)
                    }
                }
                _ = try phases.measure("clean_publication") {
                    try publisher.publish(roots: [root])
                }
                let clean = publisher.lastMetrics
                try publisher.invalidate()
                return BenchmarkSample(
                    metrics: [
                        "initial_snapshots": initial.snapshotsAuthored,
                        "changed_snapshots": changed.snapshotsAuthored,
                        "changed_properties": changed.propertyUpdates,
                        "clean_snapshots": clean.snapshotsAuthored,
                        "clean_commits": clean.commits,
                        "retained_after_teardown": UInt64(context.layers.count),
                    ],
                    semanticChecksum: checksum,
                    phaseNanoseconds: phases.phaseNanoseconds)
            }
        })
}

@MainActor
private func flatPublicationWorkload(nodeCount: Int) -> BenchmarkWorkload {
    BenchmarkWorkload(
        category: "publication",
        name: "flat-retained-\(nodeCount)",
        inputSize: UInt64(nodeCount),
        seed: 0x5055_424c_4943_4154,
        budgets: [
            .exact("initial_nodes_visited", UInt64(nodeCount)),
            .exact("clean_nodes_visited", 1),
            .exact("clean_subtrees_skipped", 1),
            .exact("clean_commits", 0),
            .exact("dirty_nodes_visited", 2),
            .exact("dirty_snapshots_authored", 1),
            .exact("dirty_property_updates", 1),
            .exact("reorder_topology_mutations", 1),
            .exact("retained_after_teardown", 0),
        ],
        body: {
            var phases = BenchmarkPhaseRecorder()
            let visualContext = Application.makeInMemoryVisualContext()
            return try Application.withContext(visualContext) {
                let (root, children, publisher) = phases.measure("setup") {
                    let root = View()
                    var children: [View] = []
                    children.reserveCapacity(nodeCount - 1)
                    for _ in 1..<nodeCount {
                        let child = View()
                        root.addSubview(child)
                        children.append(child)
                    }
                    return (
                        root,
                        children,
                        ViewLayerPublisher(context: visualContext)
                    )
                }

                _ = try phases.measure("initial_publication") {
                    try publisher.publish(roots: [root])
                }
                let initial = publisher.lastMetrics

                _ = try phases.measure("clean_publication") {
                    try publisher.publish(roots: [root])
                }
                let clean = publisher.lastMetrics

                let dirtyTarget = children[nodeCount / 2]
                dirtyTarget.alphaValue = 0.5
                _ = try phases.measure("dirty_publication") {
                    try publisher.publish(roots: [root])
                }
                let dirty = publisher.lastMetrics

                // A retained reorder must preserve the existing visual object.
                let targetLayer = publisher.visualLayer(for: dirtyTarget)
                root.addSubview(dirtyTarget)
                _ = try phases.measure("reorder_publication") {
                    try publisher.publish(roots: [root])
                }
                guard publisher.visualLayer(for: dirtyTarget) === targetLayer else {
                    throw BenchmarkFailure.semantic(
                        "flat publication replaced a retained visual during reorder")
                }
                let reorder = publisher.lastMetrics
                try phases.measure("teardown") {
                    try publisher.invalidate()
                }
                let retainedAfterTeardown = UInt64(
                    publisher.publishedVisualLayerCount
                        + publisher.retainedPaintRegistrationCount
                        + visualContext.layers.count)
                var checksum = UInt64(nodeCount)
                checksum.mix(initial.layersCreated)
                checksum.mix(dirty.propertyUpdates)
                checksum.mix(reorder.layersReparented)
                return BenchmarkSample(
                    metrics: [
                        "initial_nodes_visited": initial.nodesVisited,
                        "initial_layers_staged": initial.layersCreated,
                        "initial_topology_mutations": initial.layersCreated
                            + initial.layersReparented,
                        "initial_paint_bytes": initial.paintBytes,
                        "clean_nodes_visited": clean.nodesVisited,
                        "clean_subtrees_skipped": clean.cleanSubtreesSkipped,
                        "clean_commits": clean.commits,
                        "dirty_nodes_visited": dirty.nodesVisited,
                        "dirty_snapshots_authored": dirty.snapshotsAuthored,
                        "dirty_property_updates": dirty.propertyUpdates,
                        "reorder_nodes_visited": reorder.nodesVisited,
                        "reorder_topology_mutations": reorder.layersReparented,
                        "copied_bytes": 0,
                        "retained_after_teardown": retainedAfterTeardown,
                    ],
                    semanticChecksum: checksum,
                    phaseNanoseconds: phases.phaseNanoseconds)
            }
        })
}

@MainActor
private func deepPublicationWorkload(nodeCount: Int) -> BenchmarkWorkload {
    BenchmarkWorkload(
        category: "publication",
        name: "deep-localized-dirty-\(nodeCount)",
        inputSize: UInt64(nodeCount),
        seed: 0x4445_4550_5452_4545,
        budgets: [
            .exact("initial_nodes_visited", UInt64(nodeCount)),
            .exact("clean_nodes_visited", 1),
            .exact("clean_commits", 0),
            .exact("dirty_nodes_visited", UInt64(nodeCount)),
            .exact("dirty_snapshots_authored", 1),
            .exact("dirty_property_updates", 1),
            .exact("retained_after_teardown", 0),
        ],
        body: {
            var phases = BenchmarkPhaseRecorder()
            let visualContext = Application.makeInMemoryVisualContext()
            return try Application.withContext(visualContext) {
                let (root, leaf, publisher) = phases.measure("setup") {
                    let root = View()
                    var leaf = root
                    for _ in 1..<nodeCount {
                        let child = View()
                        leaf.addSubview(child)
                        leaf = child
                    }
                    return (
                        root,
                        leaf,
                        ViewLayerPublisher(context: visualContext)
                    )
                }
                _ = try phases.measure("initial_publication") {
                    try publisher.publish(roots: [root])
                }
                let initial = publisher.lastMetrics
                _ = try phases.measure("clean_publication") {
                    try publisher.publish(roots: [root])
                }
                let clean = publisher.lastMetrics
                leaf.alphaValue = 0.25
                _ = try phases.measure("dirty_publication") {
                    try publisher.publish(roots: [root])
                }
                let dirty = publisher.lastMetrics
                try phases.measure("teardown") {
                    try publisher.invalidate()
                }
                let retained = UInt64(
                    publisher.publishedVisualLayerCount + visualContext.layers.count)
                var checksum = UInt64(nodeCount)
                checksum.mix(initial.layersCreated)
                checksum.mix(dirty.propertyUpdates)
                return BenchmarkSample(
                    metrics: [
                        "initial_nodes_visited": initial.nodesVisited,
                        "initial_layers_staged": initial.layersCreated,
                        "clean_nodes_visited": clean.nodesVisited,
                        "clean_subtrees_skipped": clean.cleanSubtreesSkipped,
                        "clean_commits": clean.commits,
                        "dirty_nodes_visited": dirty.nodesVisited,
                        "dirty_snapshots_authored": dirty.snapshotsAuthored,
                        "dirty_property_updates": dirty.propertyUpdates,
                        "copied_bytes": 0,
                        "retained_after_teardown": retained,
                    ],
                    semanticChecksum: checksum,
                    phaseNanoseconds: phases.phaseNanoseconds)
            }
        })
}
