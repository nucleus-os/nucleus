import BenchmarkSupport
import Layers
import BitmeadowUI
import RenderModel

@MainActor
func batchPublicationBenchmarks() -> [BenchmarkWorkload] {
    PublicationEdit.allCases.map { edit in
        BenchmarkWorkload(
            category: "publication", name: "batch-" + edit.rawValue,
            inputSize: UInt64(edit.count), seed: 0x4241_5443_48, minimumIterations: 101,
            budgets: [
                .exact("nodes", edit.changes + (edit == .resize ? 0 : 1)),
                .exact("properties", edit.changes),
                .exact("translations", edit.onlyMoves ? edit.changes : 0),
                .exact("snapshots", edit.onlyMoves ? 0 : edit.changes),
                .exact("created", 0), .exact("removed", 0), .exact("commits", 1),
                .exact("clean_commits", 0), .exact("retained_after_teardown", 0),
            ],
            body: {
                let context = Application.makeInMemoryVisualContext()
                return try Application.withContext(context) {
                    var phases = BenchmarkPhaseRecorder()
                    let publisher = ViewLayerPublisher(context: context)
                    let (nodes, change) = edit.prepare()
                    let root = nodes[0]
                    _ = try publisher.publish(roots: [root])
                    let layers = nodes.compactMap { publisher.visualLayer(for: $0) }
                    guard layers.count == edit.count else {
                        throw BenchmarkFailure.semantic("missing layer")
                    }
                    change()
                    root.layoutIfNeeded()
                    let frames = nodes.map(\.frame)
                    let changed = frames.indices.count { frames[$0] != layers[$0].frame }
                    #if PUBLICATION_PHASES
                    let before = benchmarkAllocationCount()
                    #endif
                    _ = try phases.measure("changed_publication") {
                        try publisher.publish(roots: [root])
                    }
                    let metrics = publisher.lastMetrics
                    #if PUBLICATION_PHASES
                    let measurements = [
                        "changed_allocations": Int64(benchmarkAllocationCount() - before)
                    ]
                    #else
                    let measurements: [String: Int64] = [:]
                    #endif
                    guard UInt64(changed) == edit.changes else {
                        throw BenchmarkFailure.semantic("wrong changed set")
                    }
                    var checksum: UInt64 = 0
                    for i in frames.indices {
                        guard publisher.visualLayer(for: nodes[i]) === layers[i],
                            layers[i].frame == frames[i]
                        else { throw BenchmarkFailure.semantic("stale batch member") }
                        checksum.mix(frames[i].x.bitPattern)
                        checksum.mix(frames[i].y.bitPattern)
                        checksum.mix(frames[i].width.bitPattern)
                        checksum.mix(frames[i].height.bitPattern)
                    }
                    _ = try publisher.publish(roots: [root])
                    let clean = publisher.lastMetrics
                    try publisher.invalidate()
                    return BenchmarkSample(
                        metrics: [
                            "nodes": metrics.nodesVisited, "snapshots": metrics.snapshotsAuthored,
                            "translations": metrics.translationsAuthored,
                            "properties": metrics.propertyUpdates,
                            "created": metrics.layersCreated, "removed": metrics.layersRemoved,
                            "commits": metrics.commits, "clean_commits": clean.commits,
                            "retained_after_teardown": UInt64(context.layers.count),
                        ], measurements: measurements, semanticChecksum: checksum,
                        phaseNanoseconds: phases.phaseNanoseconds)
                }
            })
    } + PublicationEdit.allCases.map(acceptance)
}

/// Compare independently allocated scenes by fixture index, never by a
/// coincidental match between the two contexts' layer identifiers.
private struct AcceptedNode: Equatable {
    let frame: Rect
    let properties: ModelProperties
    let children: [Int]
}

