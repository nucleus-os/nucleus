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
                guard let sample = state.history.samples[id], sample.end != nil else { return nil }
                if measuring { state.steps.insert(markerStep) }
                if final, !state.finished, sample.shown != nil {
                    state.finished = true
                    return Self.summary(state.history) + " steps=\(state.steps.count)"
                }
                if let marker, !state.answered.contains(marker.effect),
                    case .shown(let first, let latency, let source, _) = state.history.response(
                        window: window, effect: marker.effect, occurred: marker.occurred)
                {
                    state.answered.insert(marker.effect)
                    return
                        "effect \(marker.effect) occurred=\(marker.occurred) latency_ns=\(latency) "
                        + "frame=\(first.serial) source=\(source)"
                }
                return nil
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
        let shown = samples.compactMap(\.shown)
        let gaps = zip(samples, samples.dropFirst()).compactMap { $1.missed(since: $0) }
        let discarded = samples.filter {
            if case .discarded = $0.feedback { return true }
            return false
        }.count
        let missed = gaps.reduce(0, +)
        let unknown = samples.count - 1 - gaps.count
        let retired = samples.filter { $0.retirement?.success == true }.count
        let prefix =
            "timing frames=\(samples.count) timed=\(times.count) shown=\(shown.count) "
            + "discarded=\(discarded) "
            + "retired=\(retired) missed=\(gaps.isEmpty ? "unknown" : String(missed)) "
            + "unknown_gaps=\(unknown) lost=\(history.lostEvents)"
        guard let first = samples.first, let presentation = shown.first,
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
            shown.count + discarded == samples.count,
            shown.allSatisfy({ $0.output == output && $0.refresh == presentation.refresh })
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
