package import NucleusAppHostProtocols
package import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import Tracy

// The platform-agnostic render core: the Graphite frame driver, the
// authoritative `RetainedTreeStore`, client surface/texture registration, and
// per-output frame recording into a borrowed GPU image. It owns nothing
// platform-specific — no GPU API, no DRM/KMS, no swapchain. The device, queue,
// Graphite context, and every GPU-API resource belong to its `RenderGPU`.
// Presentation is a `PresentationBackend` over the same GPU;
// `renderReady(backend:)` drives the loop by asking the backend to acquire the
// image to record into and to present what was recorded.
//
// LIFETIME INVARIANT (mirrors the GPU teardown contract): scanout/swapchain
// surfaces are transient — the backend hands a borrowed image to `recordFrame`,
// which wraps a Graphite surface over it for exactly one frame and drops it before
// returning, so no long-lived Skia surface outlives its backing image. The only
// long-lived GPU objects the core owns are the frame driver's accumulators/
// registry; imported client images belong to the GPU. Every one of them keeps
// the device alive, so they release in any order.

/// The agnostic render core. Constructed once at bring-up over its GPU (no
/// platform fd); a `PresentationBackend` is supplied per render pass. `store` is the shared
/// retained tree the layers commit sink writes into. `@MainActor`: the render
/// path runs on the main-loop thread (the layers commit sink and retained store
/// are already main-actor-isolated).
@MainActor
/// Main-actor isolation serializes every C++ RAII value.
@safe package final class RenderCore<GPU: RenderGPU> {
    /// The authoritative retained tree; the commit sink folds transactions in.
    package let store: RetainedTreeStore
    package let resourceHost: SwiftResourceHost

    /// The device, queue, and Graphite context, and every GPU-API resource.
    package let gpu: GPU
    let asyncRenderWakeSink: any AsyncRenderWakeSink

    var context: nucleus.skia.GraphiteContext { unsafe gpu.graphiteContext }
    var frameDriver: FrameDriver?
    /// The warm-up compiling the current context's pipelines, so no frame
    /// waits on a compile; dropped before the context goes.
    var pipelineWarmup: PipelineWarmup?

    /// Releasing the core releases its render resources and reports each
    /// client surface whose import released.
    isolated deinit {
        shutdownRenderResources()
    }

    // Per-output presentation geometry (the agnostic `RenderTarget` the FramePlan
    // walk is parameterized by), keyed by output id. The backend registers each
    // output's geometry via `attachOutputGeometry`; `recordFrame` looks it up.
    var outputTargets: [UInt64: RenderTarget] = [:]
    /// Each output's display color and the depth of its buffers, which the
    /// backend sets; with a gamma ramp and night light, what its final pass
    /// converts its composition with. An output without one presents its
    /// composition as it is.
    var outputColors: [UInt64: (color: OutputColorState, targetBits: Int)] = [:]
    /// Headroom an output's host reports for the display it shows on, which
    /// its own color state cannot know: an application window's.
    var outputHeadrooms: [UInt64: Float] = [:]
    var outputGammaRamps: [UInt64: OutputGammaRamp] = [:]
    var nightLightKelvin: Double?
    /// Whether each output's final pass leaves sRGB as it is, worked out when
    /// first asked after its pipeline changed.
    /// Each output's `outputScanoutSpace`, cached; a stored nil is an output
    /// that shows no client space as it is.
    var outputScanoutSpaces: [UInt64: SurfaceColorSpace?] = [:]
    var outputsNeedingInitialFrame: Set<UInt64> = []
    var outputPresentationLedger = OutputPresentationLedger()
    var frameSerial: UInt64 = 0
    package internal(set) var lastSubmittedSerial: UInt64 = 0
    package internal(set) var lastFrameTelemetry = RenderFrameTelemetry()
    /// All client textures in the frame plan, including SHM and buffers already ready.
    package internal(set) var lastFrameSampledSurfaceIDs: [UInt64] = []
    /// Only the subset with an acquire fence consumed by this submission.
    package internal(set) var lastFrameAcquiredSurfaceIDs: [UInt64] = []
    var pendingFrameTelemetry: [RenderFrameTelemetry] = []
    let telemetryClock = ContinuousClock()
    var lastFrameRenderStarted: ContinuousClock.Instant?
    var clientCommitInstants: [UInt64: ContinuousClock.Instant] = [:]
    /// Each client surface's declared color space, where it isn't sRGB.
    var clientColorSpaces: [UInt64: ClientSurfaceColor] = [:]
    var lastFrameReferencedCommitInstants: [UInt64: ContinuousClock.Instant] = [:]
    var presentedCommitsAwaitingRevisionAck: [UInt64: ContinuousClock.Instant] = [:]

    var pendingShmUploads = PendingShmUploadQueue()
    /// Owns upload/image values only until the enclosing frame commits or rolls
    /// back on the main render actor.
    @safe struct StagedShmUpload {
        var pending: PendingShmUpload
        var texture: nucleus.skia.UploadTexture
        var image: nucleus.skia.Image
    }
    var stagedShmUploads: [UInt64: StagedShmUpload] = [:]
    var clientUploadTextures: [UInt64: nucleus.skia.UploadTexture] = unsafe [:]
    var retiredClientUploadTextures: [(serial: UInt64, texture: nucleus.skia.UploadTexture)] =
        unsafe []
    /// A staged client image waiting for the next frame, with the content
    /// revision its surface takes when the GPU owner transfers it.
    struct PendingClientUpload {
        var upload: ClientUpload
        var generation: UInt64
    }
    /// The newest upload of each client surface not yet transferred. A newer
    /// upload replaces a waiting one, whose rows its producer staged again.
    var pendingClientUploads: [UInt64: PendingClientUpload] = [:]
    /// An upload the GPU owner staged, with the image of the texture that
    /// holds it once the staged transfers are submitted.
    @safe struct StagedClientUpload {
        var iosurfaceID: UInt64
        var pending: PendingClientUpload
        var image: nucleus.skia.Image
    }
    var nextSnapshotContentRevision: UInt64 = 1
    package internal(set) var snapshotTelemetry = RenderCoreSnapshotTelemetry()
    package internal(set) var outputAcquisitionCount: UInt64 = 0
    package internal(set) var clientUploadStats = RenderCoreClientUploadStats()
    var nextSurfaceId: UInt32 = 1
    var nextContentGeneration: UInt64 = 1
    var nextCaptureRequestID: UInt64 = 1

    /// Keeps a client texture's readback and the surface it read alive until
    /// completion on the main actor; neither crosses an actor or outlives the
    /// context.
    @safe final class PendingPixelCaptureJob {
        let readback: nucleus.skia.SurfaceReadback
        var retainedSurface: nucleus.skia.Surface?
        let width: Int
        let height: Int
        let byteCount: Int
        let startedAt: ContinuousClock.Instant
        var completion: (@MainActor (RenderCorePixelCapture?) -> Void)?

        init(
            readback: nucleus.skia.SurfaceReadback,
            retainedSurface: nucleus.skia.Surface?,
            width: Int,
            height: Int,
            byteCount: Int,
            startedAt: ContinuousClock.Instant,
            completion: @escaping @MainActor (RenderCorePixelCapture?) -> Void
        ) {
            unsafe self.readback = unsafe readback
            unsafe self.retainedSurface = unsafe retainedSurface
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
    let frameCopyWriter = FrameCopyWriter()
    /// The client surface each output scanned out directly in its latest
    /// frame; absent when the output composited it.
    var scannedOutSurfaces: [UInt64: UInt64] = [:]
    /// Each output's count of frames shown, which numbers frame copies.
    var shownFrameCounts: [UInt64: UInt64] = [:]
    var capturePollDelayNanoseconds = RenderCaptureLimits.pollMinimumNanoseconds
    var rejectedCaptureCount: UInt64 = 0
    package internal(set) var captureWorkStalled = false

    // Snapshot registry: refcounted snapshot handles over the texture registry.
    let snapshots: SnapshotService

    /// Hook the presentation backend installs so the core can tell it a client
    /// surface's previous backing is no longer referenced (the backend signals the
    /// buffer's release syncobj). No-op when no backend uses release sync (Android).
    package var onSurfaceReleaseSync: ((UInt64) -> Void)?

    /// Session-lock composition, per output. `nil` is the normal unlocked path. When
    /// non-nil the compositor is locked and `recordFrame` composites only the listed
    /// lock-surface contexts for the output over the opaque ground; an absent or empty
    /// entry blanks that output entirely. This is the single scanout choke point that
    /// enforces the ext-session-lock `locked` invariant — no unlocked pixel can reach
    /// glass regardless of which scene authority authored it (see `PresentationWalk`).
    /// Set through `setLockComposition` by the composition root each frame from the
    /// authoritative window model.
    package internal(set) var lockComposition: [UInt64: Set<ContextID>]?
    /// The retained layer contexts each presentation target is allowed to walk.
    ///
    /// A compositor output defaults to the compositor context. Standalone
    /// clients associate their scene context here and install exact traversal
    /// entry roots below for each swapchain surface.
    var outputRootContexts: [UInt64: [ContextID]] = [:]
    /// Optional traversal-entry allowlist for each presentation target. `nil` means
    /// every root in `outputRootContexts`; a present-but-empty set intentionally
    /// renders only the opaque ground. Standalone multi-surface clients install
    /// the published window root belonging to each native surface here, so overlapping
    /// windows in one retained context cannot leak into another swapchain.
    var outputRootLayerIDs: [UInt64: [UInt64]] = [:]

    /// Set when `lockComposition` last changed and a forced redraw has not yet
    /// presented. A lock beginning need not damage the retained tree (non-lock windows
    /// stay hosted; the blank is a composition-time filter), so the damage gate alone
    /// would leave stale unlocked content on screen. This forces the transition frame.
    var lockCompositionGeneration: UInt64 = 0

    /// Bring the core up over `gpu`'s Graphite context. Returns nil when
    /// Graphite cannot record on it.
    package init?(
        gpu: GPU,
        store: RetainedTreeStore,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) {
        guard
            let driver = unsafe FrameDriver(
                context: gpu.graphiteContext,
                resourceHost: resourceHost,
                wakeSink: asyncRenderWakeSink)
        else { return nil }
        self.gpu = gpu
        self.asyncRenderWakeSink = asyncRenderWakeSink
        self.frameDriver = driver
        self.pipelineWarmup = unsafe PipelineWarmup(context: gpu.graphiteContext)
        self.store = store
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

/// Client SHM upload counters.
package struct RenderCoreClientUploadStats: Sendable, Equatable {
    package var enqueued: UInt64 = 0
    package var coalesced: UInt64 = 0
    package var uploaded: UInt64 = 0
    package var failed: UInt64 = 0
    package var pendingBytes: UInt64 = 0
    package var fullSizeOwnedAllocations: UInt64 = 0
    package var ownedAllocationBytes: UInt64 = 0
    package var bytesCopied: UInt64 = 0
    /// Visible bytes handed to Graphite, including restaging after rollback.
    package var stagedBytes: UInt64 = 0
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
    static let stallNanoseconds: UInt64 = 10_000_000_000
}
