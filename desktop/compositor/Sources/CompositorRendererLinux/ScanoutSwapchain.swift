import DrmC
import Glibc
import CompositorDrmC
internal import FrameExecution
internal import RenderModel
internal import BitmeadowGraphics
internal import BitmeadowRendering
internal import RendererVulkan
internal import Vulkan
internal import VulkanC

/// A sync_file, which signals once and never again. Vulkan and KMS each take
/// a duplicate when they wait on it, so whoever holds this can wait on it too
/// or read when it signaled. It closes with its last holder.
final class SyncFile: Sendable {
    let fileDescriptor: Int32

    /// Take ownership of `fileDescriptor`.
    init(adopting fileDescriptor: Int32) { self.fileDescriptor = fileDescriptor }

    init?(duplicating source: Int32) {
        guard source >= 0 else { return nil }
        let copied = fcntl(source, F_DUPFD_CLOEXEC, 0)
        guard copied >= 0 else { return nil }
        fileDescriptor = copied
    }

    var hasSignaled: Bool {
        var poll = pollfd(fd: fileDescriptor, events: Int16(POLLIN), revents: 0)
        return unsafe Glibc.poll(&poll, 1, 0) == 1
    }

    /// Whether it signaled an error: the work it waited for failed.
    var signaledError: Bool {
        var snapshot = bitmeadow_drm_sync_file_snapshot()
        return unsafe bitmeadow_drm_get_sync_file_snapshot(fileDescriptor, &snapshot) == 0
            && snapshot.status < 0
    }

    /// When it signaled, on `CLOCK_MONOTONIC`; nil before then.
    func signalTimestampNs() -> UInt64? {
        var snapshot = bitmeadow_drm_sync_file_snapshot()
        guard unsafe bitmeadow_drm_get_sync_file_snapshot(fileDescriptor, &snapshot) == 0,
            snapshot.status > 0, snapshot.latest_timestamp_ns > 0
        else { return nil }
        return snapshot.latest_timestamp_ns
    }

    deinit { close(fileDescriptor) }
}

/// One buffer of an output: what the renderer draws into and, on a KMS
/// output, the framebuffer that scans it out. Nothing in it changes, so the
/// display keeps it on the screen while the renderer goes on.
@safe final class ScanoutSlot: Sendable {
    /// The buffer the renderer draws the frame into.
    let buffer: ScanoutBuffer
    /// The framebuffer the plane scans out.
    let framebuffer: DrmFramebuffer?
    /// For a display on another device, the linear image in system memory
    /// that device scans out; nil when the plane scans `buffer` out.
    let destination: ExportedDmaBufImage?

    init(
        buffer: ScanoutBuffer, framebuffer: DrmFramebuffer?,
        destination: ExportedDmaBufImage? = nil
    ) {
        self.buffer = buffer
        self.framebuffer = framebuffer
        self.destination = destination
    }

    var fbId: UInt32 { framebuffer?.id ?? 0 }
    /// The layout the plane scans out.
    var modifier: UInt64 { destination?.modifier ?? buffer.modifier }
}

/// What drawing the next frame into a slot needs to know of the last one
/// there. It stays with the renderer.
final class SlotDrawing {
    let slot: ScanoutSlot
    /// The slot's buffer as the render device draws into it.
    private(set) var image: SharedImage
    /// Carries each frame into the slot's `destination`; nil without one.
    private(set) var copy: DmaBufImageCopy?
    /// The slot's `destination` as the render device writes it.
    private(set) var copyDestination: VkOwnedImageBox?
    /// Whether the slot's buffer holds a frame: in GENERAL for the display to
    /// scan out, in TRANSFER_SRC_OPTIMAL once its copy read it.
    var hasSubmitted = false
    /// Reusable only after a copy accepted the wait on this signal and
    /// the slot became writable again. A refused copy consumes no signal.
    var copyWait: RenderCompletionSemaphore?

    /// Draw into `slot`, copying each frame with `copy` into `destination`,
    /// the render device's image of the slot's destination.
    init(
        _ slot: ScanoutSlot, copy: DmaBufImageCopy? = nil, into destination: VkOwnedImageBox? = nil
    ) {
        precondition(
            (slot.destination == nil) == (copy == nil) && (copy == nil) == (destination == nil),
            "a destination needs its copy and the render device's image of it")
        self.slot = slot
        image = slot.buffer.makeSharedImage()
        self.copy = copy
        copyDestination = destination
    }

    /// Draw through `device`, which replaced the lost device that drew what
    /// the slot holds: its buffer and any destination are imported into
    /// `device` and copied with it, and the next frame draws in full.
    /// Returns false when `device` refuses either buffer or the copy.
    func reimport(on device: VulkanDeviceLifetime) -> Bool {
        hasSubmitted = false
        copyWait = nil
        guard slot.buffer.reimport(on: device) else { return false }
        image = slot.buffer.makeSharedImage()
        guard let destination = slot.destination else { return true }
        guard let image = destination.imported(into: device),
            let replacement = DmaBufImageCopy(device: device)
        else { return false }
        copyDestination = image
        copy = replacement
        return true
    }
}

/// The exportable completion semaphore of one composited frame, retained
/// through its KMS presentation.
@safe final class DrmRenderSync {
    let completion: RenderCompletionSemaphore
    /// Signals the finished frame, until `dropFence`.
    private(set) var fence: SyncFile?
    private var exported = false
    var submissionSerial: UInt64 = 0
    /// The acquire fences of the client buffers the frame waited on.
    var clientAcquires: [SyncFile] = []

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

