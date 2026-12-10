import NucleusDrmC
import Glibc
import NucleusCompositorDrmC
internal import NucleusRenderer
internal import NucleusRendererVulkan
internal import Vulkan
internal import VulkanC

/// Owns a diagnostic duplicate of a sync_file. The live synchronization fd is
/// consumed by Vulkan or KMS; this duplicate exists only for telemetry.
final class DiagnosticSyncFile {
    private var fd: Int32

    init?(duplicating sourceFd: Int32) {
        guard sourceFd >= 0 else { return nil }
        let copied = dup(sourceFd)
        guard copied >= 0 else { return nil }
        fd = copied
    }

    func signalTimestampNs() -> UInt64? {
        var snapshot = nucleus_drm_sync_file_snapshot()
        guard unsafe nucleus_drm_get_sync_file_snapshot(fd, &snapshot) == 0,
            snapshot.status > 0, snapshot.latest_timestamp_ns > 0
        else { return nil }
        return snapshot.latest_timestamp_ns
    }

    deinit {
        if fd >= 0 {
            close(fd)
            fd = -1
        }
    }
}

/// One render target: a buffer the renderer draws into and, on a KMS
/// output, the framebuffer that scans it out.
@safe final class ScanoutSlot {
    let buffer: ScanoutBuffer
    let framebuffer: DrmFramebuffer?

    init(buffer: ScanoutBuffer, framebuffer: DrmFramebuffer?) {
        self.buffer = buffer
        self.framebuffer = framebuffer
    }

    var imageHandle: VkImage { unsafe buffer.imageHandle }
    var fbId: UInt32 { framebuffer?.id ?? 0 }
    /// The layout the slot's buffer was allocated in.
    var modifier: UInt64 { buffer.modifier }
}

/// The exportable completion semaphore of one composited frame, retained
/// through its KMS presentation.
@safe final class DrmRenderSync {
    private let completion: RenderCompletionSemaphore
    private(set) var syncFd: Int32 = -1
    var submissionSerial: UInt64 = 0
    private var renderFenceDiagnostic: DiagnosticSyncFile?
    private var clientAcquireFenceDiagnostics: [DiagnosticSyncFile] = []

    init?(device: VulkanDeviceLifetime) {
        guard let completion = RenderCompletionSemaphore(device: device) else { return nil }
        self.completion = completion
    }

    var semaphore: VkSemaphore { unsafe completion.semaphore }

    func exportSyncFd() -> Bool {
        guard syncFd < 0, let fd = completion.exportSyncFile() else { return false }
        syncFd = fd
        renderFenceDiagnostic = DiagnosticSyncFile(duplicating: fd)
        return true
    }

    func attachClientAcquireFenceDiagnostics(
        _ diagnostics: [DiagnosticSyncFile]
    ) {
        clientAcquireFenceDiagnostics = diagnostics
    }

    func takeFenceTelemetry() -> CompositeFenceTelemetry {
        var telemetry = CompositeFenceTelemetry()
        telemetry.clientAcquireFenceCount =
            UInt64(clientAcquireFenceDiagnostics.count)
        telemetry.latestClientAcquireSignalNs =
            clientAcquireFenceDiagnostics.compactMap {
                $0.signalTimestampNs()
            }.max()
        telemetry.renderCompleteNs = renderFenceDiagnostic?.signalTimestampNs()
        clientAcquireFenceDiagnostics.removeAll()
        renderFenceDiagnostic = nil
        return telemetry
    }

    func closeSyncFd() {
        if syncFd >= 0 {
            close(syncFd)
            syncFd = -1
        }
    }

    deinit { closeSyncFd() }
}

/// Retained by DrmOutput while its atomic flip is pending.
@safe final class SubmittedCompositeScanout {
    let slot: ScanoutSlot
    let sync: DrmRenderSync

    init(slot: ScanoutSlot, sync: DrmRenderSync) {
        self.slot = slot
        self.sync = sync
    }
}

/// All KMS, scanout-ring, cursor, and in-flight state owned by one output
/// topology generation.
@safe final class RenderOutputBinding {
    let outputId: UInt64
    let generation: UInt64
    let drm: DrmOutput
    let slots: [ScanoutSlot]
    let format: VkFormat
    let queueFamily: UInt32
    let width: Int32
    let height: Int32
    var logicalRect: OutputRect
    var fractionalScale: Double
    var cursorPlane: DrmCursorPlane?
    var currentSlot: ScanoutSlot?
    var currentRenderSync: DrmRenderSync?
    var pendingRenderSync: DrmRenderSync?
    var pendingSubmissionSerial: UInt64 = 0
    var pendingPresentationSubmissionID: UInt64 = 0
    var presentationEvents = DrmPresentationEventState()
    private var ring: MailboxRing

    init(
        outputId: UInt64,
        generation: UInt64,
        drm: DrmOutput,
        slots: [ScanoutSlot],
        format: VkFormat,
        queueFamily: UInt32,
        width: Int32,
        height: Int32,
        logicalRect: OutputRect,
        fractionalScale: Double,
        cursorPlane: DrmCursorPlane?
    ) {
        self.outputId = outputId
        self.generation = generation
        self.drm = drm
        self.slots = slots
        self.format = format
        self.queueFamily = queueFamily
        self.width = width
        self.height = height
        self.logicalRect = logicalRect
        self.fractionalScale = fractionalScale
        self.cursorPlane = cursorPlane
        ring = MailboxRing(capacity: slots.count)
    }

    func nextSlot() -> ScanoutSlot {
        slots[ring.acquireSlot()]
    }

}
