//
// The GBM device over a DRM descriptor (`GbmDeviceLifetime`, which retains
// Drm's `DrmDeviceLifetime`) and GBM buffer objects (`GbmBuffer`),
// each retaining its parent.

import CompositorDrmC
internal import BitmeadowSynchronization
import Drm

/// Owns a `gbm_device` over a DRM descriptor it retains. Every buffer object
/// retains this, so the GBM device ends after the last of them.
///
/// The renderer allocates its buffers here while the display allocates cursors
/// and either lets buffers go. GBM promises nothing about calls from several
/// threads, so each that allocates or frees on the device goes by itself.
@safe final class GbmDeviceLifetime: Sendable {
    private nonisolated(unsafe) let handle: OpaquePointer
    private let allocator = Lock<Void>(())
    let drm: DrmDeviceLifetime

    init?(drm: DrmDeviceLifetime) {
        guard let device = unsafe gbm_create_device(drm.fileDescriptor) else { return nil }
        unsafe self.handle = device
        self.drm = drm
    }

    /// The buffer object `allocate` makes on this device, or nil when it
    /// makes none.
    func makeBuffer(_ allocate: (OpaquePointer) -> OpaquePointer?) -> GbmBuffer? {
        nonisolated(unsafe) var created: OpaquePointer?
        allocator.withLock { _ in unsafe created = allocate(handle) }
        return unsafe created.map { unsafe GbmBuffer(adopting: $0, device: self) }
    }

    fileprivate func destroy(_ bo: OpaquePointer) {
        nonisolated(unsafe) let bo = unsafe bo
        allocator.withLock { _ in unsafe gbm_bo_destroy(bo) }
    }

    /// Backend name (e.g. "drm") for diagnostics, or nil if unavailable.
    var backendName: String? {
        guard let name = unsafe gbm_device_get_backend_name(handle) else { return nil }
        return unsafe String(cString: name)
    }

    deinit { unsafe gbm_device_destroy(handle) }
}

/// Owns a `gbm_bo` and retains the GBM device it was allocated on.
///
/// The handle never changes, and any thread can release the buffer. Writing
/// or mapping its memory is up to the one owner that does.
@safe final class GbmBuffer: Sendable {
    nonisolated(unsafe) let handle: OpaquePointer
    let device: GbmDeviceLifetime

    /// Adopt `bo`, which `device` allocated.
    fileprivate init(adopting bo: OpaquePointer, device: GbmDeviceLifetime) {
        unsafe self.handle = bo
        self.device = device
    }

    deinit { unsafe device.destroy(handle) }
}
