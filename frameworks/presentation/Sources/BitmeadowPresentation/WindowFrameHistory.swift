/// One bounded recording. Each marker names a known response in the
/// published content. A replacement carries the same marker only if it
/// still contains that response. Revision equality never establishes this.
package struct WindowFrameHistory: Sendable {
    package typealias ID = WindowFrameProbe.ID
    package typealias Presentation = WindowFrameProbe.Presentation

    package enum Feedback: Sendable {
        case pending, untimed, discarded, cancelled
        case received(Presentation)
    }

    package struct Sample: Sendable {
        package let id: ID
        package let effects: [UInt64]
        /// Identifies a continuous run of eligible updates on one window.
        /// Start a new run after idle, suspension or occlusion.
        package let run: UInt64?
        package fileprivate(set) var revision: UInt64?
        package fileprivate(set) var target: FrameTarget?
        package fileprivate(set) var end: UInt64?
        package fileprivate(set) var renderer: UInt64?
        package fileprivate(set) var work: WindowFrameProbe.Work?
        package fileprivate(set) var retirement:
            (
                time: UInt64, success: Bool, composition: Range<UInt64>?
            )?
        package fileprivate(set) var feedback: Feedback = .pending
        package var settled: Bool { if case .pending = feedback { false } else { true } }

        package var duration: UInt64? {
            guard let start = target?.callbackNanoseconds, let end, start <= end else { return nil }
            return end - start
        }

        /// The host's submission deadline can precede even the callback.
        /// A negative margin measures lateness, independent of visibility.
        package var submissionMargin: Int64? {
            guard let deadline = target?.deadlineNanoseconds,
                let limit = Int64(exactly: deadline), let end, let time = Int64(exactly: end)
            else { return nil }
            return limit - time
        }

        /// Use the window granted to this particular callback. A refresh
        /// period alone gives no deadline, and a late submit can exceed 1.
        package var submissionFraction: Double? {
            guard let duration, let start = target?.callbackNanoseconds,
                let deadline = target?.deadlineNanoseconds, deadline > start
            else { return nil }
            return Double(duration) / Double(deadline - start)
        }

        package var completion: Presentation? {
            guard case .received(let result) = feedback else { return nil }
            return result
        }

        package var shown: Presentation? {
            guard let completion, completion.source != .receipt else { return nil }
            return completion
        }

        package var targetError: Int64? {
            guard let shown, shown.refresh == .variable, let target, target.hostSupplied,
                let time = Int64(exactly: shown.time),
                let aimed = Int64(exactly: target.presentationNanoseconds)
            else { return nil }
            return time - aimed
        }

        /// The observed time between two visible results. There can be
        /// several submissions in that interval. It says nothing about
        /// which refreshes were eligible.
        package func presentationInterval(since previous: Sample) -> UInt64? {
            guard let run, run == previous.run, id.window == previous.id.window,
                id.generation == previous.id.generation, id.serial > previous.id.serial,
                let first = previous.shown, let last = shown, first.source == last.source,
                let output = first.output, output == last.output, first.refresh == last.refresh,
                last.time >= first.time
            else { return nil }
            return last.time - first.time
        }

        /// A missing sample breaks the chain. Never infer eligibility
        /// from elapsed time alone or charge a coalesced update twice.
        package func missed(since previous: Sample) -> UInt64? {
            guard let run, run == previous.run, previous.end != nil, end != nil,
                id.window == previous.id.window, id.generation == previous.id.generation,
                let last = previous.shown, let now = shown,
                let output = last.output, output == now.output,
                case .fixed(let period) = last.refresh, period > 0, now.refresh == last.refresh,
                now.time >= last.time
            else { return nil }
            let delta = now.time - last.time
            let remainder = delta % period
            let distance = min(remainder, period - remainder)
            let slots = delta / period + (remainder > period / 2 ? 1 : 0)
            // An independent refresh count dates the slots even when the
            // feedback does not supply a timestamp error bound.
            if let first = last.sequence, let second = now.sequence {
                guard second >= first, second - first == slots else { return nil }
                return slots > 0 ? slots - 1 : 0
            }
            // Near a half-period boundary even rounding can change the count.
            let margin = period / 2
            guard distance < margin, let a = last.uncertainty, let b = now.uncertainty,
                a < margin - distance, b < margin - distance - a
            else { return nil }
            return slots > 0 ? slots - 1 : 0
        }
    }

    private let capacity: Int
    package private(set) var lostEvents = 0
    package private(set) var samples: [ID: Sample] = [:]

    package init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    package mutating func record(
        _ id: ID, _ event: WindowFrameProbe.Event, run: UInt64?, effects: [UInt64]
    ) {
        if samples[id] == nil {
            guard samples.count < capacity else { lostEvents += 1; return }
            samples[id] = Sample(id: id, effects: effects, run: run)
        }
        switch event {
        case .submitted(let revision, let target, let end, let renderer, let work):
            guard samples[id]?.end == nil else { return }
            samples[id]?.revision = revision
            samples[id]?.target = target
            samples[id]?.end = end
            samples[id]?.renderer = renderer
            samples[id]?.work = work
        case .retired(let time, let success, let composition):
            if samples[id]?.retirement == nil {
                samples[id]?.retirement = (time, success, composition)
            }
        case .presented, .untimed, .discarded, .cancelled:
            guard case .pending = samples[id]?.feedback else { return }
            switch event {
            case .presented(let result): samples[id]?.feedback = .received(result)
            case .untimed: samples[id]?.feedback = .untimed
            case .discarded: samples[id]?.feedback = .discarded
            case .cancelled: samples[id]?.feedback = .cancelled
            default: break
            }
        }
    }

    package enum Response {
        case noEffect, unknown
        /// The first frame carrying the effect completed. Visibility is unknown.
        case receipt(ID, elapsed: UInt64)
        /// The first frame carrying the effect settled without a time.
        case untimed(ID)
        case shown(ID, latency: UInt64, source: WindowFrameProbe.Source, uncertainty: UInt64?)
    }

    /// Resolve a declared effect against its first completed submission.
    /// A later showing can never upgrade an earlier receipt or date an
    /// earlier frame that has no time.
    package func response(window: UInt64, effect: UInt64?, occurred: UInt64) -> Response {
        guard let effect else { return .noEffect }
        guard lostEvents == 0 else { return .unknown }
        let candidates = samples.values.filter {
            $0.id.window == window && $0.effects.contains(effect)
        }.sorted { $0.id.serial < $1.id.serial }
        for sample in candidates {
            switch sample.feedback {
            case .pending, .cancelled: return .unknown
            case .discarded: continue
            case .untimed: return sample.end == nil ? .unknown : .untimed(sample.id)
            case .received(let feedback):
                guard sample.end != nil, feedback.time >= occurred else { return .unknown }
                if feedback.source == .receipt {
                    return .receipt(sample.id, elapsed: feedback.time - occurred)
                }
                return .shown(
                    sample.id, latency: feedback.time - occurred,
                    source: feedback.source, uncertainty: feedback.uncertainty)
            }
        }
        return .unknown
    }
}