    func exportFence(from signal: RenderCompletionSemaphore? = nil) -> Bool {
        guard !exported, let fd = (signal ?? completion).exportSyncFile() else { return false }
        exported = true
        fence = SyncFile(adopting: fd)
        return true
    }

    /// Nothing here waits for the frame any more.
    func dropFence() { fence = nil }

    deinit {
        if let copy, !copy.0.hasCompleted(copy.submission) { copy.0.waitForLastCopy() }
    }
}

/// The GPU and KMS independently hold the reservation. The GPU owner
/// also keeps the synchronizers through render and transfer completion.
@safe final class CompositeFrame {
    weak var swapchain: ScanoutSwapchain?
    let reservation: OutputBufferPool<ScanoutSlot>.Reservation
    /// The renderer's side of the reserved slot.
    let drawing: SlotDrawing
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
        drawing = swapchain.drawing(into: reservation.buffer)
        if drawing.copy != nil {
            guard let wait = drawing.copyWait ?? RenderCompletionSemaphore(device: device) else {
                return nil
            }
            drawing.copyWait = wait
            copyWait = wait
        } else {
            copyWait = nil
        }
    }
}

/// What decides how a plane converts a buffer.
struct ScanoutBufferColor: Hashable {
    var color: SurfaceColor
    /// Whether it holds floating-point values.
    var isFloat: Bool
}

/// The buffers one output's frames are drawn into, with what drawing the next
/// frame needs to know of the last. It belongs to one binding of its output,
/// whose display keeps each buffer it scans out.
@safe final class ScanoutSwapchain {
    /// A frame from its offer to its flip.
    struct OfferedFrame {
        let frame: FrameOffer
        /// The fences of a composed frame; nil for a client's buffer.
        let sync: DrmRenderSync?
        /// When it was offered, on `CLOCK_MONOTONIC`.
        let offeredNs: UInt64
        /// How a composed frame was drawn.
        var telemetry: RenderFrameTelemetry?
    }

    let outputID: UInt64
    /// The binding the buffers belong to.
    let generation: UInt64
    let planes: DisplayPlaneFacts
    let slots: OutputBufferPool<ScanoutSlot>
    private let drawings: [SlotDrawing]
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
    /// Whether the overlay plane shows its buffers as the primary plane does.
    let overlayShowsBuffers: Bool
    let queueFamily: UInt32
    let width: Int32
    let height: Int32

    /// The frame being drawn, from its buffer's reservation to its offer.
    var recording: CompositeFrame?
    /// The frame the display has not answered.
    var undecided: OfferedFrame?
    /// The frame whose flip is next.
    var accepted: OfferedFrame?
    /// Every buffer is taken, and a write the GPU finishes returns one.
    var waitingForSlot = false

    /// What one plane converts buffers with, and the output color pipeline
    /// each conversion was solved for.
    struct PlaneColors {
        typealias Solved = (pipeline: OutputColorPipeline, solution: DrmPlaneColorSolution?)
        var buffers: [ScanoutBufferColor: Solved] = [:]
        /// What it shows the display's own signal through where the output
        /// has a curve.
        var signal: Solved?
    }
    var primaryColors = PlaneColors()
    var overlayColors = PlaneColors()
    /// The client whose buffer the next frame shows, under what covers it.
    struct Covering {
        let client: ClientScanoutBuffer
        let clientColor: DrmPlaneColorSolution?
        /// What the overlay plane shows the composition through.
        let coverColor: DrmPlaneColorSolution?
    }
    var covering: Covering?
    /// What was logged last about a covered client: nil before anything was.
    var loggedCover: ScanoutRenderer.CoverRefusal??
    /// What the display shows over a client's buffer.
    var shownCover: ScanoutOffer.Cover?
    /// What the primary plane shows the composition being drawn through:
    /// where it takes the final pass's place, that conversion.
    var compositionColor: DrmPlaneColorSolution?
    /// Whether the plane converted the last composition.
    var convertsCompositions = false
    /// The last logged scanout decision, so each is logged only where it
    /// differs from the last frame's.
    var loggedEligibility: String?

    init(
        outputID: UInt64, generation: UInt64, planes: DisplayPlaneFacts, slots: [SlotDrawing],
        format: VkFormat, queueFamily: UInt32, width: Int32, height: Int32
    ) {
        self.outputID = outputID
        self.generation = generation
        self.planes = planes
        self.slots = OutputBufferPool(slots.map(\.slot))
        drawings = slots
        overlayShowsBuffers =
            planes.overlay.map { overlay in
                slots.allSatisfy {
                    overlay.formats.supportsFormatModifier(
                        $0.slot.buffer.drmFormat, $0.slot.modifier)
                }
            } ?? false
        self.format = format
        self.queueFamily = queueFamily
        self.width = width
        self.height = height
    }

    func drawing(into slot: ScanoutSlot) -> SlotDrawing {
        guard let drawing = drawings.first(where: { $0.slot === slot }) else {
            preconditionFailure("the slot belongs to another binding")
        }
        return drawing
    }

    /// Draw into the buffers through `device`, which replaced the lost
    /// device that drew what they hold. Each buffer, and each one a frame is
    /// copied into for another device, is imported anew and drawn in full,
    /// and no frame waits for the lost device. Returns false when `device`
    /// refuses a buffer or a copy.
    func reimport(on device: VulkanDeviceLifetime) -> Bool {
        recording = nil
        waitingForSlot = false
        finalPassHistory.invalidate()
        return drawings.allSatisfy { $0.reimport(on: device) }
    }
}
