import Drm
package import CompositorServer

/// Client synchronization through the render node clients allocate on. It
/// opens the node for itself: syncobj handles belong to one open file, and
/// the renderer needs none of them.
@MainActor
package final class DrmClientSynchronization: ClientSynchronization {
    private let device: DrmDeviceLifetime

    /// Nil when `renderNode` cannot be opened.
    package init?(renderNode: String) {
        guard let device = DrmDeviceLifetime(openingNode: renderNode) else { return nil }
        self.device = device
    }

    package func importTimeline(fd: Int32) -> (any ClientTimeline)? {
        DrmSyncobjTimeline(device: device, importing: fd)
    }

    package func readinessDescriptor(dmabufPlane planeFD: Int32, deadlineNs: UInt64) -> Int32? {
        guard
            let fd = DmaBufSync.exportSyncFile(dmabufFd: planeFD, flags: DmaBufSync.read)?
                .release()
        else { return nil }
        _ = DmaBufSync.setDeadline(syncFile: fd, deadlineNs)
        return fd
    }
}

extension DrmSyncobjTimeline: ClientTimeline {
    package func signal(point: UInt64) {
        DrmSyncPoint(timeline: self, point: point).signal()
    }

    package func fence(at point: UInt64) -> RenderDescriptor? {
        DrmSyncPoint(timeline: self, point: point).exportSyncFile()
            .map { RenderDescriptor(adopting: $0) }
    }

    package func readinessDescriptor(point: UInt64, deadlineNs: UInt64) -> Int32? {
        let point = DrmSyncPoint(timeline: self, point: point)
        point.setDeadline(deadlineNs)
        return point.signalDescriptor()?.release()
    }
}
