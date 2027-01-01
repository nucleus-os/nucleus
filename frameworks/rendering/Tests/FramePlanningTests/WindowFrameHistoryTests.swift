import BitmeadowPresentation
import Testing

@Suite struct WindowFrameHistoryTests {
    typealias ID = WindowFrameProbe.ID
    typealias Event = WindowFrameProbe.Event

    private func id(_ serial: UInt64, _ window: UInt64 = 1) -> ID {
        ID(window: window, generation: 3, serial: serial)
    }

    private func submit(_ start: UInt64, target: UInt64) -> Event {
        var aimed = FrameTarget.immediate(target)
        aimed.callbackNanoseconds = start
        return .submitted(revision: 7, target: aimed, end: start + 4, renderer: 2)
    }

    private func shown(
        _ time: UInt64, output: UInt64 = 9, refresh: WindowFrameProbe.Refresh = .fixed(10),
        source: WindowFrameProbe.Source = .drawable
    ) -> Event {
        .presented(
            .init(time: time, source: source, output: output, refresh: refresh, uncertainty: 1))
    }

    @Test func earlyFeedbackKeepsTheWorkOfItsOwnSubmission() throws {
        var history = WindowFrameHistory(capacity: 2)
        var work = WindowFrameProbe.Work()
        work.compiled = 1
        work.planned = 108
        history.record(id(1), shown(100), run: 1, effects: [5])
        history.record(id(2), submit(105, target: 110), run: 1, effects: [6])
        history.record(
            id(1),
            .submitted(
                revision: 7, target: .immediate(100),
                end: 96, renderer: 2, work: work), run: 1, effects: [5])
        #expect(history.samples[id(1)]?.shown?.time == 100)
        #expect(history.samples[id(1)]?.work?.planned == 108)
        #expect(history.samples[id(2)]?.work == nil)
    }

    @Test func compositionCanFinishBeforeSubmissionReturns() {
        var history = WindowFrameHistory(capacity: 1)
        history.record(
            id(1), .retired(time: 90, success: true, composition: 40..<80), run: nil, effects: [])
        history.record(id(1), submit(95, target: 110), run: nil, effects: [])
        history.record(id(1), .retired(time: 100, success: false), run: nil, effects: [])
        #expect(history.samples[id(1)]?.retirement?.composition == 40..<80)
        #expect(history.samples[id(1)]?.retirement?.time == 90)
        #expect(history.samples[id(1)]?.shown == nil)
    }

    @Test func eachSubmissionUsesItsOwnDeadlineEvenIfDiscarded() throws {
        var history = WindowFrameHistory(capacity: 4)
        for (index, deadline) in [UInt64(108), 102, 99, nil].enumerated() {
            var aim = FrameTarget.immediate(110)
            aim.callbackNanoseconds = 100
            aim.deadlineNanoseconds = deadline
            let frame = id(UInt64(index))
            history.record(
                frame, .submitted(revision: 1, target: aim, end: 104, renderer: nil),
                run: 1, effects: [])
            history.record(frame, .discarded, run: 1, effects: [])
        }
        let frames = history.samples.values.sorted { $0.id.serial < $1.id.serial }
        #expect(frames.map(\.submissionMargin) == [4, -2, -5, nil])
        #expect(frames.map(\.submissionFraction) == [0.5, 2, nil, nil])
    }

    @Test func delayedCallbackMissesTwoSlotsWithoutIncreasingFrameTime() throws {
        var history = WindowFrameHistory(capacity: 8)
        for (serial, time) in [100, 110, 140, 150, 160, 170, 180].enumerated() {
            let moment = UInt64(time)
            let frame = id(UInt64(serial))
            let run: UInt64 = serial < 4 ? 1 : 2
            history.record(
                frame, submit(moment - 5, target: moment), run: run, effects: [])
            history.record(
                frame,
                shown(
                    moment, output: serial == 3 ? 10 : 9,
                    refresh: serial == 5 ? .variable : .fixed(10),
                    source: serial == 6 ? .receipt : .drawable),
                run: run, effects: [])
        }
        let samples = history.samples.values.sorted { $0.id.serial < $1.id.serial }
        #expect(samples.allSatisfy { $0.duration == 4 && $0.renderer == 2 })
        #expect(samples[1].missed(since: samples[0]) == 0)
        #expect(samples[1].presentationInterval(since: samples[0]) == 10)
        #expect(samples[2].presentationInterval(since: samples[1]) == 30)
        #expect(samples[1].presentationInterval(since: samples[2]) == nil)
        #expect(samples[3].presentationInterval(since: samples[2]) == nil)
        #expect(samples[4].presentationInterval(since: samples[2]) == nil)
        #expect(samples[5].presentationInterval(since: samples[4]) == nil)
        #expect(samples[6].presentationInterval(since: samples[4]) == nil)
        #expect(samples[2].missed(since: samples[1]) == 2)
        #expect(samples[3].missed(since: samples[2]) == nil)
        #expect(samples[4].missed(since: samples[2]) == nil)
        #expect(samples[5].missed(since: samples[4]) == nil)
        #expect(samples[5].targetError == nil)
        #expect(samples[6].shown == nil)
    }

