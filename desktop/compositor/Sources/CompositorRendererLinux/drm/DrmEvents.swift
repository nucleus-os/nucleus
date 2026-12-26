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

/// Shadow observations retain only identities. Expire on demand so that
/// missing results never wake an idle output or consume all event space.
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
