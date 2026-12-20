// A KMS framebuffer id is created from a buffer's plane handles and removed with
// `drmModeRmFB`. `DrmFramebuffer` retains the DRM device and the object that
// owns those handles, so the framebuffer is removed before the handles close
// and before the descriptor does, whatever order its holders release in.

import Drm
import CompositorDrmC
import Glibc

/// Why the display device refused a buffer handle or framebuffer.
struct DrmRefusal: Error, Equatable {
    /// The errno the ioctl failed with.
    let code: Int32

    /// Whether the buffer can never become this device's framebuffer, as
    /// opposed to the device lacking room for it now.
    var isIncompatible: Bool { code == EINVAL || code == ERANGE || code == EOPNOTSUPP }
}

/// Owns a KMS framebuffer id, removing it when released, on any thread.
@safe final class DrmFramebuffer: Sendable {
    static let explicitModifierFlags = UInt32(DRM_MODE_FB_MODIFIERS)

    let device: DrmDeviceLifetime
    let id: UInt32
    let width: UInt32
    let height: UInt32
    let pixelFormat: UInt32
    /// What owns the GEM handles the framebuffer references: a GBM buffer or
    /// a client buffer's imported handles.
    private let handleOwner: any Sendable

    /// Create a framebuffer with explicit per-plane modifiers
    /// (`drmModeAddFB2WithModifiers` with `DRM_MODE_FB_MODIFIERS`). Up to 4
    /// planes.
    init(
        device: DrmDeviceLifetime,
        handleOwner: any Sendable,
        width: UInt32,
        height: UInt32,
        pixelFormat: UInt32,
        handles: [UInt32],
        pitches: [UInt32],
        offsets: [UInt32],
        modifiers: [UInt64]
    ) throws(DrmRefusal) {
        let h = Self.fourPlane(handles)
        let p = Self.fourPlane(pitches)
        let o = Self.fourPlane(offsets)
        let m = Self.fourPlane64(modifiers)
        var id: UInt32 = 0
        // libdrm returns the negated errno.
        let rc = unsafe drmModeAddFB2WithModifiers(
            device.fileDescriptor, width, height, pixelFormat, h, p, o, m, &id,
            Self.explicitModifierFlags)
        guard rc == 0, id != 0 else { throw DrmRefusal(code: rc < 0 ? -rc : EINVAL) }
        self.device = device
        self.handleOwner = handleOwner
        self.id = id
        self.width = width
        self.height = height
        self.pixelFormat = pixelFormat
    }

    deinit {
        _ = drmModeRmFB(device.fileDescriptor, id)
    }

    /// Pad/truncate to libdrm's fixed 4-plane array.
    private static func fourPlane(_ values: [UInt32]) -> [UInt32] {
        (0..<4).map { $0 < values.count ? values[$0] : 0 }
    }

    private static func fourPlane64(_ values: [UInt64]) -> [UInt64] {
        (0..<4).map { $0 < values.count ? values[$0] : 0 }
    }
}
