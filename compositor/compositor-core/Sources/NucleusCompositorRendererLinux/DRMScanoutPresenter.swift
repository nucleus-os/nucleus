// The DRM/KMS presenter: puts a `CompositorRenderer`'s frames on connectors. It
// owns the GBM device, a `DrmOutput` (KMS atomic flip) per output with a
// double-buffered ring of GBM scanout buffers (each imported as a Vulkan image +
// a KMS framebuffer), connected-output self-enumeration, the DRM event pump, VT
// session pause/resume, direct scanout of client buffers, and the cursor plane.
// It conforms to `PresentationBackend`: `RenderCore.renderReady(backend:)` asks
// it to reserve a writable slot's image, records the retained tree into it,
// and asks it to flip.
//
// LIFETIME: every object retains its parent — a scanout slot its framebuffer
// and buffer, a framebuffer the DRM device, a buffer the GBM device, an image
// the Vulkan device — so releasing the presenter releases its graph in any
// order. The only explicit step is `prepareShutdown()`, the atomic commit that
// disables the outputs.

import NucleusDrm
import Glibc
import NucleusCompositorDrmC
internal import NucleusRenderModel
internal import NucleusRenderer
package import NucleusRendererVulkan
internal import Vulkan
internal import VulkanC

/// The DRM/KMS presentation backend. Constructed at compositor bring-up with the
/// DRM master fd; outputs are attached as the display layout resolves; the reactor
/// drives `renderOutput`. `@MainActor`: the render path runs on the main-loop
/// executor alongside Wayland and DRM ownership.
@MainActor
@safe package final class DRMScanoutPresenter: PresentationBackend {
    package typealias GPU = VulkanRenderGPU

    package var defersGpuResourceRetirement: Bool { true }
    /// The render device whose frames this presenter scans out.
    package let renderer: CompositorRenderer
    var core: RenderCore<VulkanRenderGPU> { renderer.core }

    /// GBM on the display device: the cursor buffers, and the scanout
    /// buffers when the renderer's GPU drives the display.
    let gbm: GbmDeviceLifetime
    let scanoutAllocation: ScanoutAllocation

    /// The primary node the session displays on, opened through the seat.
    let drmDevice: DrmDeviceLifetime
    var drmDeviceFd: Int32 { drmDevice.fileDescriptor }
    let drmCaps: DrmCaps
    let presentationClock: DrmPresentationClock
    package var presentationClockID: UInt32 {
        DrmPresentationClock.clockID
    }

    var bindings: [UInt64: RenderOutputBinding] = [:]
    package var bindingGenerations: [UInt64: UInt64] { bindings.mapValues(\.generation) }
    /// Bindings a session resume found still held: their kernel state is
    /// unknown after another DRM master ran, so they attach again.
    var staleBindings: Set<UInt64> = []
    /// Register each write before attempting export or KMS handoff.
    /// Even a retired output can have a rejected frame still in flight.
    var framesAwaitingGpuCompletion: [CompositeFrame] = []
    /// Borrowed page-flip user_data must remain valid even if a replaced driver's
    /// kernel queues a late callback. These are released with the DRM runtime.
    var retiredFlipTokens: [DrmPageFlipToken] = []
    /// Source of per-binding generations (see `RenderOutputBinding.generation`).
    var nextBindingGeneration: UInt64 = 0
    /// Last successfully attached whole-device assignment set. Topology discovery
    /// uses it to keep valid connector/CRTC/plane pipelines stable.
    var appliedTopologySnapshot: OutputTopologySnapshot?
    var nextTopologyGeneration: UInt64 = 1
    var nextPresentationSubmissionID: UInt64 = 1
    /// The most recently discovered, globally allocated topology. Discovery does
    /// not mutate live KMS state; the composition root chooses which assignments
    /// to attach and then commits the successful subset.
    var pendingTopology:
        (
            inventory: DrmTopologyInventory,
            result: DrmTopologyPlanningResult
        )?
    var backendState: DrmBackendState = .resuming

    package var onOutputReady: (@MainActor (UInt64, UInt64) -> Void)?

    /// Internal present-report seam installed by the composition root. Composite
    /// submissions carry their exact frame serial; direct scanout carries serial zero.
    /// The acceptance timestamp is sampled immediately after the successful atomic
    /// commit. Page flips carry the same serial.
    package var onOutputSubmitted:
        (
            @MainActor (
                _ outputID: UInt64, _ outputGeneration: UInt64,
                _ submissionID: UInt64, _ frameSerial: UInt64,
                _ atomicCommitAcceptedNs: UInt64, _ sampledClientSurfaceIDs: [UInt64]
            ) -> Void
        )?
    /// A commit of the cursor plane alone flipped at the timestamp, as the
    /// output's presentation `sequence`.
    package var onCursorPresented:
        (@MainActor (_ outputID: UInt64, _ presentationNs: UInt64, _ sequence: UInt64) -> Void)?
    package var onOutputPresented:
        (
            @MainActor (
                _ outputID: UInt64, _ outputGeneration: UInt64,
                _ submissionID: UInt64, _ frameSerial: UInt64,
                _ presentationNs: UInt64, _ sequence: UInt64,
                _ variableRefresh: Bool,
                _ fenceTelemetry: CompositeFenceTelemetry
            ) -> Void
        )?
    package var onOutputPresentationDiscarded:
        (
            @MainActor (
                _ outputID: UInt64,
                _ outputGeneration: UInt64,
                _ submissionID: UInt64,
                _ frameSerial: UInt64
            ) -> Void
        )?

    /// Refcounts GEM handles imported for client-buffer scanout, so two
    /// buffers sharing an underlying dmabuf don't close each other's handle.
    let gemHandleTable: GemHandleTable

    // Direct-scanout. The primary plane's advertised (format, modifier) set per
    // output, cached at attach — the last check the per-surface evaluator runs.
    // Empty when another device displays the renderer's frames: a client's
    // buffer is the renderer GPU's, in a layout the display device cannot
    // take. The
    // composition root pushes one `ScanoutCandidate` per output each frame
    // (`setScanoutCandidates`); the backend evaluates it against these formats.
    var primaryPlaneFormats: [UInt64: FormatSet] = [:]
    var scanoutCandidates: [UInt64: ScanoutCandidate] = [:]
    /// Per-surface (keyed by client surface id) KMS-importable copy of the client's opaque
    /// dmabuf, retained for potential direct scanout. Imported to a
    /// framebuffer on demand by `clientScanoutFramebuffer`; replaced on the next commit
    /// and dropped at surface teardown.
    var clientScanoutBuffers: [UInt64: ClientScanoutBuffer] = [:]
    /// Which client surface each output is scanning out — front (latched)
    /// + pending (in-flight), rotated on flip-completion. Drives deferred client-buffer
    /// release: a buffer is held from submit until the flip that replaces it.
    var scanoutSurfaces = ScanoutSurfaceTracker()
    /// Last logged decision string per output, so the per-frame evaluation logs only
    /// on a transition (eligible ↔ a specific block reason), not every vblank.
    var lastScanoutDecision: [UInt64: String] = [:]
    /// What each output's primary plane converts the composition it presents
    /// next with, where it takes the final pass's place.
    var compositionPlaneColors: [UInt64: DrmPlaneColorSolution] = [:]
    /// The outputs whose last frame the primary plane converted.
    var planeConvertedCompositions: Set<UInt64> = []
    /// What each output's primary plane converts each buffer space with,
    /// and the output color pipeline it was solved for.
    var planeColorSolutions:
        [UInt64:
            [SurfaceColorSpace: (pipeline: OutputColorPipeline, solution: DrmPlaneColorSolution?)]] =
            [:]
    var scanoutEligibilityChangeCount: UInt64 = 0

    // Hardware cursor plane. The compositor-global cursor image (retained
    // ARGB pixels + hotspot + size) and live pointer position, pushed by the composition
    // root. Each plane uploads the latest pixels on its next visible commit.
    // A position change alone reuses the image.
    var cursorPixels: [UInt8] = []
    var cursorImageWidth: UInt32 = 0
    var cursorImageHeight: UInt32 = 0
    var cursorHotspotX: Int32 = 0
    var cursorHotspotY: Int32 = 0
    var cursorX: Double = 0
    var cursorY: Double = 0
    /// Outputs that need a present this pass to carry a cursor-plane update with no
    /// tree damage (the pointer moved / the image changed). Consumed by `wantsPresent`
    /// and cleared per output on a successful present.
    var cursorPresentDirty: Set<UInt64> = []
    var forcedPresentOutputIDs: Set<UInt64> = []
    /// Captures waiting for their output's next commit, captures whose
    /// commit awaits its flip, and flipped captures the controller is still
    /// writing.
    var writebackRequests: [UInt64: WritebackCapture] = [:]
    var writebacksAwaitingFlip: [UInt64: WritebackCapture] = [:]
    var writebacksBeingWritten: [UInt64: WritebackCapture] = [:]

    /// Writebacks and rejected writes have no future page flip to wake a
    /// blocked output. Wait on the final writer's sync file in the reactor.
    package var pendingCompletionFences: [Int32] {
        let writes = framesAwaitingGpuCompletion.compactMap { frame -> Int32? in
            guard frame.binding?.waitingForSlot == true, frame.sync.syncFd >= 0 else { return nil }
            return frame.sync.syncFd
        }
        return writes
            + writebacksBeingWritten.values.map { unsafe $0.outFence.pointee }.filter { $0 >= 0 }
    }
    /// The driver's max cursor size (the cursor BO dimensions), queried once. Falls
    /// back to 64×64 when the caps are unavailable.
    lazy var cursorPlaneSize: (width: UInt32, height: UInt32) = {
        return (
            drmCaps.cursorWidth > 0 ? UInt32(drmCaps.cursorWidth) : 64,
            drmCaps.cursorHeight > 0 ? UInt32(drmCaps.cursorHeight) : 64
        )
    }()

    /// Bring up the render core + the DRM/KMS backend over the DRM master fd:
    /// create the agnostic core (Vulkan instance/device, Graphite context, frame
    /// driver), then a GBM device over the fd. Returns nil when the GPU/GBM stack
    /// is unavailable (a fatal bring-up failure).
    init(
        renderer: CompositorRenderer, display: DrmDeviceLifetime, gbm: GbmDeviceLifetime,
        scanoutAllocation: ScanoutAllocation, drmCaps: DrmCaps
    ) {
        self.renderer = renderer
        self.drmDevice = display
        self.gbm = gbm
        self.scanoutAllocation = scanoutAllocation
        self.drmCaps = drmCaps
        self.presentationClock = DrmPresentationClock(
            kernelUsesMonotonic: drmCaps.timestampMonotonic)
        self.gemHandleTable = GemHandleTable(device: display)
    }

    /// Suspend the session on VT-switch-away. This never blocks the main actor.
    /// Outstanding kernel presentation state leaves the backend in `.pausing`;
    /// the composition root retries without admitting new presents and
    /// acknowledges libseat only on a terminal result.
    @discardableResult
    package func pauseSessionChecked() -> RendererRetirementResult {
        switch backendState {
        case .inactive:
            return .complete
        case .failed:
            return .failed
        case .pausing:
            break
        case .active, .resuming:
            backendState = .pausing
        }
        switch retireOutputs(Set(bindings.keys)) {
        case .draining:
            return .draining
        case .failed:
            // A libseat disable notification may arrive after logind has
            // already revoked device access. Preserve every scanout owner and
            // acknowledge the seat transition; after libseat restores access,
            // the enable path force-reattaches the topology transactionally.
            rendererDrmLog.warning(
                "session pause could not disable outputs; preserving them for resume recovery")
            pendingTopology = nil
            backendState = .inactive
            return .failed
        case .complete:
            break
        }
        pendingTopology = nil
        backendState = .inactive
        return .complete
    }

    /// Resume starts a recovery transaction. Presentation remains disabled until
    /// the composition root discovers, applies, and commits a complete topology.
    @discardableResult
    package func resumeSessionChecked() -> Bool {
        guard case .inactive = backendState else {
            return backendState.admitsPresentation
        }
        backendState = .resuming
        guard DrmCapabilities.enableAtomicModesetting(fd: drmDeviceFd) else {
            rendererDrmLog.error(
                "session resume could not restore required DRM client capabilities "
                    + "errno=\(rendererErrno())")
            backendState = .inactive
            return false
        }
        staleBindings = Set(bindings.keys)
        return true
    }

    /// `PresentationBackend` lifecycle entry points. The composition root uses
    /// the checked variants above so session-control failure can fail closed.
    package func pauseSession() {
        _ = pauseSessionChecked()
    }

    package func resumeSession() {
        _ = resumeSessionChecked()
    }

    /// Disable every live output without waiting. The compositor calls this while
    /// its reactor still owns DRM readiness; `.draining` means keep the loop alive
    /// and retry while every scanout owner remains retained. Releasing the
    /// presenter afterwards, or after giving up, ends the rest.
    package func prepareShutdown() -> RendererRetirementResult {
        retireOutputs(Set(bindings.keys))
    }

    // MARK: - Release

    /// Submitted frames still use the ring images and render semaphores, so
    /// releasing waits for the GPU. Every other object retains what it was
    /// created on — framebuffers their buffers and the DRM device, buffers the
    /// GBM device, images the Vulkan device — and releases in any order; a
    /// framebuffer the kernel still scans out is removed with it.
    isolated deinit {
        renderer.waitForGpuIdle()
        for outputID in bindings.keys { core.detachOutputGeometry(outputID: outputID) }
        rendererDrmLog.info("released")
    }
}
