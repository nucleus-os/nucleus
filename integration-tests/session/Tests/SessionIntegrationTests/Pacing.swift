import Foundation
import ControlProtocol
import BitmeadowPresentation
import SessionTestSupport
import Testing

extension TestSession {
    /// Once `output` is quiet, run `trigger`, then judge the animation it
    /// starts on `output`, from the first frame after it until the output
    /// goes quiet.
    func expectAnimation(
        output: OutputID, label: String, trigger: () async throws -> Void
    ) async throws {
        let refresh = try #require(try frames().first { $0.output == output }?.refreshNanoseconds)
        // A frame still finishing an earlier motion would count as this
        // animation's first.
        try await awaitQuiet(output, quiet: Double(refresh) * 10 / 1e9)
        let before = try pacingRecord(output)
        let recorder = TestEventRecorder(client)
        try await recorder.awaitWatching()
        try await trigger()
        // Quiet: no frame for ten refreshes.
        let quiet = Double(refresh) * 10 / 1e9
        let deadline = Date().addingTimeInterval(5)
        var lastCount = -1
        var lastChange = Date()
        while Date() < deadline {
            let count = recorder.events.filter {
                $0.kind == .framePresented && $0.output == output
            }.count
            if count != lastCount {
                lastCount = count
                lastChange = Date()
            } else if count > 0, Date().timeIntervalSince(lastChange) > quiet {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        let events = recorder.stop()
        let presentations = events.compactMap { event -> ControlPresentation? in
            guard event.kind == .framePresented, event.output == output else { return nil }
            return event.presentation
        }
        let first = presentations.map(\.presentationNanoseconds).min()
        judge(
            presentations, refresh: refresh, record: try pacingRecord(output).since(before),
            label: label,
            timeline: SessionTests.timeline(
                events.filter { $0.output == nil || $0.output == output }, from: first ?? 0))
    }

    /// Judge the frames of one motion: it shows in steps, and none waited
    /// on a pipeline compile. On the machine's own display the output also
    /// presented at every refresh but at most one, and missed at most one
    /// deadline, unless `pacing` is false.
    ///
    /// The clock leads each vblank by the slowest composition of the last
    /// second; a frame whose CPU and GPU time both spike past it misses one
    /// vblank, which no reactive schedule prevents on a GPU whose completion
    /// varies by milliseconds between frames. Stutter is what the motion
    /// must not show: more than one refresh skipped. A refresh whose frame
    /// changed nothing, as at the end of a fade, presents nothing and is no
    /// skip.
    func judge(
        _ motion: [ControlPresentation], refresh: UInt64, record: PacingRecord, label: String,
        timeline: String, pacing: Bool = true
    ) {
        let presented = motion.map(\.presentationNanoseconds).sorted()
        #expect(presented.count >= 2, "\(label): \(presented.count) frames; \(timeline)")
        let compiled = motion.reduce(0) { $0 + ($1.composition?.compiledPipelines ?? 0) }
        #expect(
            compiled == 0, "\(label): frames waited on \(compiled) pipeline compiles; \(timeline)")
        guard pacing, Self.measures else { return }
        let gaps = zip(presented.dropFirst(), presented).map { $0 - $1 }
        let longest = gaps.max() ?? 0
        // The refreshes each gap spans past the first, to the nearest one.
        let skips = gaps.reduce(0) { $0 + max(1, ($1 + refresh / 2) / refresh) - 1 }
        #expect(
            skips <= 1 + record.unchanged,
            "\(label): the output skipped \(skips) refreshes, \(record.unchanged) of them unchanged, longest gap \(longest / 1_000) µs at a \(refresh / 1_000) µs refresh over \(presented.count) frames; \(timeline)"
        )
        #expect(record.missed <= 1, "\(label): \(record.missed) missed deadlines; \(timeline)")
    }

    /// How `output`'s frames have kept to its refreshes so far.
    func pacingRecord(_ output: OutputID) throws -> PacingRecord {
        let frames = try #require(try frames().first { $0.output == output })
        return PacingRecord(missed: frames.missedDeadlines, unchanged: frames.unchangedFrames)
    }
}

struct PacingRecord {
    /// Frames presented a refresh or more late.
    var missed: UInt64
    /// Refreshes whose frame changed nothing, so nothing was presented.
    var unchanged: UInt64

    func since(_ earlier: PacingRecord) -> PacingRecord {
        PacingRecord(missed: missed - earlier.missed, unchanged: unchanged - earlier.unchanged)
    }
}

extension SessionTests {
    /// Each event at its presentation, in milliseconds from `origin`; a
    /// composed frame also with its deadline on the same scale, how late its
    /// composition started after it, and how long its scene, render, and GPU
    /// work took.
    static func timeline(_ events: [ControlEvent], from origin: UInt64) -> String {
        events.map { event -> String in
            guard let presentation = event.presentation else {
                return "\(event.kind.rawValue)@-"
            }
            let ms = { (from: UInt64, to: UInt64) in
                String(format: "%.1f", (Double(to) - Double(from)) / 1e6)
            }
            var text = "\(event.kind.rawValue)@\(ms(origin, presentation.presentationNanoseconds))"
            if let composition = presentation.composition {
                text += "[due \(ms(origin, composition.scheduledNanoseconds))"
                text +=
                    " late \(ms(composition.scheduledNanoseconds, composition.startNanoseconds))"
                if composition.compiledPipelines > 0 {
                    text += " compiled \(composition.compiledPipelines)"
                }
                if let scene = composition.sceneNanoseconds {
                    text += " scene \(ms(composition.startNanoseconds, scene))"
                    if let commit = composition.commitNanoseconds {
                        text += " render \(ms(scene, commit))"
                        if let ready = composition.readyNanoseconds, ready > commit {
                            text += " gpu \(ms(commit, ready))"
                        }
                    }
                }
                text += "]"
            }
            return text
        }.joined(separator: " ")
    }
}
