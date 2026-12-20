import DrmC
import Glibc
import CompositorDrmC
internal import FramePlanning
internal import NucleusGraphics
internal import NucleusRendering
internal import Renderer
internal import RendererVulkan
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
    /// The buffer the renderer draws the frame into.
    let buffer: ScanoutBuffer
    /// Same-device submits leave this image in GENERAL before signaling KMS.
    var hasSubmitted = false
    /// The framebuffer the plane scans out.
    let framebuffer: DrmFramebuffer?
    /// For a display on another device, the linear image in system memory
    /// that device scans out and the copy that carries each frame from
    /// `buffer` into it; nil when the plane scans `buffer` out.
    let crossDevice: (destination: ExportedDmaBufImage, copy: DmaBufImageCopy)?
    /// Reusable only after a copy accepted the wait on this signal and
    /// the slot became writable again. A refused copy consumes no signal.
    var copyWait: RenderCompletionSemaphore?

    init(
        buffer: ScanoutBuffer, framebuffer: DrmFramebuffer?,
        crossDevice: (destination: ExportedDmaBufImage, copy: DmaBufImageCopy)? = nil
    ) {
        self.buffer = buffer
        self.framebuffer = framebuffer
        self.crossDevice = crossDevice
    }

    var imageHandle: VkBorrowed<VK.Image> { buffer.imageHandle }
    var fbId: UInt32 { framebuffer?.id ?? 0 }
    /// The layout the plane scans out.
    var modifier: UInt64 { crossDevice?.destination.modifier ?? buffer.modifier }
}

/// The exportable completion semaphore of one composited frame, retained
/// through its KMS presentation.
@safe final class DrmRenderSync {
    let completion: RenderCompletionSemaphore
    private(set) var syncFd: Int32 = -1
    private var exported = false
    var submissionSerial: UInt64 = 0
    private var renderFenceDiagnostic: DiagnosticSyncFile?
    private var clientAcquireFenceDiagnostics: [DiagnosticSyncFile] = []

    /// The copy that signals the semaphore, for a frame copied into another
    /// device's buffer, and its number: the semaphore stays alive until it
    /// completes.
    var copy: (DmaBufImageCopy, submission: DmaBufImageCopy.Submission)?

    init?(device: VulkanDeviceLifetime) {
        guard let completion = RenderCompletionSemaphore(device: device) else { return nil }
        self.completion = completion
    }

    /// Whether the copy that signals the semaphore, if any, completed.
    var copyCompleted: Bool { copy.map { $0.0.hasCompleted($0.submission) } ?? true }

    var semaphore: VkBorrowed<VK.Semaphore> { completion.semaphore }

    func exportSyncFd(from signal: RenderCompletionSemaphore? = nil) -> Bool {
        guard !exported, let fd = (signal ?? completion).exportSyncFile() else { return false }
        exported = true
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

    deinit {
        closeSyncFd()
        if let copy, !copy.0.hasCompleted(copy.submission) { copy.0.waitForLastCopy() }
    }
}

/// The GPU and KMS independently hold the reservation. The GPU owner
/// also keeps the synchronizers through render and transfer completion.
@safe final class CompositeFrame {
    weak var swapchain: ScanoutSwapchain?
    let reservation: OutputBufferPool<ScanoutSlot>.Reservation
    let sync: DrmRenderSync
    let copyWait: RenderCompletionSemaphore?

    init?(
        swapchain: ScanoutSwapchain,
        reservation: OutputBufferPool<ScanoutSlot>.Reservation, device: VulkanDeviceLifetime
    ) {
        guard let sync = DrmRenderSync(device: device) else { return nil }
        self.swapchain = swapchain
        self.reservation = reservation
        self.sync = sync
        let slot = reservation.buffer
        if slot.crossDevice != nil {
            guard let wait = slot.copyWait ?? RenderCompletionSemaphore(device: device) else {
                return nil
            }
            slot.copyWait = wait
            copyWait = wait
        } else {
            copyWait = nil
        }
    }
}

/// The buffers one output's frames are drawn into, with what drawing the next
/// frame needs to know of the last. It belongs to one binding of its output,
/// whose display keeps each buffer it scans out.
@safe final class ScanoutSwapchain {
    /// A frame the display has not answered, as it was when offered.
    struct Undecided {
        let frame: FrameOffer
        let contributions: [FrameContribution]
        /// The fences of a composed frame; nil for a client's buffer.
        let sync: DrmRenderSync?
    }

    let outputID: UInt64
    /// The binding the buffers belong to.
    let generation: UInt64
    let planes: DisplayPlaneFacts
    let slots: OutputBufferPool<ScanoutSlot>
    let finalPassHistory = FinalPassHistory()
    let format: VkFormat
    /// The bits per component of its buffers.
    var bitsPerComponent: Int {
        switch format {
        case VK_FORMAT_A2B10G10R10_UNORM_PACK32, VK_FORMAT_A2R10G10B10_UNORM_PACK32: 10
        case VK_FORMAT_R16G16B16A16_SFLOAT: 16
        default: 8
        }
    }
    let queueFamily: UInt32
    let width: Int32
    let height: Int32

    /// The frame being drawn, from its buffer's reservation to its offer.
    var recording: CompositeFrame?
    var undecided: Undecided?
    /// The fences of the composed frame whose flip is next.
    var accepted: DrmRenderSync?
    /// Every buffer is taken, and a write the GPU finishes returns one.
    var waitingForSlot = false

    /// What the primary plane converts each buffer space with, and the output
    /// color pipeline it was solved for.
    var planeColors:
        [SurfaceColorSpace: (pipeline: OutputColorPipeline, solution: DrmPlaneColorSolution?)] =
            [:]
    /// What the primary plane converts the composition being drawn with,
    /// where it takes the final pass's place.
    var compositionColor: DrmPlaneColorSolution?
    /// Whether the plane converted the last composition.
    var convertsCompositions = false
    /// The last logged scanout decision, so each is logged only where it
    /// differs from the last frame's.
    var loggedEligibility: String?

    init(
        outputID: UInt64, generation: UInt64, planes: DisplayPlaneFacts, slots: [ScanoutSlot],
        format: VkFormat, queueFamily: UInt32, width: Int32, height: Int32
    ) {
        self.outputID = outputID
        self.generation = generation
        self.planes = planes
        self.slots = OutputBufferPool(slots)
        self.format = format
        self.queueFamily = queueFamily
        self.width = width
        self.height = height
    }
}
