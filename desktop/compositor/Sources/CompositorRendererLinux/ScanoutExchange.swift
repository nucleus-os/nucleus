internal import CompositorDisplayPlanning
internal import FramePlanning
internal import NucleusGraphics
internal import NucleusRendering
internal import Renderer

// Everything that passes between the two halves of DRM presentation. The
// `ScanoutRenderer` draws the frames an output shows, and the
// `DRMDisplayDevice` puts them on its planes. Neither calls the other: the
// `DRMScanoutPresenter` carries these values between them, each a fact that
// no longer changes or a shared owner of something that does not.

/// What an output's display can show, fixed while its binding lasts.
struct DisplayPlaneFacts: Sendable {
    /// The layouts its primary plane scans out.
    let formats: FormatSet
    /// The color pipelines its primary plane converts with, where its driver
    /// is qualified to.
    let colorPipelines: DrmPlaneColorPipelines?
    /// The bits per component its link carries.
    let linkBitsPerComponent: Int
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

    let frame: FrameOffer
    /// The binding the frame is for. No other shows it.
    let generation: UInt64
    /// The request it answers; see `ScanoutFrameRequest.requestID`.
    let requestID: UInt64
    let image: Image
    /// What the primary plane converts the image with; nil shows it as it is.
    let planeColor: DrmPlaneColorSolution?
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

/// The display's answer to an offer.
enum ScanoutAnswer: Sendable {
    case accepted(AcceptedScanout)
    /// Nothing about the output changed, for the reason given.
    case refused(String)
}

/// A commit the kernel accepted.
struct AcceptedScanout: Sendable {
    let submissionID: UInt64
    /// When the commit returned, on `CLOCK_MONOTONIC`.
    let acceptedNs: UInt64
    /// Whether the commit shows the pointer on its own plane.
    let showsCursorOnPlane: Bool
}

/// The flip of an accepted frame.
package struct ScanoutFlip: Sendable {
    package struct Time: Sendable {
        /// On `CLOCK_MONOTONIC`.
        package let timestampNs: UInt64
        /// Which presentation of the output it is.
        package let sequence: UInt64
    }

    package let outputID: UInt64
    /// The binding that flipped.
    package let outputGeneration: UInt64
    package let submissionID: UInt64
    /// The composed frame's serial; nil for a client's buffer.
    package let frameSerial: UInt64?
    /// Nil when the kernel reported no usable time.
    package let time: Time?
    package let variableRefresh: Bool
    /// When the commit returned, on `CLOCK_MONOTONIC`.
    package let acceptedNs: UInt64
    /// When the GPU finished a composed frame; nil for a client's buffer, or
    /// where its fence tells no time.
    package let renderCompleteNs: UInt64?
    /// When the frame could flip: once committed and, because the commit
    /// waits for its fence, once drawn.
    package var readyNs: UInt64 { max(acceptedNs, renderCompleteNs ?? 0) }
}
