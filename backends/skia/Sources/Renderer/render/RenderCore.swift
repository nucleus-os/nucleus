package import FrameExecution
internal import FramePlanning
internal import NucleusGraphics
internal import NucleusPresentation
package import NucleusRendering
package import RenderModel
import SkiaGraphiteBridge
import Tracy

// The platform-agnostic render core: the Graphite frame driver, client
// surface/texture registration, and per-output recording of published scenes
// into a borrowed GPU image. It owns nothing platform-specific — no GPU API, no
// DRM/KMS, no swapchain. The device, queue, Graphite context, and every GPU-API
// resource belong to its backend. Presentation is a `PresentationBackend` over
// the same GPU; `renderReady(backend:adopted:)` drives the loop by asking the
// backend to acquire the image to record into and to present what was recorded.
//
// What it decides without a device belongs to `FrameExecution`: which frame an
// output takes and what becomes of it (`FrameAdmission`), and which work the
// device has finished (`SubmissionLedger`). Both outlive the device, as does
// the compiled scene. The core does to its images and copies what they decide.
//
// LIFETIME INVARIANT (mirrors the GPU teardown contract): scanout/swapchain
// surfaces are transient — the backend hands a borrowed image to `recordFrame`,
// which wraps a Graphite surface over it for exactly one frame and drops it before
// returning, so no long-lived Skia surface outlives its backing image. The only
// long-lived GPU objects the core owns are the frame driver's images; imported
// client images belong to the GPU. Every one of them keeps the device alive, so
// they release in any order.

