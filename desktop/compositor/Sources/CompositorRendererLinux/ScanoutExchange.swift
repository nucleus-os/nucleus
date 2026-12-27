internal import CompositorDisplayPlanning
internal import FrameExecution
internal import FramePlanning
internal import NucleusGraphics
internal import NucleusRendering
internal import RenderModel
internal import Renderer

// Everything that passes between the threads of DRM presentation. The
// `ScanoutRenderer` draws the frames an output shows on one, the
// `DRMDisplayDevice` puts them on its planes on another, and the
// `DRMScanoutPresenter` asks both for the desktop. Neither of the two knows
// the other: what crosses is these values, each a fact that no longer changes
// or a shared owner of something that does not.

/// What an output's display can show, fixed while its binding lasts.
struct DisplayPlaneFacts: Sendable {
    /// The layouts its primary plane scans out.
    let formats: FormatSet
    /// The color pipelines its primary plane converts with, where its driver
    /// is qualified to.
    let colorPipelines: DrmPlaneColorPipelines?
    /// The bits per component its link carries.
    let linkBitsPerComponent: Int
    /// How its primary plane decodes a YCbCr buffer; nil where it does not.
    var decoding: DrmPlaneDecoding? = nil
    /// Nil where nothing can lie over the primary plane but the cursor.
    var overlay: Overlay? = nil

    /// What the plane over the primary one can show.
    struct Overlay: Sendable {
        let formats: FormatSet
        /// See `DisplayPlaneFacts.colorPipelines`.
        let colorPipelines: DrmPlaneColorPipelines?
    }
}

/// A new binding of an output to make.
struct BindingRequest: Sendable {
    let outputID: UInt64
    /// The name of the binding. No other ever has it.
    let generation: UInt64
    let assignment: DrmPipelineAssignment
    let mode: DrmModeInfo
    /// The connector reports variable refresh.
    let vrrCapable: Bool
    let attachment: OutputAttachment
}

/// A binding the display made. It shows nothing yet, and the display keeps it
/// until it is attached or discarded.
struct PreparedBinding: Sendable {
    let outputID: UInt64
    let generation: UInt64
    let width: UInt32
    let height: UInt32
    let planes: DisplayPlaneFacts
    /// Nil where the output has no cursor plane.
    let cursorPlane: CursorPlaneSize?
    let vrrCapable: Bool
    /// Its frames can be captured as the controller scans them out.
    let writesBack: Bool
    /// The bits per component its connector can be told to carry; nil where
    /// the driver alone decides.
    let linkLimit: Int?
    /// The pipeline it drives, for the log.
    let description: String
}

/// A change to several outputs that the device takes in one modeset or not at
/// all.
struct DeviceModeset: Sendable {
    /// A prepared binding and the buffer it shows first.
    struct Shown: Sendable {
        let outputID: UInt64
        let generation: UInt64
        let buffer: OutputBufferPool<ScanoutSlot>.Reservation
        /// Signals once the buffer is drawn. A test needs none.
        var drawn: SyncFile?
    }

    /// The outputs that show nothing afterwards.
    var disabled: Set<UInt64> = []
    /// The bindings that replace their outputs'.
    var shown: [Shown] = []
}

/// The buffers a new binding of an output needs.
struct ScanoutBufferRequest: Sendable {
    let outputID: UInt64
    /// The binding they are for.
    let generation: UInt64
    let planes: DisplayPlaneFacts
    let width: UInt32
    let height: UInt32
    let color: OutputColorState
    /// The only layout to use; nil leaves the choice to the renderer.
    let modifier: UInt64?
}

/// Buffers the renderer made for a binding that shows nothing yet. It keeps
/// them until they are attached or discarded.
struct PreparedScanoutBuffers: Sendable {
    let outputID: UInt64
    let generation: UInt64
    /// The buffer a modeset shows before the first frame. The display keeps
    /// the reservation as long as it may scan the buffer out.
    let first: OutputBufferPool<ScanoutSlot>.Reservation
    /// Every layout the buffers could have been made in.
    let layouts: [UInt64]
    /// The bits per component of the buffers.
    let bitsPerComponent: Int
    /// The chosen format and layouts, for the log.
    let description: String
}

/// A frame to draw for one output, with what its display settled before the
/// drawing starts.
struct ScanoutFrameRequest: Sendable {
    let outputID: UInt64
    /// The binding that shows it.
    let generation: UInt64
    /// The desktop's number for the request, which joins the traces of
    /// everyone who worked on its frame.
    let requestID: UInt64
    /// When the frame should be seen, on `CLOCK_MONOTONIC`.
    let targetNs: UInt64
    /// The pointer the frame must hold, because no plane shows it.
    let cursor: CursorComposition
    /// The display needs a frame even where the scene shows nothing new.
    let wantsPresent: Bool
    /// The client that may fill the output by itself.
    let candidate: ScanoutCandidate?
}

