// DRM explicit synchronization and the DMA-BUF sync-file ioctls.
//
//   - `FenceFd` owns a sync_file descriptor.
//   - `DrmSyncobjTimeline` is a syncobj timeline on a DRM device, created
//     here or imported from another process; `DrmSyncPoint` is a point on
//     it, and retains it.
//   - `DmaBufSync` moves fences in and out of a DMA-BUF's implicit
//     reservation.

#if os(Linux)
import Glibc
import NucleusDrmC

// MARK: - Fence fd owner

/// Owns a sync_file or fence descriptor and closes it on destruction.
package struct FenceFd: ~Copyable {
    package private(set) var fd: Int32

    package init(owning fd: Int32) {
        self.fd = fd
    }

    package var isValid: Bool { fd >= 0 }

    /// Relinquish the descriptor without closing it, ending this owner.
    package consuming func release() -> Int32 {
        let taken = fd
        discard self
        return taken
    }

    deinit {
        if fd >= 0 { close(fd) }
    }
}

// MARK: - Syncobj timelines

/// A DRM syncobj timeline on a device. It retains the device and destroys
/// its handle with its last reference; every sync point on it retains it.
@MainActor
@safe package final class DrmSyncobjTimeline {
    package let device: DrmDeviceLifetime
    package let handle: UInt32

    /// Import the timeline another process exported as `fd`. The caller
    /// keeps `fd`.
    package init?(device: DrmDeviceLifetime, importing fd: Int32) {
        var handle: UInt32 = 0
        guard fd >= 0,
            unsafe drmSyncobjFDToHandle(device.fileDescriptor, fd, &handle) == 0,
            handle != 0
        else { return nil }
        self.device = device
        self.handle = handle
    }

    /// Create a timeline with no point signaled.
    package init?(creatingOn device: DrmDeviceLifetime) {
        var handle: UInt32 = 0
        guard unsafe drmSyncobjCreate(device.fileDescriptor, 0, &handle) == 0, handle != 0
        else { return nil }
        self.device = device
        self.handle = handle
    }

    isolated deinit {
        _ = drmSyncobjDestroy(device.fileDescriptor, handle)
    }

    /// A descriptor another process imports the timeline from; the caller
    /// owns it.
    package func exportDescriptor() -> FenceFd? {
        var fd: Int32 = -1
        guard unsafe drmSyncobjHandleToFD(device.fileDescriptor, handle, &fd) == 0, fd >= 0
        else { return nil }
        return FenceFd(owning: fd)
    }

    /// The latest point signaled on the timeline.
    package var signaledPoint: UInt64 {
        var handle = handle
        var point: UInt64 = 0
        guard unsafe drmSyncobjQuery2(device.fileDescriptor, &handle, &point, 1, 0) == 0
        else { return 0 }
        return point
    }
}

/// A point on a syncobj timeline: an acquire point a consumer waits for
/// before reading a buffer, or a release point the consumer signals when it
/// is done.
@MainActor
package struct DrmSyncPoint {
    package let timeline: DrmSyncobjTimeline
    package let point: UInt64

    package init(timeline: DrmSyncobjTimeline, point: UInt64) {
        self.timeline = timeline
        self.point = point
    }

    /// Whether `other` names the same point on the same timeline.
    package func isSame(as other: DrmSyncPoint) -> Bool {
        timeline === other.timeline && point == other.point
    }

    /// Signal the point now.
    package func signal() {
        var handle = timeline.handle
        var point = point
        _ = unsafe drmSyncobjTimelineSignal(timeline.device.fileDescriptor, &handle, &point, 1)
    }

    /// Whether the point has signaled. A point no fence has reached yet has
    /// not.
    package var isSignaled: Bool { timeline.signaledPoint >= point }

    /// The point's fence as a sync_file, or nil when it has none yet.
    package func exportSyncFile() -> Int32? {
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

    /// Make the point signal with the fence of the sync_file `fd`. The
    /// caller keeps `fd`.
    package func importSyncFile(_ fd: Int32) -> Bool {
        let descriptor = timeline.device.fileDescriptor
        var temporary: UInt32 = 0
        guard fd >= 0, unsafe drmSyncobjCreate(descriptor, 0, &temporary) == 0, temporary != 0
        else { return false }
        defer { _ = drmSyncobjDestroy(descriptor, temporary) }
        return drmSyncobjImportSyncFile(descriptor, temporary, fd) == 0
            && drmSyncobjTransfer(descriptor, timeline.handle, point, temporary, 0, 0) == 0
    }

    /// Ask the point's fence to signal by `deadlineNs` on `CLOCK_MONOTONIC`,
    /// so a driver that implements fence deadlines raises its clocks to meet
    /// it. A point no fence has reached yet takes none.
    package func setDeadline(_ deadlineNs: UInt64) {
        _ = nucleus_drm_syncobj_set_deadline(
            timeline.device.fileDescriptor, timeline.handle, point, deadlineNs)
    }

    /// An eventfd that becomes readable once the point signals, including a
    /// point no fence has reached yet; the caller owns it.
    package func signalDescriptor() -> FenceFd? {
        let event = nucleus_drm_eventfd()
        guard event >= 0 else { return nil }
        guard
            drmSyncobjEventfd(timeline.device.fileDescriptor, timeline.handle, point, event, 0)
                == 0
        else {
            close(event)
            return nil
        }
        return FenceFd(owning: event)
    }
}

// MARK: - DMA-BUF implicit sync

/// The kernel DMA-BUF implicit-sync ioctls.
package enum DmaBufSync {
    /// `DMA_BUF_SYNC_*` access-direction flags.
    package static let read: UInt32 = 1 << 0
    package static let write: UInt32 = 2 << 0
    package static let readWrite: UInt32 = read | write

    /// Export a sync_file from a DMA-BUF's implicit reservation for the
    /// access direction `flags`.
    package static func exportSyncFile(dmabufFd: Int32, flags: UInt32 = read) -> FenceFd? {
        let fd = nucleus_drm_dmabuf_export_sync_file(dmabufFd, flags)
        guard fd >= 0 else { return nil }
        return FenceFd(owning: fd)
    }

    /// Ask the fences of the sync_file `fd` to signal by `deadlineNs` on
    /// `CLOCK_MONOTONIC`, so a driver that implements fence deadlines raises
    /// its clocks to meet it.
    package static func setDeadline(syncFile fd: Int32, _ deadlineNs: UInt64) {
        _ = nucleus_drm_sync_file_set_deadline(fd, deadlineNs)
    }

    /// Attach a sync_file fence to a DMA-BUF's implicit reservation. The
    /// caller keeps `syncFd`.
    package static func importSyncFile(dmabufFd: Int32, flags: UInt32, syncFd: Int32) -> Bool {
        nucleus_drm_dmabuf_import_sync_file(dmabufFd, flags, syncFd) == 0
    }
}
#endif