/// The agnostic render core. Constructed once at bring-up over its GPU (no
/// platform fd); a `PresentationBackend` is supplied per render pass. It shows
/// the publications its host hands it and never reads the retained tree they
/// come from.
///
/// Whoever creates the core owns it, with its GPU and everything they hold,
/// and the compiler keeps all of it inside that owner's isolation. An actor
/// that holds one releases it in an `isolated deinit`, so the core's teardown
/// runs there too. Three things cross owners, each safe from any thread:
/// publications, the uploads and staging a producer fills, and the snapshot
/// service. The wake sink is how background work reaches the owner.
@safe package final class RenderCore<GPU: RenderDevice & GraphiteDrawing> {
    package let resourceHost: SwiftResourceHost

    /// The device, queue, and Graphite context, and every GPU-API resource.
    /// A replacement takes the place of a device that was lost.
    package internal(set) var gpu: GPU
    let asyncRenderWakeSink: any AsyncRenderWakeSink

    var context: nucleus.skia.GraphiteContext { unsafe gpu.graphiteContext }
    /// Makes what draws the frames on a device, over the driver that holds
    /// their content; nil when it cannot.
    package typealias ComposerMaker =
        (GPU, FrameDriver) -> (any FrameComposer<GPU.FrameTarget>)?
    /// Makes the composer of every driver; nil where Graphite draws the frames.
    let makeComposer: ComposerMaker?
    var frameDriver: FrameDriver? {
        didSet { admission.contextChanged() }
    }
    /// What draws the frames with `frameDriver`'s content, if not Graphite.
    var composer: (any FrameComposer<GPU.FrameTarget>)?
    /// What a composer leaves to Graphite, which draws it into textures.
    /// Graphite alone draws everything where it is shown.
    var drawnApart: DrawnApart {
        guard composer != nil else { return DrawnApart() }
        return DrawnApart(text: true, pictures: frameDriver?.picturesOnlyGraphiteDraws ?? [])
    }
    /// Which frame each output takes, and what became of it.
    let admission = FrameAdmission()
    /// The serials work is submitted under, and which the device finished.
    var submissions = SubmissionLedger()
    /// The outputs whose last frame found no room; see `lacksRoom`.
    var outputsLackingRoom: Set<UInt64> = []
    var shortageRetry = ShortageRetry()
    /// The adopted scene, compiled for its frames.
    var scene = CompiledScene()
    /// Whoever keeps client content outside the core until something reads
    /// it.
    package weak var clientContentSource: (any ClientContentSource)?
    /// The warm-up compiling the current context's pipelines, so no frame
    /// waits on a compile; dropped before the context goes.
    var pipelineWarmup: PipelineWarmup?

    /// Releasing the core releases its render resources and reports each
    /// client surface whose import released.
    deinit {
        shutdownRenderResources()
    }

    #if os(Linux) || os(macOS) || os(Windows)
    lazy var launchCheck = DesktopLaunch.requested()
    var launchCopyID = UInt64.max
    #endif
    /// The newest serial the GPU's queue took.
    package var lastSubmittedSerial: UInt64 { submissions.lastSubmitted }
    /// Hears what becomes of every frame attempted from now on, on the
    /// core's owner.
    package var onFrameRecord: ((FrameRecord) -> Void)? {
        get { admission.frames.listener }
        set { admission.frames.listener = newValue }
    }
    /// What waits for each output's display to answer its offered frame.
    var awaitingAnswer: [UInt64: AwaitingAnswer<GPU.FrameTarget>] = [:]
    let telemetryClock = ContinuousClock()
    /// The client's own name for the content each surface's texture holds.
    var clientContents: [UInt64: UInt64] = [:]
    /// Each client surface's declared color space, where it isn't sRGB.
    var clientColors: [UInt64: ClientSurfaceColor] = [:]

    /// A staged client image waiting for the next frame, with the content
    /// revision its surface takes when the GPU owner transfers it and the
    /// client's own name for it.
    struct PendingClientUpload {
        var upload: ClientUpload
        var generation: UInt64
        var content: UInt64?
    }
    /// The newest upload of each client surface not yet transferred. A newer
    /// upload replaces a waiting one, whose rows its producer staged again.
    var pendingClientUploads: [UInt64: PendingClientUpload] = [:]
    /// An upload the GPU owner staged, with the image of the texture that
    /// holds it once the staged transfers are submitted.
    @safe struct StagedClientUpload {
        var clientSurfaceID: UInt64
        var pending: PendingClientUpload
        var image: nucleus.skia.Image
    }
    package internal(set) var snapshotTelemetry = RenderCoreSnapshotTelemetry()
    package internal(set) var outputAcquisitionCount: UInt64 = 0
    package internal(set) var clientUploadStats = ClientUploadStats()
    var nextSurfaceId: UInt32 = 1
    var nextContentGeneration: UInt64 = 1

    /// Keeps the rows of a client texture, and the surface that Graphite reads
    /// them from, alive until the core's owner completes it.
    @safe final class PendingPixelCaptureJob {
        let rows: PendingRows
        let retainedSurface: CaptureSurface?
        let width: Int
        let height: Int
        let byteCount: Int
        let startedAt: ContinuousClock.Instant
        var completion: ((RenderCorePixelCapture?) -> Void)?

        init(
            _ rows: PendingRows,
            retainedSurface: CaptureSurface?,
            width: Int,
            height: Int,
            byteCount: Int,
            startedAt: ContinuousClock.Instant,
            completion: @escaping (RenderCorePixelCapture?) -> Void
        ) {
            self.rows = rows
            self.retainedSurface = retainedSurface
            self.width = width
            self.height = height
            self.byteCount = byteCount
            self.startedAt = startedAt
            self.completion = completion
        }
    }

    var pendingPixelCaptureJobs: [UInt64: PendingPixelCaptureJob] = [:]
    var pendingPixelCaptureBytes = 0
    /// Copies waiting for their output's next frame, per output.
    var pendingFrameCopies: [UInt64: [PendingFrameCopy<GPU.FrameTarget>]] = [:]
    /// Copies whose GPU work or memory write has not finished.
    var inFlightFrameCopies: [UInt64: InFlightFrameCopy] = [:]
    var frameCopySequence: UInt64 = 0
    let frameCopyWriter = FrameCopyWriter()
    /// The buffer of each output that shows a client's. One without a readable
    /// source fails a copy. It can never silently fall back to an earlier
    /// composited image.
    var scannedOutBuffers: [UInt64: ScannedOutBuffer] = [:]
    var capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
    var rejectedCaptureCount: UInt64 = 0
    /// Whether work the core gave its device went unfinished for longer
    /// than `renderStallNanoseconds`, while the device reported no loss.
    /// The core then fails every copy and read and takes none after them.
    /// Nothing that work uses can be released or reused, and a wait for it
    /// may never return: only the end of the process gives the device up.
    package internal(set) var isStalled = false

    /// Which of the renderer's copies each snapshot shows, and who shows it.
    let snapshots: SnapshotService

    /// External image hosts that release their own ordered stream use
    /// this notification. Compositor attachments own their retirement.
    package var onSurfaceReleaseSync: ((UInt64) -> Void)?

    /// Whether the render device is lost. The core then admits no work, and
    /// stays so until its owner replaces the device.
    package internal(set) var isDeviceLost = false
    /// Called on the core's owner once for each device the core finds lost,
    /// after it stopped using it.
    package var onDeviceLost: (() -> Void)?

    /// Bring the core up over `gpu`'s Graphite context, with frames drawn by
    /// what `makeComposer` makes, or by Graphite. Returns nil when either
    /// cannot draw on it.
    package init?(
        gpu: GPU,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink,
        makeComposer: ComposerMaker? = nil
    ) {
        guard
            let renderer = Self.makeRenderer(
                on: gpu, resourceHost: resourceHost, wakeSink: asyncRenderWakeSink,
                makeComposer: makeComposer)
        else { return nil }
        self.gpu = gpu
        self.asyncRenderWakeSink = asyncRenderWakeSink
        self.makeComposer = makeComposer
        self.composer = renderer.composer
        self.frameDriver = renderer.driver
        self.pipelineWarmup = unsafe PipelineWarmup(
            context: gpu.graphiteContext, after: renderer.composer?.warmup())
        self.resourceHost = resourceHost
        self.snapshots = resourceHost.snapshots
    }
}

/// Snapshot capture and retirement counters.
package struct RenderCoreSnapshotTelemetry: Sendable, Equatable {
    package var captureAttempts: UInt64 = 0
    package var capturesSucceeded: UInt64 = 0
    package var capturesFailed: UInt64 = 0
    package var retirements: UInt64 = 0

    package init() {}
}

/// Pixels read back from a client texture.
package struct RenderCorePixelCapture: Sendable, Equatable {
    package var pixels: [UInt8]
    package let width: Int
    package let height: Int

    package init(pixels: [UInt8], width: Int, height: Int) {
        self.pixels = pixels
        self.width = width
        self.height = height
    }
}

/// Bounds on outstanding capture work and the adaptive poll interval.
enum RenderCaptureLimits {
    static let maximumPendingPixelJobs = 8
    /// Copies waiting or in flight, across outputs: a recording keeps a few
    /// frames in flight per output.
    static let maximumFrameCopies = 32
    static let maximumPendingPixelBytes = 256 * 1024 * 1024
    static let pollMinimumNanoseconds: UInt64 = 250_000
    static let pollMaximumNanoseconds: UInt64 = 16_000_000
}

/// How long submitted work, a copy or a read may go unfinished before the
/// core counts its device as stalled. A GPU's kernel driver times out a
/// hung job in about this time and reports the device lost; past it, the
/// driver reports nothing at all.
let renderStallNanoseconds: UInt64 = 10_000_000_000
