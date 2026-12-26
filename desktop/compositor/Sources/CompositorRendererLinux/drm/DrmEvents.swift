// The display thread drains standard DRM events and private image records
// together. A record may arrive on either side of ordinary completion.
//
// The DRM file carries integer commit identities across asynchronous work.
// Only the synchronous event drain borrows a Swift object.

import CompositorDrmC
import Glibc

/// A page-flip / vblank completion drained from the DRM fd.
struct DrmPageFlipEvent: Sendable, Equatable {
    var timestampNs: UInt64
    var sequence: UInt32
    var crtcId: UInt32
}

/// One allocator per display device, shared across all binding generations.
/// Only its display thread issues commits. Never recycle a failed attempt.
final class DrmCommitIDs {
    private var next: UInt64 = 1

    func issue() -> UInt64 {
        defer { next += 1 }
        return next
    }
}

private func drmPageFlipTrampoline(
    _ owner: UnsafeMutableRawPointer?,
    _ cookie: UInt64,
    _ timestampNs: UInt64,
    _ sequence: UInt32,
    _ crtcId: UInt32
) {
    guard let owner = unsafe owner else { return }
    let device = unsafe Unmanaged<DRMDisplayDevice>.fromOpaque(owner).takeUnretainedValue()
    device.receivedFlip(
        cookie: cookie,
        event: DrmPageFlipEvent(timestampNs: timestampNs, sequence: sequence, crtcId: crtcId))
}

/// Account for event space separately from client feedback. A late event
/// can still settle its reservation after its feedback deadline.
struct DrmImageRequests {
    private var pending: [(id: UInt64, expiry: UInt64)] = []
    private(set) var requested = 0
    private(set) var projected = 0
    private(set) var noClock = 0
    private(set) var noStart = 0
    private(set) var unsupported = 0
    private(set) var applyFailed = 0
    private(set) var rasterMiss = 0

    var outstanding: Int { pending.count }
    var expired: Int {
        requested - projected - noClock - noStart - unsupported - applyFailed - rasterMiss
            - outstanding
    }

    mutating func hasRoom(now: UInt64) -> Bool {
        pending.removeAll { $0.expiry <= now }
        return pending.count < 6
    }

    mutating func accepted(_ id: UInt64, now: UInt64) {
        requested += 1
        pending.append((id, now + 100_000_000))
    }

    mutating func receive(_ image: nucleus_drm_image, crtc: UInt32, now: UInt64) -> Bool {
        guard image.crtc == crtc,
            let index = pending.firstIndex(where: { $0.id == image.cookie })
        else { return false }
        guard now < pending[index].expiry else {
            pending.remove(at: index)
            return false
        }
        switch image.status {
        case 1:
            guard image.changed == 1, image.observed == 1, image.begun != 0,
                image.raster != 0, image.active_ns != 0, image.error_ns <= 250_000
            else { return false }
            projected += 1
        case 2: noStart += 1
        case 3: unsupported += 1
        case 4: applyFailed += 1
        case 5: rasterMiss += 1
        case 6: noClock += 1
        default: return false
        }
        pending.remove(at: index)
        return true
    }
}

/// One binding, one commit in flight. Only values survive completion.
/// Cursor reports stay in sequence even when an image result is late.
struct DrmVisibility {
    private enum Evidence {
        case waiting, unavailable, projection(UInt64, ScanoutPhase.Image)
    }

    private struct Entry {
        let flip: ScanoutFlip
        let receipt: UInt64
        var evidence: Evidence
        var cursors: [DisplayReport] = []
    }

    private var requested: UInt64?
    private var early: Evidence = .waiting
    private var completed: [Entry] = []
    private var depth = 0
    private var previousNs: UInt64 = 0
    private static let limitNs: UInt64 = 50_000_000

    /// ABI 1 attributes a single primary, whether composed or direct.
    /// A primary observation cannot establish the overlay's visibility.
    mutating func request(_ id: UInt64, covered: Bool) {
        requested = covered ? nil : id
        early = .waiting
    }

