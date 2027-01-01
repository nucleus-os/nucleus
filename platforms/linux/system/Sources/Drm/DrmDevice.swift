// The DRM device descriptor every GPU-sharing object retains.

#if os(Linux)
import Glibc
import DrmC

/// Owns a DRM device descriptor. Every object that issues ioctls on it (the
/// GBM device, framebuffers, GEM handle tables, syncobj timelines, KMS
/// outputs) retains this, so the descriptor closes after the last of them,
/// whatever order they release in. A session's primary node closes through
/// the seat that opened it. The kernel takes ioctls on one descriptor from
/// any thread.
@safe package final class DrmDeviceLifetime: Sendable {
    package let fileDescriptor: Int32
    private let closeDescriptor: @Sendable (Int32) -> Void

    /// Adopt `fileDescriptor`; `close` ends it once nothing retains this, on
    /// the thread that released the last reference.
    package init(adopting fileDescriptor: Int32, close: @escaping @Sendable (Int32) -> Void) {
        self.fileDescriptor = fileDescriptor
        self.closeDescriptor = close
    }

    /// Open the DRM node at `path`, closing it with `close(2)`.
    package convenience init?(openingNode path: String) {
        let opened = path.withCString { unsafe bitmeadow_drm_open_device($0) }
        guard opened >= 0 else { return nil }
        self.init(adopting: opened) { Glibc.close($0) }
    }

    /// Open the render node of the DRM device `deviceID`, the `dev_t` DMA-BUF
    /// feedback names it by, closing it with `close(2)`.
    package convenience init?(renderNodeOf deviceID: UInt64) {
        let opened = bitmeadow_drm_open_render_node(deviceID)
        guard opened >= 0 else { return nil }
        self.init(adopting: opened) { Glibc.close($0) }
    }

    /// Canonicalize primary and render node feedback before matching Vulkan.
    package var deviceID: UInt64? {
        var info = stat()
        guard unsafe fstat(fileDescriptor, &info) == 0 else { return nil }
        return UInt64(info.st_rdev)
    }

    package func matches(_ id: UInt64) -> Bool {
        guard let deviceID else { return false }
        return id == deviceID || DrmDeviceLifetime(renderNodeOf: id)?.deviceID == deviceID
    }

    deinit { closeDescriptor(fileDescriptor) }
}
#endif