/// A frame for an output's primary plane, with all its display needs to show
/// it and say what it showed.
struct ScanoutOffer: Sendable {
    enum Image: Sendable {
        /// A composed frame in the renderer's buffer, which `fence` signals
        /// finished. The display keeps the reservation as long as it may scan
        /// the buffer out.
        case composed(OutputBufferPool<ScanoutSlot>.Reservation, fence: SyncFile)
        /// A client's own buffer.
        case client(ClientScanoutBuffer, clientSurfaceID: UInt64)
    }

    /// What lies over a client's buffer: the part of an output buffer that
    /// holds the finished picture there.
    struct Cover: Sendable {
        let buffer: OutputBufferPool<ScanoutSlot>.Reservation
        /// Signals once `area` of it is drawn.
        let fence: SyncFile
        let area: RegionRect
        /// What the overlay plane converts it with; nil shows it as it is.
        let planeColor: DrmPlaneColorSolution?
    }

    let frame: FrameOffer
    /// The binding the frame is for. No other shows it.
    let generation: UInt64
    /// The request it answers; see `ScanoutFrameRequest.requestID`.
    let requestID: UInt64
    let image: Image
    /// What the primary plane converts the image with; nil shows it as it is.
    let planeColor: DrmPlaneColorSolution?
    /// What covers part of a client's buffer; nil where nothing does.
    var cover: Cover? = nil
    /// What the image shows of each client.
    let contributions: [FrameContribution]

    var outputID: UInt64 { frame.outputID }
    var isClientBuffer: Bool {
        if case .client = image { true } else { false }
    }
    /// The composed frame's serial; nil for a client's buffer.
    var composedSerial: UInt64? { isClientBuffer ? nil : frame.serial }
}

/// What asking for a frame came to before its display saw anything.
struct ScanoutDrawing: Sendable {
    var outcome: OutputRenderOutcome
    /// The frame to show, where `outcome` is `.offered`.
    var offer: ScanoutOffer?
    /// Why the frame offers no client's buffer.
    var scanoutReason = "no-candidate"
    /// The copies the frame took. Those of an offer count once its display
    /// accepts it.
    var copies: TakenFrameCopies?
    /// How an offered composition was drawn.
    var telemetry: RenderFrameTelemetry?
}

/// How far the renderer got with a request for a frame.
enum ScanoutStep: Sendable {
    case drawn(ScanoutDrawing)
    /// The frame has yet to be prepared, which any thread does.
    case preparing(PreparingFrame)
}

/// A composed frame while it is prepared, with what its renderer goes on
/// from.
struct PreparingFrame: Sendable {
    let claim: FrameClaim
    /// Why the frame offers no client's buffer.
    let scanoutReason: String
}

/// What the commit of a frame shows besides it, settled when the frame was
/// asked for.
struct FrameCommit: Sendable {
    /// The cursor the frame was asked with. Where its image holds none, the
    /// commit shows the newest the desktop authorized instead.
    let cursor: CursorPlan
    /// One client's window fills the output, whose cadence variable refresh
    /// follows.
    let clientFillsOutput: Bool
    /// One client's window fills the output, whatever lies over it.
    let clientSpansOutput: Bool
    var bounds = PresentationBounds()
}

/// The display's answer to an offer.
enum ScanoutAnswer: Sendable {
    case accepted(AcceptedScanout)
    /// Nothing about the output changed.
    case refused(ScanoutRefusal)
}

struct ScanoutRefusal: Sendable {
    /// One of a closed set, none of which names a client.
    let reason: String
    /// The generation of the image the cursor's plane does not take, so the
    /// next frame has to hold it.
    var refusedCursor: UInt64?
}

/// A commit the kernel accepted.
struct AcceptedScanout: Sendable {
    let submissionID: UInt64
    /// When the commit returned, on `CLOCK_MONOTONIC`.
    let acceptedNs: UInt64
    /// Whether the commit shows the pointer on its own plane.
    let showsCursorOnPlane: Bool
    /// Whether the output still drives variable refresh. It stops where only
    /// a fixed rate is accepted.
    let drivesVariableRefresh: Bool
}

/// What the display says without being asked.
enum DisplayReport: Sendable {
    /// Fixed-rate timing only. No image, submission or presentation count.
    case phase(UInt64, UInt64, ScanoutPhase)
    /// The commit completed and the next one can proceed.
    case flipped(ScanoutFlip)
    /// Ordered client feedback, independently of commit readiness.
    case visible(ScanoutFlip, ScanoutFlip.Time)
    /// A commit of the cursor plane alone is on the screen, with the cursor at
    /// `place`. The time is nil when the kernel reported none a presentation
    /// can carry.
    case cursorFlipped(
        outputID: UInt64, generation: UInt64, time: ScanoutFlip.Time, place: CursorPlace?)
    /// The cursor plane does not take the authorized image of generation
    /// `image`, which a frame has to hold.
    case cursorRefused(outputID: UInt64, generation: UInt64, image: UInt64)
    /// A frame carries the capture, or it came to nothing. No later frame is
    /// for it.
    case captureTaken(capture: UInt64, outputID: UInt64)
    /// The device is gone and flips nothing more.
    case lost
}

