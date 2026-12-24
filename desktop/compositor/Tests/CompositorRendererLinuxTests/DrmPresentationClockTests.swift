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

    @Test func eventStateRejectsBackwardTimeAndPreservesLastGoodSample() {
        var state = DrmPresentationEventState()
        let clock = DrmPresentationClock(kernelUsesMonotonic: true)
        #expect(
            state.accept(
                DrmPageFlipEvent(timestampNs: 1_000, sequence: 10, crtcId: 2),
                clock: clock)?.refreshCount == 10)
        #expect(
            state.accept(
                DrmPageFlipEvent(timestampNs: 999, sequence: 11, crtcId: 2),
                clock: clock) == nil)
        let accepted = state.accept(
            DrmPageFlipEvent(timestampNs: 1_001, sequence: 11, crtcId: 2),
            clock: clock)
        #expect(accepted?.refreshCount == 11)
        #expect(accepted?.sequence == 2)
        #expect(accepted?.timestampNs == 1_001)
    }

    @Test func zeroSequenceEventsUseTimestampOrderedFallback() {
        var state = DrmPresentationEventState()
        let clock = DrmPresentationClock(kernelUsesMonotonic: true)
        #expect(
            state.accept(
                DrmPageFlipEvent(timestampNs: 1_000, sequence: 0, crtcId: 2),
                clock: clock)?.sequence == 1)
        #expect(
            state.accept(
                DrmPageFlipEvent(timestampNs: 1_100, sequence: 0, crtcId: 2),
                clock: clock)?.sequence == 2)
        #expect(
            state.accept(
                DrmPageFlipEvent(timestampNs: 1_100, sequence: 0, crtcId: 2),
                clock: clock) == nil)
        #expect(
            state.accept(
                DrmPageFlipEvent(timestampNs: 1_050, sequence: 0, crtcId: 2),
                clock: clock) == nil)
        #expect(
            state.accept(
                DrmPageFlipEvent(timestampNs: 1_200, sequence: 0, crtcId: 2),
                clock: clock)?.sequence == 3)
    }

    @Test func flipOrderIsIndependentOfMissingSkippedAndWrappingRetraces() throws {
        var state = DrmPresentationEventState()
        let clock = DrmPresentationClock(kernelUsesMonotonic: true)
        let counts: [UInt32] = [0, 0, 0, .max - 9, .max, 0, 3, 0, 4]
        let wrap = UInt64(UInt32.max) + 1
        let expected: [UInt64?] = [
            nil, nil, nil, wrap - 10, wrap - 1, wrap, wrap + 3, nil, wrap + 4,
        ]
        for (index, count) in counts.enumerated() {
            let order = UInt64(index + 1)
            let event = DrmPageFlipEvent(timestampNs: order * 1_000, sequence: count, crtcId: 2)
            let accepted = state.accept(event, clock: clock)
            let time = try #require(accepted)
            #expect(time.sequence == order)
            #expect(time.refreshCount == expected[index])
        }
    }
}
