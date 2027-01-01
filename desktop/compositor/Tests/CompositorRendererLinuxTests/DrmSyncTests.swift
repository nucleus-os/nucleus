#if canImport(Glibc)
import Drm
import DrmC
import Glibc
#endif
import CompositorDrmC
import Testing

@testable import CompositorRendererLinux
@testable import Renderer

// `FenceFd` ownership (close on deinit, release hands off) and the DMA-BUF
// sync-flag constants are hardware-independent. The fixture's best-effort real
// syncobj round-trip on a render node (which asserted nothing) is dropped.
@Suite struct DrmSyncTests {
    /// Whether `fd` is still an open descriptor (fcntl F_GETFD succeeds).
    static func isOpen(_ fd: Int32) -> Bool {
        bitmeadow_drm_fd_is_open(fd) != 0
    }

    @Test func swiftImporterPreservesSyncSnapshotABI() {
        #expect(MemoryLayout<bitmeadow_drm_sync_file_snapshot>.size == 16)
        #expect(MemoryLayout<bitmeadow_drm_sync_file_snapshot>.stride == 16)
        #expect(MemoryLayout<bitmeadow_drm_sync_file_snapshot>.alignment == 8)
        #expect(
            MemoryLayout<bitmeadow_drm_sync_file_snapshot>.offset(
                of: \bitmeadow_drm_sync_file_snapshot.status) == 0)
        #expect(
            MemoryLayout<bitmeadow_drm_sync_file_snapshot>.offset(
                of: \bitmeadow_drm_sync_file_snapshot.fence_count) == 4)
        #expect(
            MemoryLayout<bitmeadow_drm_sync_file_snapshot>.offset(
                of: \bitmeadow_drm_sync_file_snapshot.latest_timestamp_ns) == 8)
    }

    @Test func fenceOwnership() {
        // FenceFd ownership over a real pipe fd (no DRM needed).
        var fds: [Int32] = [-1, -1]
        if unsafe pipe(&fds) == 0 {
            let readEnd = fds[0]
            let writeEnd = fds[1]
            close(writeEnd)
            // release() returns the same fd and does NOT close it.
            let fence = FenceFd(owning: readEnd)
            // FenceFd is move-only (~Copyable); read properties into Copyable locals
            // before #expect (the macro captures its expression, requiring Copyable).
            let fenceValid = fence.isValid
            #expect(fenceValid, "fence-valid")
            let raw = fence.release()
            #expect(raw == readEnd, "fence-release-returns-fd")
            #expect(Self.isOpen(raw), "fence-release-keeps-open")
            close(raw)
            // Do not probe the integer after close: another parallel test may
            // immediately reuse that descriptor number for an unrelated file.
        } else {
            Issue.record("pipe")
        }

        // An invalid fd owner reports not-valid (and its deinit no-ops).
        do {
            let invalid = FenceFd(owning: -1)
            let invalidValid = invalid.isValid
            #expect(!invalidValid, "fence-invalid-fd")
        }
    }

    @Test func dmaBufSyncFlags() {
        // DMA-BUF sync-direction flags.
        #expect(DmaBufSync.readWrite == (DmaBufSync.read | DmaBufSync.write), "dmabuf-flags")
    }

    @Test func syncFileSnapshotRejectsNonSyncFileDescriptors() {
        var fds: [Int32] = [-1, -1]
        guard unsafe pipe(&fds) == 0 else {
            Issue.record("pipe")
            return
        }
        defer {
            close(fds[0])
            close(fds[1])
        }
        var snapshot = bitmeadow_drm_sync_file_snapshot()
        let snapshotResult = unsafe bitmeadow_drm_get_sync_file_snapshot(
            fds[0], &snapshot)
        #expect(snapshotResult == -1)
        #expect(snapshot.status == 0)
        #expect(snapshot.fence_count == 0)
        #expect(snapshot.latest_timestamp_ns == 0)
    }
}

/// Syncobj timelines across two openings of the render node, as between an
/// application and the compositor: one creates and exports a timeline, the
/// other imports it, and points signaled on either side are seen on both.
@MainActor
@Suite struct DrmSyncobjTimelineTests {
    private static func renderNodes() throws -> (DrmDeviceLifetime, DrmDeviceLifetime) {
        let path = try requireProvisionedDrmRenderNode()
        return (
            try requireValue(DrmDeviceLifetime(openingNode: path), "could not open \(path)"),
            try requireValue(DrmDeviceLifetime(openingNode: path), "could not open \(path)")
        )
    }

    private static func isReadable(_ fd: Int32) -> Bool {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return unsafe poll(&descriptor, 1, 0) == 1
    }

    @Test func gpuDRM_anExportedTimelineSignalsInTheImportingProcess() throws {
        let (client, compositor) = try Self.renderNodes()
        let created = try requireValue(
            DrmSyncobjTimeline(creatingOn: client), "could not create a timeline")
        guard let exported = created.exportDescriptor() else {
            Issue.record("could not export the timeline")
            return
        }
        let imported = try requireValue(
            DrmSyncobjTimeline(device: compositor, importing: exported.fd),
            "could not import it")

        let release = DrmSyncPoint(timeline: created, point: 3)
        #expect(!release.isSignaled)
        guard let wakeup = release.signalDescriptor() else {
            Issue.record("no eventfd for the point")
            return
        }
        #expect(!Self.isReadable(wakeup.fd))

        // The compositor signals point 3 on its import; the client sees it.
        DrmSyncPoint(timeline: imported, point: 3).signal()
        #expect(release.isSignaled)
        #expect(created.signaledPoint == 3)
        #expect(Self.isReadable(wakeup.fd))
    }

    /// A buffer's release point can outlive everything else that uses the
    /// node, as when the compositor shuts down with the buffer on screen.
    @Test func gpuDRM_aHeldPointKeepsItsDeviceAndSignals() throws {
        let (client, compositor) = try Self.renderNodes()
        let created = try requireValue(
            DrmSyncobjTimeline(creatingOn: client), "could not create a timeline")
        guard let exported = created.exportDescriptor() else {
            Issue.record("could not export the timeline")
            return
        }
        var owner: DrmDeviceLifetime? = consume compositor
        weak let device = owner
        var release: DrmSyncPoint? = DrmSyncPoint(
            timeline: try requireValue(
                owner.flatMap { DrmSyncobjTimeline(device: $0, importing: exported.fd) },
                "could not import it"),
            point: 1)
        owner = nil
        #expect(device != nil)

        release?.signal()
        #expect(created.signaledPoint == 1)

        release = nil
        #expect(device == nil, "the node closes with the last point on it")
    }

    @Test func gpuDRM_aPointTakesASyncFilesFence() throws {
        let (client, compositor) = try Self.renderNodes()
        let source = try requireValue(
            DrmSyncobjTimeline(creatingOn: compositor), "could not create a source timeline")
        DrmSyncPoint(timeline: source, point: 1).signal()
        let fence = FenceFd(
            owning: try requireValue(
                DrmSyncPoint(timeline: source, point: 1).exportSyncFile(),
                "a signaled point exports no sync_file"))

        let acquire = DrmSyncPoint(
            timeline: try requireValue(
                DrmSyncobjTimeline(creatingOn: client), "could not create a timeline"),
            point: 5)
        #expect(!acquire.isSignaled)
        #expect(acquire.importSyncFile(fence.fd))
        #expect(acquire.isSignaled)
        // A point with no fence yet exports nothing.
        #expect(DrmSyncPoint(timeline: acquire.timeline, point: 6).exportSyncFile() == nil)
    }
}
