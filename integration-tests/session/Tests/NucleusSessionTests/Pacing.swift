import Foundation
import NucleusControlProtocol
import NucleusPresentation
import NucleusSessionTestSupport
import Testing

extension TestSession {
    /// Once `output` is quiet, run `trigger`, then check the animation it
    /// starts on `output`: from the first frame after it until the output
    /// goes quiet, the output presented at every refresh but at most one,
    /// missed at most one deadline, and waited on no pipeline compile.
    func expectPacing(
        output: OutputID, label: String, trigger: () async throws -> Void
    ) async throws {
        let refresh = try #require(try frames().first { $0.output == output }?.refreshNanoseconds)
        // A frame still finishing an earlier motion would count as this
        // animation's first.
        try await awaitQuiet(output, quiet: Double(refresh) * 10 / 1e9)
        let missedBefore = try missedDeadlines(output)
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
        let presented = presentations.map(\.presentationNanoseconds).sorted()
        let timeline = SessionTests.timeline(
            events.filter { $0.output == nil || $0.output == output },
            from: presented.first ?? 0)
        #expect(presented.count >= 6, "\(label): \(presented.count) frames; \(timeline)")
        let gaps = zip(presented.dropFirst(), presented).map { $0 - $1 }
        let longest = gaps.max() ?? 0
        let skips = gaps.filter { $0 > refresh * 3 / 2 }.count
        #expect(
            longest <= refresh * 5 / 2 && skips <= 1,
            "\(label): the output skipped refreshes \(skips) times, longest gap \(longest / 1_000) µs at a \(refresh / 1_000) µs refresh over \(presented.count) frames; \(timeline)"
        )
        let missed = try missedDeadlines(output) - missedBefore
        #expect(missed <= 1, "\(label): \(missed) missed deadlines; \(timeline)")
        let compiled = presentations.reduce(0) { $0 + ($1.composition?.compiledPipelines ?? 0) }
        #expect(compiled == 0, "\(label): frames waited on \(compiled) pipeline compiles")
    }

    /// Frames `output` has presented a refresh or more late.
    func missedDeadlines(_ output: OutputID) throws -> UInt64 {
        try #require(try frames().first { $0.output == output }?.missedDeadlines)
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
