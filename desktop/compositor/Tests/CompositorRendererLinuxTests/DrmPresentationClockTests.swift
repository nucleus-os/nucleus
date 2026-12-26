import Glibc
import Testing

@testable import CompositorRendererLinux

@Suite struct DrmPresentationClockTests {
    @Test func realtimeConversionHandlesBothClockOffsets() {
        #expect(
            DrmPresentationClock.convertRealtimeToMonotonic(
                1_000, monotonicNowNs: 5_000, realtimeNowNs: 4_000) == 2_000)
        #expect(
            DrmPresentationClock.convertRealtimeToMonotonic(
                5_000, monotonicNowNs: 4_000, realtimeNowNs: 5_000) == 4_000)
        #expect(
            DrmPresentationClock.convertRealtimeToMonotonic(
                500, monotonicNowNs: 4_000, realtimeNowNs: 5_000) == nil)
    }

    @Test func sequenceExtendsAcrossUInt32Wrap() {
        var extender = DrmSequenceExtender()
        #expect(extender.extend(UInt32.max - 1) == UInt64(UInt32.max - 1))
        #expect(extender.extend(UInt32.max) == UInt64(UInt32.max))
        #expect(extender.extend(0) == UInt64(UInt32.max) + 1)
        #expect(extender.extend(1) == UInt64(UInt32.max) + 2)
    }

    @Test func duplicateAndBackwardSequencesAreRejectedWithoutPoisoningState() {
        var extender = DrmSequenceExtender()
        #expect(extender.extend(100) == 100)
        #expect(extender.extend(100) == nil)
        #expect(extender.extend(99) == nil)
        #expect(extender.extend(101) == 101)
    }

    @Test func cursorAcknowledgmentAdvancesOnlyCommitOrder() {
        var state = DrmPresentationEventState()
        let clock = DrmPresentationClock(kernelUsesMonotonic: true)
        let cursor = state.acknowledgeCursor(receivedNs: 120)
        #expect(cursor.sequence == 1)
        #expect(cursor.timestampNs == 120)
        #expect(!cursor.isVblank)
        #expect(cursor.refreshCount == nil)
        #expect(state.rejection == .cursorAcknowledgment)
        let next = state.complete(
            DrmPageFlipEvent(timestampNs: 135, sequence: 7, crtcId: 2),
            clock: clock, acceptedNs: 125, receivedNs: 140)
        #expect(next.sequence == 2)
        #expect(next.refreshCount == 7)
        #expect(next.isVblank)
    }

    @Test func invalidTimingStillCompletesExactlyOnceAndRecovers() {
        var state = DrmPresentationEventState()
        let clock = DrmPresentationClock(kernelUsesMonotonic: true)
        let samples: [(UInt64, DrmPresentationEventState.Rejection)] = [
            (105, .none), (105, .repeated), (99, .regressed), (0, .missing),
            (139, .beforeCommit), (999, .future), (165, .none),
        ]
        for (index, sample) in samples.enumerated() {
            let start = UInt64(100 + 10 * index)
            let event = DrmPageFlipEvent(
                timestampNs: sample.0, sequence: UInt32(index + 10), crtcId: 2)
            let time = state.complete(
                event, clock: clock, acceptedNs: start, receivedNs: start + 8)
            #expect(state.rejection == sample.1)
            #expect(time.sequence == UInt64(index + 1))
            #expect(time.isVblank == (sample.1 == .none))
            #expect(time.timestampNs == (sample.1 == .none ? sample.0 : start + 8))
            #expect(time.refreshCount == (sample.1 == .none ? UInt64(index + 10) : nil))
        }
    }

    @Test func uncountedCompletionCannotSeedPhaseOrCorruptWrap() {
        var state = DrmPresentationEventState()
        let clock = DrmPresentationClock(kernelUsesMonotonic: true, zeroSequenceIsEstimate: true)
        for (index, count) in [UInt32(0), .max, 0, 1].enumerated() {
            let start = UInt64(100 + 10 * index)
            let time = state.complete(
                DrmPageFlipEvent(timestampNs: start + 2, sequence: count, crtcId: 2),
                clock: clock, acceptedNs: start, receivedNs: start + 5)
            #expect(time.sequence == UInt64(index + 1))
            if count == 0 {
                #expect(state.rejection == .uncountedEstimate)
                #expect(!time.isVblank)
                #expect(time.timestampNs == start + 5)
                #expect(time.refreshCount == nil)
            } else {
                #expect(state.rejection == .none)
                #expect(time.isVblank)
                #expect(time.refreshCount == UInt64(UInt32.max) + UInt64(index - 1))
            }
        }
    }

    @Test func zeroSequenceWithEarlyIntervalsRemainsUncounted() {
        var state = DrmPresentationEventState()
        let clock = DrmPresentationClock(kernelUsesMonotonic: true)
        var stamp: UInt64 = 0
        for gap: UInt64 in [8_000_000_000, 4_722_000, 5_235_000, 8_333_000, 8_335_000] {
            stamp += gap
            let event = DrmPageFlipEvent(timestampNs: stamp, sequence: 0, crtcId: 2)
            let time = state.complete(
                event, clock: clock, acceptedNs: stamp - 60_000, receivedNs: stamp + 10_000)
            #expect(time.timestampNs == stamp)
            #expect(time.refreshCount == nil)
            #expect(state.rejection == .none)
        }
    }

    @Test func flipOrderIsIndependentOfMissingSkippedAndWrappingRetraces() {
        var state = DrmPresentationEventState()
        let clock = DrmPresentationClock(kernelUsesMonotonic: true)
        let counts: [UInt32] = [0, 0, 0, .max - 9, .max, 0, 3, 0, 3, 2, 4]
        let wrap = UInt64(UInt32.max) + 1
        let expected: [UInt64?] = [
            nil, nil, nil, wrap - 10, wrap - 1, wrap, wrap + 3, nil, nil, nil, wrap + 4,
        ]
        for (index, count) in counts.enumerated() {
            let order = UInt64(index + 1)
            let event = DrmPageFlipEvent(timestampNs: order * 1_000, sequence: count, crtcId: 2)
            let time = state.complete(
                event, clock: clock, acceptedNs: order * 1_000 - 1, receivedNs: order * 1_000 + 1)
            #expect(time.sequence == order)
            #expect(time.refreshCount == expected[index])
        }
    }

    @Test func probesAreBoundedAndIndependentPerBinding() {
        var unsupported = DrmRetraceProbe()
        var active = DrmRetraceProbe()
        let first = DrmRetraceProbe.Sample(active: true, count: 700, timestampNs: 1_000)
        unsupported.observe(first, error: EOPNOTSUPP, nowNs: 1_010)
        #expect(unsupported.state == .unsupported)
        #expect(!unsupported.needsSample)
        active.observe(.init(active: false, count: 0, timestampNs: 0), error: 0, nowNs: 999)
        #expect(active.state == .inactive)
        active.observe(first, error: 0, nowNs: 1_010)
        #expect(active.state == .candidate)
        active.observe(.init(active: true, count: 703, timestampNs: 4_000), error: 0, nowNs: 4_010)
        #expect(active.state == .advancing)
        #expect(!active.needsSample)
        var stalled = DrmRetraceProbe()
        for _ in 0..<5 { stalled.observe(first, error: 0, nowNs: 1_010) }
        #expect(stalled.state == .stale)
        #expect(stalled.attempts == 3)
        #expect(!stalled.needsSample)
    }
}
