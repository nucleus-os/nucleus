import CompositorDisplayPlanning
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

    /// One binding's completions, on a clock whose timestamps need no
    /// conversion.
    private struct Completions {
        var state = DrmPresentationEventState()
        var timeline = RefreshTimeline(refreshNs: 10)

        mutating func complete(
            datedNs: UInt64, sequence: UInt32 = 7, acceptedNs: UInt64, receivedNs: UInt64,
            timing: DrmDisplayAdmission.Timing = .flip, isFrame: Bool = true
        ) -> ScanoutFlip.Time {
            state.complete(
                DrmPageFlipEvent(timestampNs: datedNs, sequence: sequence, crtcId: 2),
                clock: DrmPresentationClock(kernelUsesMonotonic: true), acceptedNs: acceptedNs,
                receivedNs: receivedNs, timing: timing, isFrame: isFrame, on: &timeline)
        }
    }

    @Test func completionOnlyNeverInfersARefreshFromAPlausibleDateOrCount() {
        let samples: [(UInt64, UInt32)] = [
            (105, 0), (115, 7), (115, 8), (0, 9), (145, 9), (.max, 10),
        ]
        for variable in [false, true] {
            var output = Completions(timeline: .init(refreshNs: 10, isVariable: variable))
            for (index, sample) in samples.enumerated() {
                let accepted = UInt64(100 + 10 * index)
                let time = output.complete(
                    datedNs: sample.0, sequence: sample.1, acceptedNs: accepted,
                    receivedNs: accepted + 8, timing: .completion, isFrame: index != 1)
                #expect(output.state.rejection == .completionOnly)
                #expect(time.timestampNs == accepted + 8)
                #expect(!time.isVblank && time.refreshCount == nil)
                #expect(time.sequence == UInt64(index + 1))
                #expect(output.timeline.revision == time.sequence)
                #expect(output.timeline.refreshedNs == nil)
                #expect(output.timeline.takenNs == nil)
                #expect(output.timeline.frameRefresh(reachedAt: accepted + 9) == nil)
            }
        }
    }

    /// A completion whose date is unusable still completes its commit. It says
    /// when the display heard of it, never when the last good date predicts
    /// that it shows, which may lie ahead.
    @Test func unusableDatesCompleteAtTheirReceipt() {
        var output = Completions()
        let first = output.complete(datedNs: 0, acceptedNs: 90, receivedNs: 98)
        #expect(output.state.rejection == .missing)
        #expect(first.timestampNs == 98)
        #expect(!first.isVblank)

        let samples: [(UInt64, DrmPresentationEventState.Rejection)] = [
            (105, .none), (0, .missing), (119, .beforeCommit), (999, .future), (145, .none),
        ]
        for (index, sample) in samples.enumerated() {
            let accepted = UInt64(100 + 10 * index)
            let time = output.complete(
                datedNs: sample.0, sequence: UInt32(index + 10), acceptedNs: accepted,
                receivedNs: accepted + (sample.1 == .none ? 8 : 2))
            #expect(output.state.rejection == sample.1)
            #expect(time.sequence == UInt64(index + 2))
            #expect(time.isVblank == (sample.1 == .none))
            #expect(time.timestampNs == accepted + (sample.1 == .none ? 5 : 2))
            #expect(output.timeline.takenNs == accepted + 5)
            #expect(time.refreshCount == (sample.1 == .none ? UInt64(index + 10) : nil))
            #expect(output.timeline.refreshedNs == (index == 4 ? 145 : 105))
        }
    }

    /// The kernel dates a refresh at its first visible line, and its event comes
    /// in the blanking before that. A date further ahead is no refresh of the
    /// commit's.
    @Test func aDateWithinTheBlankingAheadTellsWhenTheCommitShows() {
        var output = Completions()
        let shown = output.complete(datedNs: 110, acceptedNs: 104, receivedNs: 109)
        #expect(output.state.rejection == .none)
        #expect(shown.timestampNs == 110 && shown.isVblank)
        #expect(output.timeline.refreshedNs == 110 && output.timeline.takenNs == 110)

        let astray = output.complete(datedNs: 126, sequence: 8, acceptedNs: 114, receivedNs: 119)
        #expect(output.state.rejection == .future)
        #expect(astray.timestampNs == 119 && !astray.isVblank)
        #expect(output.timeline.refreshedNs == 110 && output.timeline.takenNs == 120)
    }

    /// NVIDIA's driver dates a completion with the refresh before the one that
    /// shows the commit. The date moves the timeline, and claims no
    /// presentation and no retrace count.
    @Test func aCompletionDatedBeforeItsRefreshPredictsTheOneThatShowsIt() {
        var output = Completions()
        let frame = output.complete(
            datedNs: 100, acceptedNs: 104, receivedNs: 105, timing: .image)
        #expect(output.state.rejection == .refreshBefore)
        #expect(frame.timestampNs == 105)
        #expect(!frame.isVblank)
        #expect(frame.refreshCount == nil)
        #expect(output.timeline.refreshedNs == 100)
        #expect(output.timeline.takenNs == 110)

        // The cursor plane alone, in the same refresh.
        let cursor = output.complete(
            datedNs: 100, acceptedNs: 108, receivedNs: 109, timing: .image, isFrame: false)
        #expect(cursor.sequence == frame.sequence + 1)
        #expect(cursor.timestampNs == 109)
        #expect(output.timeline.takenNs == 110)

        // A date from before the refresh that preceded the commit is another's.
        let stale = output.complete(
            datedNs: 100, acceptedNs: 134, receivedNs: 135, timing: .image)
        #expect(output.state.rejection == .beforeCommit)
        #expect(stale.timestampNs == 135)
        #expect(output.timeline.refreshedNs == 100)
        #expect(output.timeline.takenNs == 140)
    }

    @Test func zeroSequenceWithEarlyIntervalsRemainsUncounted() {
        var output = Completions()
        var stamp: UInt64 = 0
        for gap: UInt64 in [8_000_000_000, 4_722_000, 5_235_000, 8_333_000, 8_335_000] {
            stamp += gap
            let time = output.complete(
                datedNs: stamp, sequence: 0, acceptedNs: stamp - 60_000,
                receivedNs: stamp + 10_000)
            #expect(time.timestampNs == stamp)
            #expect(time.refreshCount == nil)
            #expect(output.state.rejection == .none)
        }
    }

    @Test func flipOrderIsIndependentOfMissingSkippedAndWrappingRetraces() {
        var output = Completions()
        let counts: [UInt32] = [0, 0, 0, .max - 9, .max, 0, 3, 0, 3, 2, 4]
        let wrap = UInt64(UInt32.max) + 1
        let expected: [UInt64?] = [
            nil, nil, nil, wrap - 10, wrap - 1, wrap, wrap + 3, nil, nil, nil, wrap + 4,
        ]
        for (index, count) in counts.enumerated() {
            let order = UInt64(index + 1)
            let time = output.complete(
                datedNs: order * 1_000, sequence: count, acceptedNs: order * 1_000 - 1,
                receivedNs: order * 1_000 + 1)
            #expect(time.sequence == order)
            #expect(time.refreshCount == expected[index])
        }
    }
}
