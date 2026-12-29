import BenchmarkSupport
import Layers
import NucleusUI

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
    }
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
