import Foundation
import BitmeadowPresentation
import BitmeadowSynchronization
internal import BitmeadowUI

/// Collect resize stages on the display lane. Each interval owns its own
/// history so late presentation feedback never moves to the next interval.
@MainActor
package enum ResizeSamples {
    package static func measure(
        _ name: String, _ action: () async throws -> Void
    ) async throws -> Bool {
        func mark(_ step: Int) {
            let stamp = DispatchTime.now().uptimeNanoseconds
            FileHandle.standardOutput.write(Data("scene \(name) \(step) \(stamp)\n".utf8))
        }
        let history = Lock(WindowFrameHistory(capacity: 512))
        WindowFrameProbe.capture = { _, _ in
            WindowFrameProbe { id, event in
                history.withLock { $0.record(id, event, run: 1, effects: []) }
            }
        }
        defer { WindowFrameProbe.capture = nil }
        mark(0)
        try await action()
        try await Task.sleep(for: .milliseconds(120))
        mark(1)
        let result = history.withLock { $0 }
        let frames = result.samples.values.sorted { $0.id.serial < $1.id.serial }
        // Keep rows and markers on the same unbuffered stream. Buffered
        // output can split a frame row around the next usage marker.
        var rows = ""
        for sample in frames {
            guard let end = sample.end, let work = sample.work, let start = work.rendering,
                start <= end
            else { continue }
            let gpu = sample.retirement?.composition
            let timing = [
                end - start, work.renderThreadNs ?? 0, work.compileNs, work.planNs,
                work.damageNs, work.accumulatorNs, work.resolveNs, work.compositeNs,
                work.submitNs, gpu.map { $0.upperBound - $0.lowerBound } ?? 0,
            ]
            let fields = timing.map(String.init).joined(separator: " ")
            rows +=
                "resize \(name) \(sample.id.serial) \(work.targetPixels) \(fields)"
                + " \(sample.shown?.time ?? 0) \(work.glyphMisses) \(work.painted)\n"
        }
        FileHandle.standardOutput.write(Data(rows.utf8))
        return result.lostEvents == 0 && !rows.isEmpty
    }
}