    @Test func firstShowingNeedsTheEffectEvenWhenRevisionsMatch() throws {
        var history = WindowFrameHistory(capacity: 8)
        for serial: UInt64 in 1...5 {
            history.record(
                id(serial), submit(10 * serial, target: 10 * serial + 5),
                run: nil, effects: serial == 2 ? [] : [5, 6])
        }
        history.record(id(1), .discarded, run: nil, effects: [])
        history.record(id(1), shown(15), run: nil, effects: [])
        history.record(id(2), shown(25), run: nil, effects: [])
        history.record(id(3), .retired(time: 34, success: true), run: nil, effects: [])
        history.record(id(4), shown(45), run: nil, effects: [])
        guard case .unknown = history.response(window: 1, effect: 5, occurred: 8) else {
            Issue.record("An earlier submission still owes feedback")
            return
        }
        history.record(id(3), shown(35, source: .estimated), run: nil, effects: [])
        for effect: UInt64 in [5, 6] {
            guard
                case .shown(let key, let duration, .estimated, 1) = history.response(
                    window: 1, effect: effect, occurred: effect)
            else { Issue.record("Expected both effects on the replacement"); return }
            #expect(key == id(3))
            #expect(duration == 35 - effect)
        }
        guard case .noEffect = history.response(window: 1, effect: nil, occurred: 42),
            case .unknown = history.response(window: 2, effect: 5, occurred: 8),
            case .unknown = history.response(window: 1, effect: 5, occurred: 36)
        else { Issue.record("Unrelated input was attributed"); return }
    }

    @Test func anEarlyReceiptAndATruncatedTraceCannotProvePresentation() throws {
        var history = WindowFrameHistory(capacity: 1)
        history.record(id(1), shown(20, source: .receipt), run: nil, effects: [5])
        guard case .unknown = history.response(window: 1, effect: 5, occurred: 8) else {
            Issue.record("The submission is still pending")
            return
        }
        history.record(id(1), submit(10, target: 15), run: nil, effects: [5])
        let response = history.response(window: 1, effect: 5, occurred: 8)
        guard case .receipt(let frame, 12) = response else {
            Issue.record("A receipt cannot prove visibility")
            return
        }
        #expect(frame == id(1))
        let sample = try #require(history.samples[id(1)])
        #expect(sample.duration == 4)
        #expect(sample.shown == nil)
        history.record(id(2), shown(40), run: nil, effects: [])
        #expect(history.samples.count == 1)
        #expect(history.lostEvents == 1)
        guard case .unknown = history.response(window: 1, effect: 5, occurred: 8) else {
            Issue.record("An incomplete history cannot establish first completion")
            return
        }
    }

    @Test func laterVisibilityCannotDateAnUntimedFrame() {
        var history = WindowFrameHistory(capacity: 2)
        history.record(id(1), .untimed, run: nil, effects: [5])
        guard case .unknown = history.response(window: 1, effect: 5, occurred: 8) else {
            Issue.record("The submission is still pending")
            return
        }
        for serial: UInt64 in 1...2 {
            history.record(
                id(serial), submit(serial * 10, target: serial * 10 + 5), run: nil, effects: [5])
        }
        history.record(id(2), shown(25), run: nil, effects: [])
        guard case .untimed(id(1)) = history.response(window: 1, effect: 5, occurred: 8) else {
            Issue.record("The first frame can have shown before the second")
            return
        }
    }

    @Test func laterVisibilityCannotRedateAReceipt() {
        var history = WindowFrameHistory(capacity: 3)
        for serial: UInt64 in 1...3 {
            history.record(
                id(serial), submit(serial * 10, target: serial * 10 + 5), run: nil, effects: [5])
        }
        history.record(id(1), .discarded, run: nil, effects: [])
        history.record(id(2), shown(25, source: .receipt), run: nil, effects: [])
        history.record(id(3), shown(35), run: nil, effects: [])
        let response = history.response(window: 1, effect: 5, occurred: 8)
        guard case .receipt(let frame, 17) = response else {
            Issue.record("Expected completion without a presentation date")
            return
        }
        #expect(frame == id(2))
    }
}
