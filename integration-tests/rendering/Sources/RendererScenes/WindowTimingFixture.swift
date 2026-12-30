import Foundation
import NucleusPresentation
import NucleusSynchronization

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
    }

    private let recording = Lock(Recording())
    private var response: (effect: UInt64, occurred: UInt64)?
    private var admitted = false
    private var step = 0
    private var steps: ClosedRange<Int>?

    package init?() {
        guard CommandLine.arguments.contains("--frame-timing") else { return nil }
        WindowFrameProbe.capture = { [weak self] window, input in
            self?.capture(window: window, input: input)
        }
    }

    func moving(_ step: Int, during steps: ClosedRange<Int>) {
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
        return WindowFrameProbe { [recording] id, event in
            guard id.window == window else { return }
            let line: String? = recording.withLock { state in
                state.history.record(
                    id, event, run: measuring ? 1 : nil, effects: marker.map { [$0.effect] } ?? [])
                guard state.history.samples[id]?.end != nil else { return nil }
                if measuring { state.steps.insert(markerStep) }
                if final { state.ended = true }
                // A frame without a time settles sooner than those before it.
                if state.ended, !state.finished,
                    state.history.samples.values.allSatisfy({ $0.run != 1 || $0.settled })
                {
                    state.finished = true
                    return Self.summary(state.history) + " steps=\(state.steps.count)"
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
        let planning =
            " work=\(work.count) rebuilt=\(work.filter { !$0.reusedPlan }.count)"
            + " plan_ns=\(distribution(work.map(\.planNs))) damage_ns=\(distribution(work.map(\.damageNs)))"
            + " lowered=\(distribution(work.map(\.lowered))) copied=\(distribution(work.map(\.copied)))"
            + " copied_bindings=\(distribution(work.map(\.copiedBindings)))"
            + " drawn=\(distribution(work.map(\.drawn))) painted=\(distribution(work.map(\.painted)))"
            + " repair_pixels=\(distribution(work.map(\.damagePixels)))"
            + " candidates=\(distribution(work.map(\.candidates)))"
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
