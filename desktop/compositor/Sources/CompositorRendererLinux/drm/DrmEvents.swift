// Swift DRM page-flip / vblank event drain over real libdrm.
//
// The thread the display device lives on waits for the DRM descriptor. Once it
// is readable, Swift drains it through libdrm's `drmHandleEvent` via the
// CompositorDrmC façade and applies each page-flip completion at once.
//
// libdrm's `drmEventContext` callbacks are bare C function pointers that can't
// capture context, so the per-output context travels as the atomic commit's
// `user_data`: a `DrmPageFlipToken` whose opaque pointer is set on the commit
// and recovered here. The façade routes every completion to one
// `@convention(c)` trampoline; the trampoline decodes the token and invokes its
// handler with (timestamp, sequence, crtc_id).

import CompositorDrmC
import Glibc

/// A page-flip / vblank completion drained from the DRM fd.
struct DrmPageFlipEvent: Sendable, Equatable {
    var timestampNs: UInt64
    var sequence: UInt32
    var crtcId: UInt32
}

/// Per-output context carried as an atomic commit's `user_data` and recovered on
/// flip completion. Ownership is a borrowed handoff: `commitUserData()` does not
/// add an ARC retain. The owning output keeps the token alive while attached, and
/// the `DRMDisplayDevice` keeps those of replaced bindings until it ends, after
/// which nothing drains the descriptor. That lifetime barrier is what makes late
/// kernel callbacks safe; retired tokens must never be trimmed before it.
final class DrmPageFlipToken {
    let onFlip: (DrmPageFlipEvent) -> Void

    init(onFlip: @escaping (DrmPageFlipEvent) -> Void) {
        self.onFlip = onFlip
    }

    func commitUserData() -> UnsafeMutableRawPointer {
        unsafe Unmanaged.passUnretained(self).toOpaque()
    }
}

/// The `@convention(c)` trampoline libdrm calls for each completion. Decodes the
/// commit's `user_data` back into the runtime-owned `DrmPageFlipToken` and
/// dispatches. A nil `user_data`
/// (commit without a token) is ignored. Top-level + non-capturing so it is usable
/// as a C function pointer.
func drmPageFlipTrampoline(
    _ userData: UnsafeMutableRawPointer?,
    _ timestampNs: UInt64,
    _ sequence: UInt32,
    _ crtcId: UInt32
) {
    guard let userData = unsafe userData else { return }
    let token = unsafe Unmanaged<DrmPageFlipToken>
        .fromOpaque(userData).takeUnretainedValue()
    token.onFlip(DrmPageFlipEvent(timestampNs: timestampNs, sequence: sequence, crtcId: crtcId))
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
    /// Dispatch every pending page-flip completion, each through its commit's
    /// `DrmPageFlipToken`. Never waits. Returns false once the device has no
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