@MainActor
private func consume(
    _ nodes: [View], from publisher: ViewLayerPublisher, tree: borrowing LayerTree
) throws -> [AcceptedNode] {
    let layers = nodes.compactMap { publisher.visualLayer(for: $0) }
    guard layers.count == nodes.count else { throw BenchmarkFailure.semantic("missing visual") }
    let indices = Dictionary(
        uniqueKeysWithValues: layers.indices.map { (layers[$0].id.rawValue, $0) })
    var result: [AcceptedNode] = []
    result.reserveCapacity(nodes.count)
    for i in nodes.indices {
        let layer = layers[i]
        let frame = nodes[i].frame
        guard layer.frame == frame, let retained = tree.get(layer.id.rawValue) else {
            throw BenchmarkFailure.semantic("missing or stale accepted layer")
        }
        let children = retained.children.compactMap { indices[$0] }
        let properties = retained.model.properties
        guard children.count == retained.children.count,
            nodes[i].subviews.elementsEqual(children.map { nodes[$0] }, by: { $0 === $1 }),
            properties.position.x == Float(frame.x), properties.position.y == Float(frame.y),
            properties.bounds.w == Float(frame.width), properties.bounds.h == Float(frame.height)
        else { throw BenchmarkFailure.semantic("wrong model geometry or native order") }
        result.append(AcceptedNode(frame: frame, properties: properties, children: children))
    }
    return result
}

@MainActor
private func acceptance(_ edit: PublicationEdit) -> BenchmarkWorkload {
    BenchmarkWorkload(
        category: "publication", name: "batch-accept-" + edit.rawValue,
        inputSize: UInt64(edit.count), seed: 0x4143_4345_5054, minimumIterations: 101,
        budgets: [
            .exact("properties", edit.changes), .exact("commits", 1),
            .exact("churn", 0), .exact("retry_commits", 1), .exact("clean_commits", 0),
            .exact("retained_after_teardown", 0),
        ],
        body: {
            let sink = ApplyingPublicationSink()
            let context = try Layers.Context(contextID: 8183, commitSink: sink)
            return try Application.withContext(context) {
                var times = BenchmarkPhaseRecorder()
                let publisher = ViewLayerPublisher(context: context)
                let (nodes, change) = edit.prepare()
                let root = nodes[0]
                _ = try times.measure("mount") { try publisher.publish(roots: [root]) }
                let initial = nodes.compactMap { publisher.visualLayer(for: $0) }
                guard initial.count == edit.count else { throw BenchmarkFailure.semantic("mount") }
                try times.measure("edit_to_acceptance") {
                    change()
                    _ = try publisher.publish(roots: [root])
                }
                let metrics = publisher.lastMetrics
                let first = times.measure("first_reads") { nodes.map(\.frame) }
                let accepted = try times.measure("consume") {
                    try consume(nodes, from: publisher, tree: sink.tree)
                }
                let retained = nodes.compactMap { publisher.visualLayer(for: $0) }
                guard first == accepted.map(\.frame),
                    retained.elementsEqual(initial, by: { $0 === $1 })
                else { throw BenchmarkFailure.semantic("changed scene identity or frames") }

                let held = sink.tree
                let rootID = initial[0].id.rawValue
                sink.rejectNext = true
                try times.measure("rejection") {
                    root.frame.x = 2
                    do {
                        _ = try publisher.publish(roots: [root])
                    } catch {
                        guard !sink.rejectNext else { throw error }
                        return
                    }
                    throw BenchmarkFailure.semantic("accepted invalid property")
                }
                guard initial[0].frame == first[0],
                    sink.tree.get(rootID)?.model.properties == accepted[0].properties
                else { throw BenchmarkFailure.semantic("partial acceptance") }
                try times.measure("retry") {
                    root.frame.x = 3.5
                    _ = try publisher.publish(roots: [root])
                }
                let retried = publisher.lastMetrics
                guard initial[0].frame.x == 3.5,
                    sink.tree.get(rootID)?.model.properties.position.x == 3.5,
                    held.get(rootID)?.model.properties == accepted[0].properties
                else { throw BenchmarkFailure.semantic("lost retry or changed held revision") }
                _ = try times.measure("clean") { try publisher.publish(roots: [root]) }
                let clean = publisher.lastMetrics
                try times.measure("teardown") { try publisher.invalidate() }

                // Rebuild directly at the changed inputs, with no earlier
                // layout, layers or accepted edits to supply cached values.
                let fresh = ApplyingPublicationSink()
                let other = try Layers.Context(contextID: 8184, commitSink: fresh)
                try Application.withContext(other) {
                    let reference = ViewLayerPublisher(context: other)
                    let (copies, configure) = edit.prepare()
                    configure()
                    _ = try reference.publish(roots: [copies[0]])
                    guard try consume(copies, from: reference, tree: fresh.tree) == accepted else {
                        throw BenchmarkFailure.semantic("rebuilt model differs")
                    }
                    try reference.invalidate()
                }
                var checksum: UInt64 = 0
                for frame in first {
                    checksum.mix(frame.x.bitPattern)
                    checksum.mix(frame.width.bitPattern)
                    checksum.mix(frame.y.bitPattern)
                    checksum.mix(frame.height.bitPattern)
                }
                return BenchmarkSample(
                    metrics: [
                        "properties": metrics.propertyUpdates, "commits": metrics.commits,
                        "churn": metrics.layersCreated + metrics.layersRemoved,
                        "retry_commits": retried.commits, "clean_commits": clean.commits,
                        "retained_after_teardown": UInt64(
                            context.layers.count + other.layers.count
                                + sink.tree.layers.count + fresh.tree.layers.count),
                    ], semanticChecksum: checksum, phaseNanoseconds: times.phaseNanoseconds)
            }
        })
}

