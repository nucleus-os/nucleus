internal import CompositorDisplayPlanning
internal import NucleusGraphics
internal import Renderer

// Everything that passes between the two halves of DRM presentation. The
// `ScanoutRenderer` draws the frames an output shows, and the
// `DRMDisplayDevice` puts them on its planes. Neither calls the other: the
// `DRMScanoutPresenter` carries these values between them.

/// What an output's display can show, fixed while its binding lasts.
struct DisplayPlaneFacts {
    /// The layouts its primary plane scans out.
    let formats: FormatSet
    /// The color pipelines its primary plane converts with, where its driver
    /// is qualified to.
    let colorPipelines: DrmPlaneColorPipelines?
    /// The bits per component its link carries.
    let linkBitsPerComponent: Int
}

/// The buffers a new binding of an output needs.
struct ScanoutBufferRequest {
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
struct PreparedScanoutBuffers {
    let outputID: UInt64
    let generation: UInt64
    /// The buffer a modeset shows before the first frame. The display keeps
    /// the reservation as long as it may scan the buffer out.
    let first: OutputBufferPool<ScanoutSlot>.Reservation
    /// Every layout the buffers could have been made in.
    let layouts: [UInt64]
    /// The chosen format and layouts, for the log.
    let description: String
}

/// A frame to draw for one output, with what its display settled before the
/// drawing starts.
struct ScanoutFrameRequest {
    let outputID: UInt64
    /// The pointer the frame must hold, because no plane shows it.
    let cursor: CursorComposition
    /// The display needs a frame even where the scene shows nothing new.
    let wantsPresent: Bool
    /// The client that may fill the output by itself.
    let candidate: ScanoutCandidate?
}

/// A frame for an output's primary plane. The renderer keeps everything else
/// about it until the display's answer.
struct ScanoutOffer {
    enum Image {
        /// A composed frame in the renderer's buffer. The display keeps the
        /// reservation as long as it may scan the buffer out. The renderer
        /// keeps the fence, which signals the finished frame, open until the
        /// answer.
        case composed(OutputBufferPool<ScanoutSlot>.Reservation, fence: Int32)
        /// A client's own buffer.
        case client(ClientScanoutBuffer, clientSurfaceID: UInt64)
    }

    let frame: FrameOffer
    let image: Image
    /// What the primary plane converts the image with; nil shows it as it is.
    let planeColor: DrmPlaneColorSolution?

    var outputID: UInt64 { frame.outputID }
    var isClientBuffer: Bool {
        if case .client = image { true } else { false }
    }
    /// The composed frame's serial; nil for a client's buffer.
    var composedSerial: UInt64? { isClientBuffer ? nil : frame.serial }
}

/// The display's answer to an offer.
enum ScanoutAnswer {
    case accepted(AcceptedScanout)
    /// Nothing about the output changed, for the reason given.
    case refused(String)
}

/// A commit the kernel accepted.
struct AcceptedScanout {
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
}