/// Where a cursor plane shows the top left corner of its image, in the
/// output's pixels.
package struct CursorPlace: Sendable, Equatable {
    package let x: Int32
    package let y: Int32

    package init(x: Int32, y: Int32) {
        self.x = x
        self.y = y
    }
}

/// Fixed-rate phase for one binding. A sequence is a temporary estimate.
/// Only a matched image supplies a GPU raster reference and clock bound.
package struct ScanoutPhase: Sendable, Equatable {
    package let timestampNs: UInt64
    struct Image: Sendable, Equatable {
        let raster: UInt64
        let errorNs: UInt64
    }
    var image: Image?
    package var errorNs: UInt64? { image?.errorNs }

    func current(at now: UInt64) -> Bool {
        now >= timestampNs && now - timestampNs <= PlaneCursor.gridLifetimeNs
    }

    struct Delay {
        let releaseNs: UInt64
        var submitNs: UInt64?
        var earliestPTimer: UInt64?
    }

    /// The first instant at which a flip can no longer catch an excluded
    /// refresh. Keep this wait cancellable on the display thread. Without a
    /// recent fixed-primary observation only the client's time is safe.
    static func deferUntil(
        earliestNs: UInt64?, now: UInt64, phase: Self?, refreshNs: UInt64
    ) -> Delay? {
        guard let earliestNs, now < earliestNs else { return nil }
        guard let phase, let image = phase.image, refreshNs > 0,
            phase.current(at: now), earliestNs - phase.timestampNs <= PlaneCursor.gridLifetimeNs
        else { return Delay(releaseNs: earliestNs) }

        // Include clock fit error and allow 500 ppm of drift over the
        // projection. A refresh whose lower bound equals the request is safe.
        let span = earliestNs - phase.timestampNs
        let uncertainty = image.errorNs + (span + 1_999) / 2_000
        let lastExcluded = (span + uncertainty - 1) / refreshNs * refreshNs
        let release = min(span, lastExcluded + uncertainty)
        guard release > now - phase.timestampNs else { return nil }
        var delay = Delay(releaseNs: phase.timestampNs + release)
        // Submit only in the final refresh before the excluded start. The
        // hardware compares raster time, not monotonic first-active time.
        // A threshold 500 us inside that raster excludes it without holding
        // the following one. Leave close calls to the cancellable wait.
        let elapsed = now - phase.timestampNs
        guard lastExcluded > elapsed + 500_000,
            lastExcluded + uncertainty < span,
            image.raster <= UInt64.max - lastExcluded - 500_000
        else { return delay }
        delay.submitNs = phase.timestampNs + max(lastExcluded, 6_000_000) - 6_000_000
        delay.earliestPTimer = image.raster + lastExcluded + 500_000
        return delay
    }

    /// Delayed feedback can still describe a presented frame, but cannot
    /// rewind the grid. Keep hardware phase until it expires.
    func supersedes(_ old: Self?) -> Bool {
        guard let old else { return true }
        if image == nil, old.image != nil, old.current(at: timestampNs) { return false }
        return timestampNs > old.timestampNs
            || (timestampNs == old.timestampNs && image != nil && old.image == nil)
    }
}

/// The flip of an accepted frame.
package struct ScanoutFlip: Sendable {
    package struct Time: Sendable {
        /// On `CLOCK_MONOTONIC`.
        package let timestampNs: UInt64
        /// Accepted flip order on this binding, including cursor commits.
        package let sequence: UInt64
        /// Extended CRTC retrace counter, absent when DRM supplies none.
        package let refreshCount: UInt64?
        /// Whether the existing clock can use this event for phase.
        package var isVblank = true
        var image: ScanoutPhase.Image?
    }

    package let outputID: UInt64
    /// The binding that flipped.
    package let outputGeneration: UInt64
    package let submissionID: UInt64
    /// The composed frame's serial; nil for a client's buffer.
    package let frameSerial: UInt64?
    package let time: Time
    package let variableRefresh: Bool
    /// When the commit returned, on `CLOCK_MONOTONIC`.
    package let acceptedNs: UInt64
    /// When the GPU finished a composed frame; nil for a client's buffer, or
    /// where its fence tells no time.
    package let renderCompleteNs: UInt64?
    /// Cursor position attributable to this flip. Nil if hidden or an
    /// independent move leaves its position at flip time unknown.
    package let cursor: CursorPlace?
    /// When the frame could flip: once committed, which waits for it to be
    /// drawn.
    package var readyNs: UInt64 { max(acceptedNs, renderCompleteNs ?? 0) }
}
