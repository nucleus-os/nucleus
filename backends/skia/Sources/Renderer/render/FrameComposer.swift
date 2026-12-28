package import FrameExecution
package import FramePlanning
package import NucleusRendering
package import RenderModel
import SkiaGraphiteBridge

/// Draws an output's frames and submits them itself, with the content a
/// `FrameDriver` holds. Graphite draws only what frames sample: paintings and
/// pictures.
///
/// One composer belongs to one driver, whose context submits to the same queue
/// under the same serials. It goes before the driver does.
package protocol FrameComposer<Target>: AnyObject {
    /// The display's image, with what is waited for and signaled around it.
    associatedtype Target

    /// The images it keeps, within the driver's `storage`.
    var kept: any FrameKeeper { get }

    /// Whatever makes the pipelines of its frames, for a thread of its own to
    /// run before the first of them. It returns how many it made.
    func warmup() -> @Sendable () -> Int

    /// Have the recording being made fill an image that paintings and frames
    /// both sample with `raster`.
    func upload(_ raster: nucleus.skia.RasterImage) -> MadeImage<SampledImage>

    /// A new image with the pixels of `format`, which one copy fills and frames
    /// then sample. Its owner counts it.
    func makeKept(_ format: CompositionFormat) -> MadeImage<AnyObject>

    /// Draw `frame` into `target`, and `copies` of it, and submit them as
    /// `serial`, which is higher than any before it. `history` knows what the
    /// target holds; without it, all of that is drawn. When this throws, the
    /// display was given nothing.
    func render(
        _ frame: PreparedFrame, as serial: UInt64, into target: Target,
        history: FinalPassHistory.Target?, copies: [ComposerCopy<Target>],
        showing source: any ComposerSource
    ) throws(ComposerFailure) -> DrawnFrame

    /// Draw `copies` of `subject`, which no frame draws, and submit them as
    /// `serial`. When this throws, nobody was given anything.
    func copy(
        _ copies: [ComposerCopy<Target>], of subject: ComposerSubject, as serial: UInt64,
        showing source: any ComposerSource
    ) throws(ComposerFailure) -> DrawnCopies

    /// The newest serial through which all work is finished, where Graphite's
    /// own is through `graphite`.
    func finished(through graphite: UInt64) -> UInt64

    /// How long the GPU drew the frame `serial`, which it has finished, where
    /// Graphite's part of that took `graphite`. Forget it. A frame of which
    /// some part was not timed has no time.
    func takeTime(of serial: UInt64, with graphite: SubmissionTime) -> SubmissionTime

    /// Let go of what is kept for `output`, which is gone.
    func forget(output: UInt64)

    /// The system is short of memory: let go of all that can be made again and
    /// that nothing reads.
    func relieveMemory()

    /// Let go of everything. The context is about to go.
    func shutdown()
}

/// A composer for displays that show an image before any frame of theirs.
package protocol BlankingComposer<Target>: FrameComposer {
    /// Make all of `target` opaque black, and submit that as `serial`, which is
    /// higher than any before it. It samples nothing and is no output's frame.
    /// When this throws, the display was given nothing.
    func blank(_ target: Target, as serial: UInt64) throws(ComposerFailure)
}

/// What the renderer knows of the content a composer finds on its device.
package protocol ComposerSource: AnyObject {
    /// The decoded picture behind `handle`, for a frame of `outputID` to draw;
    /// nil until there is one.
    func picture(_ handle: UInt64, outputID: UInt64) -> SampledImage?

    /// How to read the colors of a client surface's content, whose alpha counts
    /// as one if it `isOpaque`; nil where they are the working space's.
    func decoding(ofClientSurface id: UInt64, isOpaque: Bool) -> ColorDecoding?

    /// The image from `makeKept` that the snapshot behind `handle` is; nil once
    /// nothing holds it.
    func snapshot(_ handle: UInt64) -> AnyObject?
}

/// A copy for a composer to draw.
package struct ComposerCopy<Target> {
    package enum Destination {
        /// Someone else's image. The composer hands it to whoever reads it.
        case target(Target)
        /// Memory of the composer's, for the CPU to read.
        case rows
        /// An image from `makeKept`.
        case kept(AnyObject)
    }

    package let copy: FrameGraph.Copy
    package let destination: Destination
    /// The pointer `copy` says is drawn over it.
    package let cursor: OutputCursor?

    package init(_ copy: FrameGraph.Copy, into destination: Destination, cursor: OutputCursor?) {
        self.copy = copy
        self.destination = destination
        self.cursor = cursor
    }
}

/// What a composer takes copies of between frames.
package enum ComposerSubject {
    /// The layers of a draft, over transparency.
    case layers(FrameDraft)
    /// The composition an output keeps.
    case output(UInt64)
    /// What a client surface shows now.
    case client(UInt64)
    /// A client's buffer that a display shows by itself. The surface can show
    /// another by now, or be read in other colors.
    case scannedOut(ScannedOutClient)
}

/// A client's buffer as a display was given it.
package struct ScannedOutClient {
    package let surface: UInt64
    package let source: ScanoutSource
    /// How to read its colors; see `ComposerSource.decoding`.
    package let decoding: (_ isOpaque: Bool) -> ColorDecoding?

    package init(
        surface: UInt64, source: ScanoutSource,
        decoding: @escaping (_ isOpaque: Bool) -> ColorDecoding?
    ) {
        self.surface = surface
        self.source = source
        self.decoding = decoding
    }
}

/// Why a composer drew nothing.
package struct ComposerFailure: Error {
    package enum Reason: Equatable, Sendable {
        /// There is no room or no memory for an image it needs, for now.
        case exhausted
        /// It was prepared for more than is still kept. One prepared anew can
        /// be drawn.
        case outdated
        /// It holds something the composer has no way to draw.
        case unsupported(String)
        /// The device or the Graphite context failed.
        case device(String)
    }

    package let reason: Reason
    /// Whether the queue may have taken the paintings that were drawn for it.
    package let isPainted: Bool
    /// Whether Graphite can go on.
    package let isContextUsable: Bool

    package init(_ reason: Reason, isPainted: Bool, isContextUsable: Bool = true) {
        self.reason = reason
        self.isPainted = isPainted
        self.isContextUsable = isContextUsable
    }
}

/// How a frame was drawn.
package struct DrawnFrame {
    /// How the scene was drawn, over what the image it was drawn into lacked.
    package var scene: FrameGraph.Scene
    /// Every pass of the frame.
    package var graph: FrameGraph
    package var clients: FrameClients
    /// What was written into the target; nil when it was drawn whole.
    package var written: Region?
    package var copies: DrawnCopies
    package var backdropDraws: Int
    package var timings: RenderFrameTimings
    package var attachments: FrameAttachments?
    /// The pipelines of its own that a composer had to make first, by name.
    package var compiledPipelines: [String]

    package init(
        scene: FrameGraph.Scene, graph: FrameGraph, clients: FrameClients, written: Region?,
        copies: DrawnCopies = DrawnCopies(), backdropDraws: Int = 0,
        timings: RenderFrameTimings = RenderFrameTimings(), attachments: FrameAttachments? = nil,
        compiledPipelines: [String] = []
    ) {
        self.scene = scene
        self.graph = graph
        self.clients = clients
        self.written = written
        self.copies = copies
        self.backdropDraws = backdropDraws
        self.timings = timings
        self.attachments = attachments
        self.compiledPipelines = compiledPipelines
    }
}
