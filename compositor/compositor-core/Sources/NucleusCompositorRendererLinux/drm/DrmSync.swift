// DRM explicit-sync owners and the DMA-BUF sync-file façade.
//
//   - `FenceFd` — a sync_file (or out-fence) file descriptor, closed on `deinit`,
//     `release()`d to hand the raw fd to another owner (the reactor, the seat)
//     without closing.
//   - `DrmSyncobjTimeline` — a client's imported syncobj timeline, which
//     retains the DRM device and destroys its handle with its last reference;
//     `DrmSyncPoint` retains its timeline.
//   - `DmaBufSync` — the `nucleus_drm_dmabuf_{export,import}_sync_file` façade
//     wraps the `_IOWR`/`_IOW`
//     request numbers Swift can't fold).

#if canImport(Glibc)
import Glibc
#endif
import NucleusCompositorDrmC

// MARK: - Fence fd owner

/// Owns a sync_file / fence file descriptor and closes it on destruction.
struct FenceFd: ~Copyable {
    private(set) var fd: Int32

    init(owning fd: Int32) {
        self.fd = fd
    }

    var isValid: Bool { fd >= 0 }

    /// Relinquish the fd without closing it, ending this owner.
    consuming func release() -> Int32 {
        let taken = fd
        discard self
        return taken
    }

    deinit {
        if fd >= 0 { close(fd) }
    }
}

// MARK: - Client syncobj timelines

/// A client's DRM syncobj timeline, imported on the device that samples its
/// buffers. It retains the device and destroys the handle with its last
/// reference; every sync point on it retains it.
@MainActor
@safe package final class DrmSyncobjTimeline {
    let device: DrmDeviceLifetime
    let handle: UInt32

    /// Import the timeline `fd` names. The caller keeps `fd`.
    init?(device: DrmDeviceLifetime, importing fd: Int32) {
        var handle: UInt32 = 0
        guard fd >= 0,
            unsafe drmSyncobjFDToHandle(device.fileDescriptor, fd, &handle) == 0,
            handle != 0
        else { return nil }
        self.device = device
        self.handle = handle
    }

    isolated deinit {
        _ = drmSyncobjDestroy(device.fileDescriptor, handle)
    }
}

/// A point on a client's syncobj timeline: an acquire point the renderer waits
/// for, or a release point it signals.
@MainActor
package struct DrmSyncPoint {
    package let timeline: DrmSyncobjTimeline
    package let point: UInt64

    package init(timeline: DrmSyncobjTimeline, point: UInt64) {
        self.timeline = timeline
        self.point = point
    }

    /// Signal the point.
    func signal() {
        var handle = timeline.handle
        var point = point
        _ = unsafe drmSyncobjTimelineSignal(timeline.device.fileDescriptor, &handle, &point, 1)
    }

    /// The point's fence as a sync_file, or nil when it has none yet.
    func exportSyncFile() -> Int32? {
        let descriptor = timeline.device.fileDescriptor
        var temporary: UInt32 = 0
        guard unsafe drmSyncobjCreate(descriptor, 0, &temporary) == 0, temporary != 0
        else { return nil }
        defer { _ = drmSyncobjDestroy(descriptor, temporary) }
        guard
            drmSyncobjTransfer(descriptor, temporary, 0, timeline.handle, point, 0) == 0
        else { return nil }
        var fd: Int32 = -1
        guard unsafe drmSyncobjExportSyncFile(descriptor, temporary, &fd) == 0, fd >= 0
        else { return nil }
        return fd
    }
}

// MARK: - DMA-BUF implicit sync

/// The kernel DMA-BUF implicit-sync ioctls, through the NucleusCompositorDrmC façade.
enum DmaBufSync {
    /// `DMA_BUF_SYNC_*` access-direction flags (mirrored — the kernel header
    /// macros, used to tag the export/import direction).
    static let read: UInt32 = 1 << 0
    static let write: UInt32 = 2 << 0
    static let readWrite: UInt32 = read | write

    /// Export a sync_file fd from a DMA-BUF's implicit reservation. `flags`
    /// selects the access direction.
    static func exportSyncFile(dmabufFd: Int32, flags: UInt32 = read) -> FenceFd? {
        let fd = nucleus_drm_dmabuf_export_sync_file(dmabufFd, flags)
        guard fd >= 0 else { return nil }
        return FenceFd(owning: fd)
    }

    /// Attach a sync_file fence to a DMA-BUF's implicit reservation. The caller
    /// keeps ownership of `syncFd`. Returns true on success.
    static func importSyncFile(dmabufFd: Int32, flags: UInt32, syncFd: Int32) -> Bool {
        nucleus_drm_dmabuf_import_sync_file(dmabufFd, flags, syncFd) == 0
    }
}