/// A single-window application marks the content it is about to publish.
/// Record only the declared span and explicit responses to test input.
@MainActor
package final class WindowTimingFixture {
    private struct Recording: Sendable {
        var history = WindowFrameHistory(capacity: 512)
        var answered = Set<UInt64>()
        var ended = false
        var finished = false
        var steps = Set<Int>()
        var publications: [WindowFrameProbe.ID: ViewPublicationMetrics] = [:]
    }

    private let recording = Lock(Recording())
    private var response: (effect: UInt64, occurred: UInt64)?
    private var admitted = false
    private var step = 0
    private var steps: ClosedRange<Int>?
    private weak var scene: WindowScene?

    package init?() {
        guard CommandLine.arguments.contains("--frame-timing") else { return nil }
        ViewPublicationMetrics.measureTime = true
        WindowFrameProbe.capture = { [weak self] window, input in
            self?.capture(window: window, input: input)
        }
    }

    func moving(_ step: Int, during steps: ClosedRange<Int>, in scene: WindowScene?) {
        self.scene = scene
        self.step = step
        self.steps = steps
    }

    package func changed(_ marker: Int, at timestamp: UInt64) {
        response = (UInt64(marker), timestamp)
        admitted = false
    }

    private func capture(window: UInt64, input: [UInt64]) -> WindowFrameProbe? {
        let measuring = steps?.contains(step) == true
        let final = step == steps?.upperBound
        let markerStep = step
        if let response, input.contains(response.occurred) { admitted = true }
        let marker = admitted ? response : nil
        guard measuring || marker != nil else { return nil }
        let publication = scene?.lastPublicationMetrics
        return WindowFrameProbe { [recording] id, event in
            guard id.window == window else { return }
            let line: String? = recording.withLock { state in
                state.history.record(
                    id, event, run: measuring ? 1 : nil, effects: marker.map { [$0.effect] } ?? [])
                guard state.history.samples[id]?.end != nil else { return nil }
                if measuring {
                    state.steps.insert(markerStep)
                    state.publications[id] = publication
                }
                if final { state.ended = true }
                // A frame without a time settles sooner than those before it.
                if state.ended, !state.finished,
                    state.history.samples.values.allSatisfy({ $0.run != 1 || $0.settled })
                {
                    state.finished = true
                    return Self.summary(state.history) + Self.stages(state)
                        + " steps=\(state.steps.count)"
                }
                guard let marker, !state.answered.contains(marker.effect) else { return nil }
                let prefix = "effect \(marker.effect) occurred=\(marker.occurred) "
                let line: String
                switch state.history.response(
                    window: window, effect: marker.effect, occurred: marker.occurred)
                {
                case .shown(let first, let latency, let source, _):
                    line = prefix + "latency_ns=\(latency) frame=\(first.serial) source=\(source)"
                case .receipt(let first, let elapsed):
                    line = prefix + "receipt_ns=\(elapsed) frame=\(first.serial) source=receipt"
                case .untimed(let first): line = prefix + "frame=\(first.serial) source=untimed"
                case .noEffect, .unknown: return nil
                }
                state.answered.insert(marker.effect)
                return line
            }
            if let line { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }
        }
    }

    /// Compare the same slow frames across stages. Registration and schedule
    /// are inside publication, painting is inside resolve.
    private nonisolated static func stages(_ recording: Recording) -> String {
        let rows = recording.history.samples.values.compactMap { sample -> [UInt64]? in
            guard sample.run == 1, let total = sample.duration,
                let start = sample.target?.callbackNanoseconds,
                let ui = recording.publications[sample.id], let work = sample.work,
                let queued = work.queued, let rendering = work.rendering,
                queued >= start, rendering >= queued
            else { return nil }
            return [
                total, queued - start, ui.publicationNs, ui.scheduleNs, ui.registrationNs,
                ui.registrationsCreated, rendering - queued, work.planNs, work.damageNs,
                work.resolveNs, work.paintingNs, work.compositeNs, work.snapNs, work.submitNs,
                work.sceneNs, work.compileNs, work.acquireNs, work.recordNs, work.finalizeNs,
            ]
        }.sorted { $0[0] > $1[0] }
        guard let first = rows.first else { return "" }
        func means(_ count: Int) -> String {
            first.indices.map { column in
                String(rows.prefix(count).reduce(UInt64(0)) { $0 + $1[column] } / UInt64(count))
            }.joined(separator: "/")
        }
        let registrations = recording.publications.values.reduce(0) { $0 + $1.registrationsCreated }
        let snapshots = recording.publications.values.reduce(0) { $0 + $1.snapshotsAuthored }
        let reads = recording.history.samples.values.reduce(UInt64(0)) {
            $0 + ($1.run == 1 ? $1.work?.paintLookups ?? 0 : 0)
        }
        let groups = Dictionary(grouping: recording.history.samples.values.filter { $0.run == 1 }) {
            recording.publications[$0.id]?.paintReplacements ?? 0
        }
        let edits = groups.keys.sorted().compactMap { count -> String? in
            guard count > 0, let samples = groups[count] else { return nil }
            let ui = samples.compactMap { recording.publications[$0.id] }
            let work = samples.compactMap(\.work)
            let times = samples.compactMap(\.duration)
            func median(_ values: [UInt64]) -> UInt64 {
                values.isEmpty ? 0 : values.sorted()[(values.count - 1) / 2]
            }
            let misses = times.count { $0 > 8_333_333 }
            return " edits=\(count)/\(times.count)/\(misses)/\(ui.map(\.stagedBytes).max() ?? 0)"
                + "/\(median(ui.map(\.publicationNs)))/\(median(work.map(\.planNs)))"
                + "/\(median(work.map(\.damageNs)))/\(median(times))"
                + "/\(median(ui.map(\.displayNs)))/\(median(work.map(\.resolveNs)))"
                + "/\(median(work.map(\.compositeNs)))"
                + " worst_\(count)_ns=\(times.max() ?? 0)"
        }.joined()
        return " joined=\(rows.count) registrations=\(registrations)"
            + " means=\(means(rows.count)) slow10=\(means(min(rows.count, 10)))"
            + " snapshots=\(snapshots) compiler_reads=\(reads)" + edits
    }

    /// Nearest rank. A missing callback or a change of display or mode
    /// prevents a budget verdict for this continuous fixed-display fixture.
    private nonisolated static func summary(_ history: WindowFrameHistory) -> String {
        let samples = history.samples.values.filter { $0.run == 1 }
            .sorted { $0.id.serial < $1.id.serial }
        let times = samples.compactMap(\.duration).sorted()
        let rendering = samples.compactMap(\.renderer).sorted()
        let completed = samples.compactMap(\.completion)
        let receipts = completed.filter { $0.source == .receipt }.count
        let gaps = zip(samples, samples.dropFirst()).compactMap { $1.missed(since: $0) }
        let discarded = samples.filter {
            if case .discarded = $0.feedback { return true }
            return false
        }.count
        let untimed = samples.filter {
            if case .untimed = $0.feedback { return true }
            return false
        }.count
        let missed = gaps.reduce(0, +)
        let unknown = samples.count - 1 - gaps.count
        let retired = samples.filter { $0.retirement?.success == true }.count
        let work = samples.compactMap(\.work)
        func distribution(_ values: [UInt64]) -> String {
            guard !values.isEmpty else { return "unknown" }
            let sorted = values.sorted()
            return
                "\(sorted[(sorted.count - 1) / 2])/\(sorted[(99 * sorted.count - 1) / 100])/\(sorted.last!)"
        }
        let adjacent = zip(samples, samples.dropFirst())
        let intervals = adjacent.compactMap { previous, next -> UInt64? in
            guard let a = previous.end, let b = next.end, b >= a else { return nil }
            return b - a
        }
        let visible = adjacent.compactMap { $1.presentationInterval(since: $0) }
        let latency = samples.compactMap { sample -> UInt64? in
            guard let start = sample.target?.callbackNanoseconds,
                let shown = sample.shown?.time, shown >= start
            else { return nil }
            return shown - start
        }
        let gpu = samples.compactMap { sample -> UInt64? in
            guard let range = sample.retirement?.composition else { return nil }
            return range.upperBound - range.lowerBound
        }
        let ui = samples.compactMap { sample -> UInt64? in
            guard let start = sample.target?.callbackNanoseconds,
                let queued = sample.work?.queued, queued >= start
            else { return nil }
            return queued - start
        }
        let planning =
            " ui_ns=\(distribution(ui)) render_ns=\(distribution(rendering))"
            + " gpu_ns=\(distribution(gpu)) submit_interval_ns=\(distribution(intervals))"
            + " visible_interval_ns=\(distribution(visible)) callback_visible_ns=\(distribution(latency))"
            + " observed=\(ui.count)/\(rendering.count)/\(gpu.count)/\(intervals.count)/\(visible.count)/\(latency.count)"
            + " work=\(work.count) rebuilt=\(work.filter { !$0.reusedPlan }.count)"
            + " plan_ns=\(distribution(work.map(\.planNs))) damage_ns=\(distribution(work.map(\.damageNs)))"
            + " lowered=\(distribution(work.map(\.lowered))) copied=\(distribution(work.map(\.copied)))"
            + " rebound=\(distribution(work.map(\.rebound)))"
            + " drawn=\(distribution(work.map(\.drawn))) painted=\(distribution(work.map(\.painted)))"
            + " repair_pixels=\(distribution(work.map(\.damagePixels)))"
            + " candidates=\(distribution(work.map(\.candidates)))"
            + " glyphs=\(distribution(work.map(\.glyphs)))"
            + " glyph_misses=\(work.reduce(0) { $0 + $1.glyphMisses })"
        let prefix =
            "timing frames=\(samples.count) timed=\(times.count) "
            + "shown=\(completed.count - receipts) receipts=\(receipts) discarded=\(discarded) "
            + "untimed=\(untimed) retired=\(retired) missed=\(gaps.isEmpty ? "unknown" : String(missed)) "
            + "unknown_gaps=\(unknown) lost=\(history.lostEvents)" + planning
        guard let first = samples.first, let presentation = completed.first,
            let output = presentation.output, !times.isEmpty
        else { return prefix + " budget=unknown" }
        let index = (99 * times.count - 1) / 100
        let renderer =
            rendering.isEmpty
            ? "unknown" : String(rendering[(99 * rendering.count - 1) / 100])
        let details =
            prefix + " source=\(presentation.source) output=\(output) "
            + "p50_ns=\(times[(times.count - 1) / 2]) p99_ns=\(times[index]) "
            + "max_ns=\(times[times.count - 1]) renderer_p99_ns=\(renderer)"
        guard history.lostEvents == 0, times.count == samples.count,
            samples.allSatisfy({ $0.id.generation == first.id.generation }),
            receipts == 0, completed.count + discarded + untimed == samples.count,
            completed.allSatisfy({ $0.output == output && $0.refresh == presentation.refresh })
        else { return details + " budget=unknown" }
        let period: UInt64
        switch presentation.refresh {
        case .fixed(let interval): period = interval
        case .variable: period = 8_333_333  // Explicit 120 Hz workload budget.
        case .unknown: return details + " budget=unknown"
        }
        return details + " refresh=\(presentation.refresh) period_ns=\(period) "
            + (times[index] <= period ? "budget=pass" : "budget=fail")
    }
}