private enum PublicationEdit: String, CaseIterable {
    case contiguous, alternating, disjoint, feed, resize

    var count: Int {
        switch self {
        case .feed: 193
        case .resize: 341
        default: 257
        }
    }

    var changes: UInt64 {
        switch self {
        case .feed: 32 * 3
        case .resize: 1 + 4 + 16 + 64
        default: 128
        }
    }

    var onlyMoves: Bool { self != .feed && self != .resize }

    // Reproduce the feed and four-level row geometry from layoutbench.
    // Publication starts after layout, so the measured label sizes are inputs.
    @MainActor
    func prepare() -> ([View], @MainActor () -> Void) {
        switch self {
        case .contiguous, .alternating, .disjoint:
            let root = View()
            let items = (0..<256).map { i in
                let child = View()
                child.frame = Rect(x: Double(12 * i), width: 12, height: 16)
                root.addSubview(child)
                return child
            }
            return (
                [root] + items,
                {
                    for i in items.indices.reversed() {
                        let moves =
                            self == .contiguous
                            ? i < 128
                            : self == .alternating ? i.isMultiple(of: 2) : i < 64 || i >= 192
                        if moves { items[i].frame.x += 1.5 }
                    }
                }
            )
        case .resize:
            let root = View(flow: .row)
            root.frame = Rect(width: 1024, height: 16)
            var nodes = [root]
            for i in 1..<341 {
                let child = View(flow: .row)
                child.layoutStyle.width = .points(i < 85 ? 0 : 2)
                if i < 85 { child.layoutStyle.grow = 1 }
                nodes[(i - 1) / 4].addArrangedSubview(child)
                nodes.append(child)
            }
            return (nodes, { root.frame.width = 768 })
        case .feed:
            let root = View(flow: .column, alignment: .start)
            root.frame = Rect(width: 320, height: 2048)
            var nodes = [root]
            for i in 0..<32 {
                let row = View(flow: .row, alignment: .start)
                row.frame = Rect(width: 320, height: i == 16 ? 64 : 48)
                let avatar = View()
                let accessory = View()
                avatar.frame = Rect(width: 48, height: 48)
                accessory.frame = avatar.frame
                let text = View(flow: .column, alignment: .start)
                text.frame = Rect(width: 224, height: row.frame.height)
                let title = View()
                title.frame = Rect(width: 224, height: 24)
                let subtitle = View()
                subtitle.frame = Rect(
                    width: i == 16 ? 192 : Double(120 + i), height: i == 16 ? 40 : 24)
                text.replaceArrangedSubviews(with: [title, subtitle])
                row.replaceArrangedSubviews(with: [avatar, text, accessory])
                root.addArrangedSubview(row)
                nodes += [row, avatar, text, title, subtitle, accessory]
            }
            return (
                nodes,
                {
                    for i in 0..<32 {
                        let row = 1 + i * 6
                        nodes[row].layoutStyle.height = .points(56)
                        nodes[row + 2].layoutStyle.height = .points(56)
                        nodes[row + 4].layoutStyle.height = .points(32)
                        nodes[row + 4].layoutStyle.width = .points(Double(160 + i))
                    }
                }
            )
        }
    }
}
