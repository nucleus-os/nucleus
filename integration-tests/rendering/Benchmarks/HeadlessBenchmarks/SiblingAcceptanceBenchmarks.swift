import BenchmarkSupport
import Layers
import BitmeadowUI
import RenderModel

enum SiblingChange: String, CaseIterable {
    case first, bar, window, wrap

    var count: Int {
        switch self {
        case .first, .wrap: 256
        case .bar: 48
        case .window: 32
        }
    }

    var propertyCount: UInt64 {
        switch self {
        case .first, .wrap: UInt64(suffix.count + 1)
        case .bar: UInt64(count - 4)
        case .window: UInt64(count)
        }
    }

    // Changing order invalidates the old sibling interval. For stable
    // membership give the range experiment the exact translated suffix.
    var suffix: Range<Int> {
        switch self {
        case .first: 1..<count
        case .wrap: 15..<count
        case .bar, .window: 0..<0
        }
    }

    @MainActor
    func prepare() -> (View, [View], @MainActor (Bool) -> Void) {
        let root = View(flow: .row, alignment: .start, wrap: self == .wrap ? .wrap : .noWrap)
        root.frame = Rect(width: self == .wrap ? 192 : 4096, height: 512)
        let items = (0..<count).map { _ in View() }
        for item in items {
            item.layoutStyle.width = .points(12)
            item.layoutStyle.height = .points(16)
            item.layoutStyle.shrink = 0
        }
        var reordered = items
        switch self {
        case .bar: reordered.insert(reordered.removeLast(), at: 4)
        case .window: reordered.append(reordered.removeFirst())
        default: break
        }
        root.replaceArrangedSubviews(with: items)
        return (
            root, items,
            { forward in
                switch self {
                case .bar, .window: root.replaceArrangedSubviews(with: forward ? reordered : items)
                case .wrap: root.frame.width = forward ? 180 : 192
                case .first: items[0].layoutStyle.width = .points(forward ? 13.5 : 12)
                }
                root.layoutIfNeeded()
            }
        )
    }

    /// Compute the expected frame from the original identity, independently
    /// of the layout solver, the accepted cache and the render model.
    func frame(_ index: Int, forward: Bool) -> Rect {
        let columns = self == .wrap ? (forward ? 15 : 16) : count
        var slot = index
        if forward {
            switch self {
            case .bar: slot = index == count - 1 ? 4 : index < 4 ? index : index + 1
            case .window: slot = (index + count - 1) % count
            default: break
            }
        }
        let extra = forward && self == .first ? 1.5 : 0
        return Rect(
            x: Double(slot % columns * 12) + (index == 0 ? 0 : extra),
            y: Double(slot / columns * 16), width: 12 + (index == 0 ? extra : 0), height: 16)
    }
}

