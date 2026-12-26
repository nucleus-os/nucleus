import CompositorDrmC
import Glibc

/// Converts kernel DRM event timestamps to `CLOCK_MONOTONIC`, the one clock
/// domain Nucleus advertises to Wayland clients.
struct DrmPresentationClock: Sendable, Equatable {
    let kernelUsesMonotonic: Bool
    var zeroSequenceIsEstimate = false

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

/// Only a matched commit reaches this state. A bad sample loses timing
/// evidence, never the completion. Codes are consumed by frame-inspector.sql.
struct DrmPresentationEventState: Sendable, Equatable {
    enum Rejection: UInt64 {
        case none, missing, conversion, beforeCommit, future, repeated, regressed, uncountedEstimate
        case cursorAcknowledgment
    }

    private var retraces = DrmSequenceExtender()
    private var lastTimestampNs: UInt64?
    private var flips: UInt64 = 0
    private(set) var rejection = Rejection.none

    /// NVIDIA's cursor channel has no image notifier. Even an in-window
    /// CRTC sample cannot associate this move with a retrace.
    mutating func acknowledgeCursor(receivedNs: UInt64) -> ScanoutFlip.Time {
        flips += 1
        rejection = .cursorAcknowledgment
        return .init(timestampNs: receivedNs, sequence: flips, refreshCount: nil, isVblank: false)
    }

    mutating func complete(
        _ raw: DrmPageFlipEvent, clock: DrmPresentationClock, acceptedNs: UInt64,
        receivedNs: UInt64
    ) -> ScanoutFlip.Time {
        flips += 1
        let normalized = clock.normalize(raw.timestampNs)
        if raw.timestampNs == 0 {
            rejection = .missing
        } else if clock.zeroSequenceIsEstimate && raw.sequence == 0 {
            // Also skip the ambiguous sample at wrap. The following count
            // extends from the last trusted value across the skipped zero.
            rejection = .uncountedEstimate
        } else if let timestamp = normalized {
            if timestamp > receivedNs {
                rejection = .future
            } else if let lastTimestampNs, timestamp <= lastTimestampNs {
                rejection = timestamp == lastTimestampNs ? .repeated : .regressed
            } else if timestamp < acceptedNs {
                rejection = .beforeCommit
            } else {
                rejection = .none
            }
        } else {
            rejection = .conversion
        }
        guard rejection == .none, let timestamp = normalized else {
            lastTimestampNs = receivedNs
            return .init(
                timestampNs: receivedNs, sequence: flips, refreshCount: nil, isVblank: false)
        }
        lastTimestampNs = timestamp
        // A repeated or backward count supplies no MSC. It cannot erase
        // an independently usable event time. Zero can also be a real wrap.
        let unknown = raw.sequence == 0 && retraces.lastRaw == nil
        let count = unknown ? nil : retraces.extend(raw.sequence)
        return .init(timestampNs: timestamp, sequence: flips, refreshCount: count)
    }
}

/// Renew expired fixed-refresh phase only on demand. Throttle attempts
/// independently of replies so a lost or refused request cannot spin.
struct DrmRefreshRequest {
    private var lastAttemptNs: UInt64?
    private(set) var pending: (cookie: UInt64, start: UInt64, target: UInt64)?

    mutating func demand(
        nowNs: UInt64, phaseNs: UInt64? = nil, cookie: UInt64, queue: () -> UInt64?
    ) {
        if let phaseNs, nowNs <= phaseNs || nowNs - phaseNs <= PlaneCursor.gridLifetimeNs {
            return
        }
        if let lastAttemptNs, nowNs >= lastAttemptNs,
            nowNs - lastAttemptNs <= PlaneCursor.gridLifetimeNs
        {
            return
        }
        lastAttemptNs = nowNs
        pending = nil
        if let target = queue() { pending = (cookie, nowNs, target) }
    }

    /// A sequence can jump across idle. It identifies the requested event,
    /// never the number of physical refreshes or the frame displayed.
    mutating func receive(
        cookie: UInt64, sequence: UInt64, timestampNs: UInt64, nowNs: UInt64, refreshNs: UInt64,
        blankNs: UInt64
    ) -> UInt64? {
        guard let request = pending, cookie == request.cookie else { return nil }
        pending = nil
        guard sequence != 0, sequence >= request.target, refreshNs > 0,
            timestampNs > request.start, nowNs >= request.start,
            (nowNs - request.start) / 2 < refreshNs
        else { return nil }
        if timestampNs > nowNs {
            guard timestampNs - nowNs <= blankNs else { return nil }
        } else if nowNs - timestampNs >= refreshNs {
            return nil
        }
        return timestampNs
    }
}

/// Probe only on demand after the first modeset has taken effect. A query
/// describes the CRTC now, never the identity of a completed flip.
struct DrmRetraceProbe {
    enum State: UInt64 {
        case unknown, unsupported, inactive, stale, candidate, advancing, failed
    }

    struct Sample {
        let active: Bool
        let count: UInt64
        let timestampNs: Int64
    }

    private(set) var state = State.unknown
    private(set) var attempts = 0
    private var previous: Sample?
    private(set) var sample: Sample?
    private(set) var error: Int32 = 0
    private(set) var queriedNs: UInt64 = 0

    var needsSample: Bool {
        attempts < 3 && state != .unsupported && state != .advancing
    }

    mutating func probe(fd: Int32, crtc: UInt32) {
        guard needsSample else { return }
        var value = drm_crtc_get_sequence()
        value.crtc_id = crtc
        // The synchronous ioctl borrows the kernel ABI record for this call.
        let result = unsafe nucleus_drm_get_sequence(fd, &value)
        let code = result == 0 ? 0 : rendererErrno()
        observe(
            Sample(
                active: value.active != 0, count: value.sequence, timestampNs: value.sequence_ns),
            error: code, nowNs: rendererMonotonicNowNs())
    }

    mutating func observe(_ value: Sample, error: Int32, nowNs: UInt64) {
        guard needsSample else { return }
        attempts += 1
        queriedNs = nowNs
        self.error = error
        sample = error == 0 ? value : nil
        if error != 0 {
            state = error == EOPNOTSUPP || error == ENOTTY ? .unsupported : .failed
            previous = nil
        } else if !value.active {
            state = .inactive
            previous = nil
        } else if value.timestampNs <= 0 || UInt64(value.timestampNs) > nowNs {
            state = .stale
            previous = nil
        } else {
            if let previous {
                let advanced = value.count > previous.count
                state = advanced && value.timestampNs > previous.timestampNs ? .advancing : .stale
            } else {
                state = .candidate
            }
            previous = value
        }
    }
}
