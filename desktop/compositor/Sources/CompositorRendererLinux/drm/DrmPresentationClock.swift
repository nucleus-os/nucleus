import Glibc

/// Converts kernel DRM event timestamps to `CLOCK_MONOTONIC`, the one clock
/// domain Nucleus advertises to Wayland clients.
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

struct DrmPresentationEventState: Sendable, Equatable {
    private var retraces = DrmSequenceExtender()
    private var lastTimestampNs: UInt64?
    private var flips: UInt64 = 0

    mutating func accept(
        _ raw: DrmPageFlipEvent,
        clock: DrmPresentationClock
    ) -> ScanoutFlip.Time? {
        guard let timestamp = clock.normalize(raw.timestampNs) else { return nil }
        if let lastTimestampNs, timestamp < lastTimestampNs { return nil }
        // A driver without a retrace counter sends zero on every flip.
        // Leave the extender unseeded until a counter appears. After that
        // a zero can be a genuine wrap through 2^32.
        let refreshCount: UInt64?
        if raw.sequence == 0 {
            guard timestamp != lastTimestampNs else { return nil }
            // A transient zero that cannot be a wrap leaves the last
            // known counter intact. The flip still completed.
            refreshCount = retraces.lastRaw == nil ? nil : retraces.extend(0)
        } else {
            guard let count = retraces.extend(raw.sequence) else { return nil }
            refreshCount = count
        }
        lastTimestampNs = timestamp
        flips += 1
        return ScanoutFlip.Time(timestampNs: timestamp, sequence: flips, refreshCount: refreshCount)
    }
}