@MainActor
func siblingAcceptanceBenchmarks() -> [BenchmarkWorkload] {
    SiblingChange.allCases.map { change in
        BenchmarkWorkload(
            category: "publication", name: "accept-siblings-" + change.rawValue,
            inputSize: UInt64(change.count), seed: 0x5348_4946_54, minimumIterations: 101,
            budgets: [
                .exact("commits", 6), .exact("clean_commits", 0),
                .exact("created_or_removed", 0), .exact("retained_after_teardown", 0),
                .exact("eligible", UInt64(change.suffix.count)),
                .exact("runs", change == .first ? 1 : change == .wrap ? 31 : 0),
                .exact("properties", change.propertyCount),
            ],
            body: {
                let sink = ApplyingPublicationSink()
                let context = try Layers.Context(
                    id: Layers.ContextID(rawValue: 8182), commitSink: sink)
                return try Application.withContext(context) {
                    var times = BenchmarkPhaseRecorder()
                    let publisher = ViewLayerPublisher(context: context)
                    let (root, items, edit) = change.prepare()
                    _ = try times.measure("mount") { try publisher.publish(roots: [root]) }
                    let layers = items.compactMap { publisher.visualLayer(for: $0) }
                    guard layers.count == items.count,
                        let parent = publisher.visualLayer(for: root)?.id.rawValue
                    else { throw BenchmarkFailure.semantic("missing initial sibling") }
                    var checksum: UInt64 = 0
                    var commits: UInt64 = 0
                    var clean: UInt64 = 0
                    var churn: UInt64 = 0
                    var updates: UInt64 = 0
                    for (name, reads) in [("none", 0), ("sparse", 4), ("all", items.count)] {
                        for forward in [true, false] {
                            let prefix = name + (forward ? "_forward" : "_reverse")
                            try times.measure(prefix) {
                                edit(forward)
                                for n in 0..<reads {
                                    let frame = items[n * items.count / reads].frame
                                    checksum.mix(frame.x.bitPattern)
                                    checksum.mix(frame.y.bitPattern)
                                }
                                _ = try publisher.publish(roots: [root])
                            }
                            let metrics = publisher.lastMetrics
                            commits += metrics.commits
                            churn += metrics.layersCreated + metrics.layersRemoved
                            if name == "none", forward { updates = metrics.propertyUpdates }
                            try times.measure(prefix + "_consume") {
                                let ids = root.arrangedSubviews.compactMap {
                                    publisher.visualLayer(for: $0)?.id.rawValue
                                }
                                guard sink.tree.get(parent)?.children.elementsEqual(ids) == true
                                else { throw BenchmarkFailure.semantic("wrong sibling order") }
                                for i in items.indices {
                                    let expected = change.frame(i, forward: forward)
                                    let layer = layers[i]
                                    guard publisher.visualLayer(for: items[i]) === layer,
                                        items[i].frame == expected, layer.frame == expected,
                                        let properties = sink.tree.get(layer.id.rawValue)?
                                            .model.properties,
                                        properties.position.x == Float(expected.x),
                                        properties.position.y == Float(expected.y),
                                        properties.bounds.w == Float(expected.width),
                                        properties.bounds.h == Float(expected.height)
                                    else { throw BenchmarkFailure.semantic("wrong sibling frame") }
                                }
                            }
                            _ = try times.measure(prefix + "_clean") {
                                try publisher.publish(roots: [root])
                            }
                            clean += publisher.lastMetrics.commits
                        }
                    }
                    let runs = try compareRanges(change, &times)
                    try times.measure("teardown") { try publisher.invalidate() }
                    return BenchmarkSample(
                        metrics: [
                            "commits": commits, "clean_commits": clean,
                            "created_or_removed": churn, "properties": updates,
                            "eligible": UInt64(change.suffix.count), "runs": UInt64(runs),
                            "retained_after_teardown": UInt64(context.layers.count),
                        ], semanticChecksum: checksum, phaseNanoseconds: times.phaseNanoseconds)
                }
            })
    }
}

/// Isolate the representation decision from the end-to-end timings. Grant
/// both paths a known eligible interval and packed, immutable frames. This
/// omits identity lookups, policy splits and invalidation on another edit.
private func compareRanges(_ change: SiblingChange, _ times: inout BenchmarkPhaseRecorder) throws
    -> Int
{
    struct Run {
        var end: Int
        let dx: Double
        let dy: Double
    }
    let indices = change.suffix
    if indices.isEmpty { return 0 }
    let before = (0..<change.count).map { change.frame($0, forward: false) }
    let after = (0..<change.count).map { change.frame($0, forward: true) }
    let direct = times.measure("absolute") { indices.map { after[$0] } }
    let runs = times.measure("prove") {
        var runs: [Run] = []
        for i in indices {
            let dx = after[i].x - before[i].x
            let dy = after[i].y - before[i].y
            if let last = runs.last, last.dx == dx, last.dy == dy {
                runs[runs.count - 1].end = i + 1
            } else {
                runs.append(Run(end: i + 1, dx: dx, dy: dy))
            }
        }
        return runs
    }
    let expanded = times.measure("expand") {
        var result: [Rect] = []
        result.reserveCapacity(indices.count)
        var start = indices.lowerBound
        for run in runs {
            for i in start..<run.end {
                var frame = before[i]
                frame.x += run.dx
                frame.y += run.dy
                result.append(frame)
            }
            start = run.end
        }
        return result
    }
    guard direct == expanded else { throw BenchmarkFailure.semantic("inexact translation") }
    return runs.count
}