    // DrmImageRequests has already checked the binding, masks and clock error.
    mutating func observe(_ image: nucleus_drm_image, now: UInt64) {
        let evidence: Evidence =
            image.status == 1
            ? .projection(image.active_ns, .init(raster: image.raster, errorNs: image.error_ns))
            : .unavailable
        if requested == image.cookie {
            early = evidence
        } else if let index = completed.firstIndex(where: { $0.flip.submissionID == image.cookie }),
            case .waiting = completed[index].evidence,
            now < completed[index].receipt + Self.limitNs
        {
            completed[index].evidence = evidence
        }
    }

    mutating func complete(_ flip: ScanoutFlip, receipt: UInt64) {
        let evidence: Evidence =
            requested == flip.submissionID && !flip.variableRefresh ? early : .unavailable
        requested = nil
        completed.append(Entry(flip: flip, receipt: receipt, evidence: evidence))
        depth += 1
    }

    mutating func cursor(_ event: DisplayReport, now: UInt64, report: (DisplayReport) -> Void) {
        guard !completed.isEmpty else {
            report(event)
            return
        }
        completed[completed.count - 1].cursors.append(event)
        depth += 1
        drain(now: now, report: report)
    }

    /// Return the next absolute wake. Bound missing evidence by time and
    /// depth even if the kernel never sends another event.
    @discardableResult
    mutating func drain(now: UInt64, retiring: Bool = false, report: (DisplayReport) -> Void)
        -> UInt64?
    {
        while let entry = completed.first {
            let flip = entry.flip
            let deadline = entry.receipt + Self.limitNs
            let canWait = !retiring && depth < 8 && now < deadline
            var time = ScanoutFlip.Time(
                timestampNs: max(previousNs, entry.receipt), sequence: flip.time.sequence,
                refreshCount: nil, isVblank: false)
            switch entry.evidence {
            case .waiting:
                if canWait { return deadline }
            case .projection(let active, let image):
                let error = image.errorNs
                if !flip.variableRefresh, active >= flip.readyNs, active > previousNs,
                    active <= deadline - error
                {
                    if active + error <= now {
                        time = ScanoutFlip.Time(
                            timestampNs: active, sequence: flip.time.sequence, refreshCount: nil,
                            image: image)
                    } else if canWait {
                        return active + error
                    }
                }
            case .unavailable: break
            }
            completed.removeFirst()
            depth -= 1 + entry.cursors.count
            previousNs = time.timestampNs
            report(.visible(flip, time))
            for cursor in entry.cursors { report(cursor) }
        }
        return nil
    }
}

private func drmImageTrampoline(_ owner: UnsafeMutableRawPointer?, _ image: nucleus_drm_image) {
    guard let owner = unsafe owner else { return }
    let device = unsafe Unmanaged<DRMDisplayDevice>.fromOpaque(owner).takeUnretainedValue()
    device.receivedImage(image)
}

/// The display thread lends its owner only for the synchronous drain.
private func drmSequenceTrampoline(
    _ owner: UnsafeMutableRawPointer?, _ cookie: UInt64, _ sequence: UInt64, _ ns: UInt64
) {
    guard let owner = unsafe owner else { return }
    let device = unsafe Unmanaged<DRMDisplayDevice>.fromOpaque(owner).takeUnretainedValue()
    device.receivedSequence(cookie: cookie, sequence: sequence, timestampNs: ns)
}

/// Only the owner of the device reads its descriptor.
enum DrmEventPump {
    /// Dispatch events by cookie. Never waits. Returns false once the device has no
    /// more to say, as one that was unplugged does.
    static func drain(fd: Int32, owner: DRMDisplayDevice) -> Bool {
        var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard unsafe poll(&ready, 1, 0) > 0 else { return true }
        guard ready.revents & Int16(POLLIN) != 0 else { return false }
        // A read would wait on an empty blocking descriptor.
        let result = withExtendedLifetime(owner) {
            unsafe nucleus_drm_handle_event(
                fd, drmPageFlipTrampoline, Unmanaged.passUnretained(owner).toOpaque(),
                drmImageTrampoline, drmSequenceTrampoline)
        }
        guard result != 0 else { return true }
        let code = rendererErrno()
        return code == EINTR || code == EAGAIN
    }
}
