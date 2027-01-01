import BitmeadowPresentation
import Testing

#if os(macOS)
@testable import ApplePresentation
#else
@testable import BitmeadowWindowClientWayland
#endif

/// Drive the native clocks and feedback conversions from one script. The
/// stepped clock knows the slots even when the platform cannot certify them.
@Suite struct WindowFrameTimingTests {
    typealias Probe = WindowFrameProbe
    private let period: UInt64 = 10_000_000

    private func id(_ serial: UInt64) -> Probe.ID {
        .init(window: 1, generation: 3, serial: serial)
    }

    private func submission(_ slot: UInt64, variable: Bool = false) -> Probe.Event {
        let time = slot * period
        let start = time - 5_000_000
        #if os(macOS)
        var target = FrameTarget(
            presentation: Double(time) / 1e9, deadline: Double(time - 1_000_000) / 1e9,
            previous: time - period)
        #else
        var grid = PresentationGrid()
        grid.presented(at: time - period, refreshNanoseconds: period, variableRate: variable)
        var target = grid.target(tickedAt: start)
        #endif
        target.callbackNanoseconds = start
        return .submitted(
            revision: 7, target: target, end: start + 4_000_000, renderer: 2_000_000)
    }

    private func feedback(
        _ time: UInt64, output: UInt64 = 9, variable: Bool = false
    ) -> Probe.Event {
        #if os(macOS)
        return MetalLayerPresenter.feedback(
            Double(time) / 1e9, display: output, refresh: variable ? .variable : .fixed(period))
        #else
        return .presented(
            BitmeadowSurfaceFrameClock.evidence(
                time: time, output: output, sequence: variable ? 0 : time / period,
                refresh: period, hardwareClock: true, fixed: !variable, variable: variable))
        #endif
    }

    @Test func delayedTickMigrationAndRateChange() throws {
        var native = WindowFrameHistory(capacity: 5)
        var stepped = WindowFrameHistory(capacity: 5)
        for (index, slot) in [10, 11, 14, 15, 16].enumerated() {
            let key = id(UInt64(index))
            let variable = index == 4
            let event = submission(UInt64(slot), variable: variable)
            let time = UInt64(slot) * period + (variable ? 200_000 : 0)
            let result = feedback(time, output: index < 3 ? 9 : 10, variable: variable)
            native.record(key, event, run: 1, effects: [])
            native.record(key, result, run: 1, effects: [])
            let sample = try #require(native.samples[key])
            let shown = try #require(sample.shown)
            #expect(shown.time == time)
            #expect(shown.output == (index < 3 ? 9 : 10))
            #expect(shown.uncertainty == nil)
            #expect(sample.duration == 4_000_000)
            #expect(sample.target?.presentationNanoseconds == UInt64(slot) * period)
            #expect(sample.renderer == 2_000_000)
            // Supply only the synthetic clock's independently known error.
            // Never attach this bound to a native timestamp in production.
            let exact = Probe.Presentation(
                time: shown.time, source: shown.source, output: shown.output,
                refresh: shown.refresh, uncertainty: 0)
            stepped.record(key, event, run: 1, effects: [])
            stepped.record(key, .presented(exact), run: 1, effects: [])
        }
        let samples = stepped.samples.values.sorted { $0.id.serial < $1.id.serial }
        #expect(samples[1].missed(since: samples[0]) == 0)
        #expect(samples[2].missed(since: samples[1]) == 2)
        #expect(samples[3].missed(since: samples[2]) == nil)
        #expect(samples[4].missed(since: samples[3]) == nil)
        let previous = try #require(native.samples[id(1)])
        let late = try #require(native.samples[id(2)])
        #if os(macOS)
        #expect(late.missed(since: previous) == nil)
        #expect(samples[4].targetError == 200_000)
        #else
        #expect(late.missed(since: previous) == 2)
        #expect(samples[4].targetError == nil)
        #endif
    }

    @Test func replacementCarriesTwoEffectsPastUnrelatedWork() throws {
        var history = WindowFrameHistory(capacity: 4)
        for serial: UInt64 in 1...4 {
            history.record(
                id(serial), submission(9 + serial), run: nil,
                effects: serial == 2 ? [] : [1, 2])
        }
        history.record(id(1), .discarded, run: nil, effects: [])
        history.record(id(2), feedback(11 * period), run: nil, effects: [])
        history.record(id(3), .retired(time: 12 * period, success: true), run: nil, effects: [])
        history.record(id(4), feedback(13 * period), run: nil, effects: [])
        guard case .unknown = history.response(window: 1, effect: 1, occurred: 9 * period)
        else { Issue.record("Retirement cannot establish first presentation"); return }
        history.record(id(3), feedback(12 * period), run: nil, effects: [])
        for marker: UInt64 in [1, 2] {
            let time = 9 * period + marker
            guard
                case .shown(let first, let duration, let source, nil) = history.response(
                    window: 1, effect: marker, occurred: time)
            else { Issue.record("Missing visible effect"); return }
            #expect(first == id(3))
            #expect(duration == 12 * period - time)
            #if os(macOS)
            #expect(source == .drawable)
            #else
            #expect(source == .hardwareClock)
            #endif
        }
    }

    #if os(macOS)
    @Test func aDrawableWithoutATimeIsNotTakenForLost() {
        var history = WindowFrameHistory(capacity: 1)
        history.record(id(1), submission(10), run: nil, effects: [1])
        history.record(id(1), feedback(0), run: nil, effects: [])
        guard case .untimed(id(1)) = history.response(window: 1, effect: 1, occurred: 9 * period)
        else { Issue.record("Expected a frame without a time"); return }
    }
    #endif

    @Test func completionAloneLeavesVisibilityUnresolved() {
        var history = WindowFrameHistory(capacity: 1)
        history.record(id(1), submission(10), run: nil, effects: [1])
        #if os(macOS)
        // Metal can retire commands while the drawable is still pending.
        let event = Probe.Event.retired(time: 10 * period, success: true)
        #else
        let event = Probe.Event.presented(
            BitmeadowSurfaceFrameClock.evidence(
                time: 10 * period, output: 9, sequence: 0, refresh: 0,
                hardwareClock: false, fixed: false, variable: false))
        #endif
        history.record(id(1), event, run: nil, effects: [])
        #expect(history.samples[id(1)]?.shown == nil)
        let response = history.response(window: 1, effect: 1, occurred: 9 * period)
        #if os(macOS)
        guard case .unknown = response else { Issue.record("Retirement settled input"); return }
        #else
        guard case .receipt(let frame, let elapsed) = response else {
            Issue.record("Expected time to receipt only")
            return
        }
        #expect(frame == id(1) && elapsed == period)
        #endif
    }
}
