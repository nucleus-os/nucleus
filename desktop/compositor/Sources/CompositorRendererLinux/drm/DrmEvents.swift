// Swift DRM page-flip / vblank event drain over real libdrm.
//
// The thread the display device lives on waits for the DRM descriptor. Once it
// is readable, Swift drains it through libdrm's `drmHandleEvent` via the
// CompositorDrmC façade and applies each page-flip completion at once.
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

/// The display thread lends its owner only for the synchronous libdrm call.
private func drmSequenceTrampoline(
    _ owner: UnsafeMutableRawPointer?, _ cookie: UInt64, _ sequence: UInt64, _ ns: UInt64
) {
    guard let owner = unsafe owner else { return }
    let device = unsafe Unmanaged<DRMDisplayDevice>.fromOpaque(owner).takeUnretainedValue()
    device.receivedSequence(cookie: cookie, sequence: sequence, timestampNs: ns)
}

/// Drains DRM events from the device fd through libdrm. Only the owner of the
/// device calls it: libdrm runs the callbacks inside the call.
enum DrmEventPump {
    /// Dispatch events by cookie. Never waits. Returns false once the device has no
    /// more to say, as one that was unplugged does.
    static func drain(fd: Int32, owner: DRMDisplayDevice) -> Bool {
        var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard unsafe poll(&ready, 1, 0) > 0 else { return true }
        guard ready.revents & Int16(POLLIN) != 0 else { return false }
        // `drmHandleEvent` reads the descriptor and would wait on an empty one.
        let result = withExtendedLifetime(owner) {
            unsafe nucleus_drm_handle_event(
                fd, drmPageFlipTrampoline, Unmanaged.passUnretained(owner).toOpaque(),
                drmSequenceTrampoline)
        }
        guard result != 0 else { return true }
        let code = rendererErrno()
        return code == EINTR || code == EAGAIN
    }
}
