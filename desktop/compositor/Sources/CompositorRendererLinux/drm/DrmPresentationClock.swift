internal import CompositorDisplayPlanning
import CompositorDrmC
import Glibc

/// Converts kernel DRM event timestamps to `CLOCK_MONOTONIC`, the one clock
/// domain Bitmeadow advertises to Wayland clients.
struct DrmPresentationClock: Sendable, Equatable {
    let kernelUsesMonotonic: Bool

    func normalize(_ kernelTimestampNs: UInt64) -> UInt64? {
        guard !kernelUsesMonotonic else { return kernelTimestampNs }
        var monotonic = timespec(tv_sec: 0, tv_nsec: 0)
        var realtime = timespec(tv_sec: 0, tv_nsec: 0)
        guard unsafe clock_gettime(CLOCK_MONOTONIC, &monotonic) == 0,
            unsafe clock_gettime(CLOCK_REALTIME, &realtime) == 0
        else { return nil }
        return Self.convertRealtimeToMonotonic(
            kernelTimestampNs,
            monotonicNowNs: Self.nanoseconds(monotonic),
            realtimeNowNs: Self.nanoseconds(realtime))
    }

    static func convertRealtimeToMonotonic(
        _ realtimeTimestampNs: UInt64,
        monotonicNowNs: UInt64,
        realtimeNowNs: UInt64
    ) -> UInt64? {
        if monotonicNowNs >= realtimeNowNs {
            let delta = monotonicNowNs - realtimeNowNs
            let result = realtimeTimestampNs.addingReportingOverflow(delta)
            return result.overflow ? nil : result.partialValue
        }
        let delta = realtimeNowNs - monotonicNowNs
        guard realtimeTimestampNs >= delta else { return nil }
        return realtimeTimestampNs - delta
    }

    private static func nanoseconds(_ value: timespec) -> UInt64 {
        UInt64(value.tv_sec) &* 1_000_000_000 &+ UInt64(value.tv_nsec)
    }
}

/// Extends a CRTC's wrapping 32-bit kernel sequence into an ordered 64-bit
/// sequence. Backward/duplicate samples that are not a wrap are rejected.
struct DrmSequenceExtender: Sendable, Equatable {
    private(set) var lastRaw: UInt32?
    private(set) var extended: UInt64 = 0

    mutating func extend(_ raw: UInt32) -> UInt64? {
        guard let lastRaw else {
            self.lastRaw = raw
            extended = UInt64(raw)
            return extended
        }
        let delta = raw &- lastRaw
        guard delta != 0, delta < 0x8000_0000 else { return nil }
        extended &+= UInt64(delta)
        self.lastRaw = raw
        return extended
    }
}

/// Only a matched commit reaches this state. A bad date loses timing
/// evidence, never the completion. Codes are consumed by frame-inspector.sql.
struct DrmPresentationEventState: Sendable, Equatable {
    enum Rejection: UInt64 {
        case none, missing, conversion, beforeCommit, future
        // Older traces use 5 to 9 for what no driver path reports any more.
        /// The driver dates completions with the refresh before the one that
        /// shows the commit, so the date tells no presentation.
        case refreshBefore = 10
        /// The driver supplies completion events without a usable refresh clock.
        case completionOnly = 11
    }

    private var retraces = DrmSequenceExtender()
    private var flips: UInt64 = 0
    private(set) var rejection = Rejection.none

    /// Every completion advances the binding. Only a trusted refresh can
    /// anchor prediction, and only a flip dated at presentation can report it.
    mutating func complete(
        _ raw: DrmPageFlipEvent, clock: DrmPresentationClock, acceptedNs: UInt64,
        receivedNs: UInt64, timing: DrmDisplayAdmission.Timing, isFrame: Bool,
        on timeline: inout RefreshTimeline
    ) -> ScanoutFlip.Time {
        flips += 1
        let datedBefore = timing == .image
        // The refresh before a commit's is at most one before its acceptance.
        let reachNs = datedBefore ? 2 &* timeline.refreshNs : 0
        // The kernel dates a refresh at its first visible line. The event of a
        // commit shown there comes in the blanking before it, which is shorter
        // than half a refresh.
        let aheadNs = datedBefore ? 0 : timeline.refreshNs / 2
        var datedNs: UInt64?
        if timing == .completion {
            rejection = .completionOnly
        } else if raw.timestampNs == 0 {
            rejection = .missing
        } else if let date = clock.normalize(raw.timestampNs) {
            if date > receivedNs &+ aheadNs {
                rejection = .future
            } else if date &+ reachNs < acceptedNs {
                rejection = .beforeCommit
            } else {
                rejection = datedBefore ? .refreshBefore : .none
                datedNs = date
            }
        } else {
            rejection = .conversion
        }
        timeline.completed(
            acceptedNs: acceptedNs, datedNs: datedNs, before: datedBefore, isFrame: isFrame)
        guard rejection == .none, let datedNs else {
            return .init(
                timestampNs: receivedNs, sequence: flips, refreshCount: nil, isVblank: false)
        }
        // A repeated or backward count supplies no MSC. It cannot erase
        // an independently usable event time. Zero can also be a real wrap.
        let unknown = raw.sequence == 0 && retraces.lastRaw == nil
        let count = unknown ? nil : retraces.extend(raw.sequence)
        return .init(timestampNs: datedNs, sequence: flips, refreshCount: count)
    }
}
