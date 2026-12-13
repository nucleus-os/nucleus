// The presentation-backend boundary: the render core is platform-agnostic and
// trades in these types; the concrete backend (Linux DRM/KMS scanout, a Vulkan
// swapchain, Metal targets) implements the protocol. No DRM, swapchain, or GPU
// API type appears in any signature here — the backend names its GPU, and the
// frame target it hands back from `acquireTarget` is that GPU's.
//
// The render core drives the loop: for each presentable output it asks the
// backend to acquire the GPU image to record into, records the retained tree into
// it through Graphite, and asks the backend to scan out / queue-present it. The
// backend owns output discovery, the per-output ring/slot or swapchain, page-flip
// / present pacing, and session lifecycle.

/// The result for one scheduled output. Only a submission or a proven
/// unchanged image acknowledges the revision. A submission can still be
/// discarded before presentation.
package enum OutputRenderOutcome: Sendable, Equatable {
    package enum Failure: Sendable, Equatable {
        case unavailable, planning, acquisition, recording, finalization
    }

    case unchanged
    case submitted
    case blocked
    case rejected
    case failed(Failure)
}

/// The platform presentation backend the agnostic render core drives. Outputs are
/// identified by a stable `UInt64` id (the connector id on Linux, a single id on
/// Android); the backend maps the id to its own per-output state (DRM output +
/// scanout ring, or the swapchain). `@MainActor` because the render path runs on
/// the compositor's single main-loop thread, alongside the retained store.
@MainActor
package protocol PresentationBackend: AnyObject {
    /// The GPU backend whose frame targets this presentation backend hands out.
    associatedtype GPU: RenderGPU

    /// True when the backend's submit is asynchronous and it will explicitly tell
    /// RenderCore when GPU-referenced retired resources are safe to reclaim.
    var defersGpuResourceRetirement: Bool { get }
    /// The outputs that currently have a render destination, in render order.
    func presentableOutputIDs() -> [UInt64]

    /// Whether `outputID` can accept a new frame this turn (e.g. no KMS page flip
    /// is still in flight). The core skips outputs that are not ready.
    func isReadyToPresent(_ outputID: UInt64) -> Bool

    /// Attempt to present `outputID` by scanning out a client buffer directly on the
    /// primary plane, bypassing composition entirely (no `acquireTarget`/record).
    /// Returns the client surface whose buffer the output now scans out; the core
    /// then skips composing it, and either copies the buffer for the output's frame
    /// copies, waiting on its acquire, or drops that acquire. Returns nil when the
    /// output is not eligible or the direct flip failed, and the core falls back to
    /// compositing it normally. Default: nil (never direct-scanout — the WSI/Android
    /// backend always composites).
    func tryDirectScanout(_ outputID: UInt64) -> UInt64?

    /// Prepare `outputID`'s next target to hold `contentRange`'s colors. The
    /// core calls this before every `acquireTarget`; a backend whose target
    /// format follows its content reallocates here, between frames, so the
    /// frame that first draws a color beyond sRGB is already recorded into
    /// a target that holds it.
    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange)

    /// Whether the display converts `outputID`'s next frame, composed of
    /// `contentRange`'s colors in sRGB, so the core records it without the
    /// output's final pass. The core asks before every frame its final pass
    /// would convert; a backend that answers true converts the frame it
    /// presents next.
    func convertsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool

    /// Acquire the GPU image the core records this frame into for `outputID`
    /// (reserving a writable slot or acquiring the next swapchain image). Returns
    /// nil when no image is available this turn (the core skips the output). The
    /// backend remembers which slot/image it handed out so `present` scans out the
    /// same one.
    func acquireTarget(_ outputID: UInt64) -> GPU.FrameTarget?

    /// Close the backend's frame slot after the renderer successfully submitted
    /// work for the acquired target. WSI uses this to enqueue a fence-bearing
    /// completion marker after Graphite's opaque queue submission.
    func didSubmitTarget(_ outputID: UInt64) -> Bool

    /// Scan out / queue-present the image last acquired for `outputID` (the frame
    /// the core just recorded). Returns true on a successful flip/present.
    func present(_ outputID: UInt64) -> Bool

    /// Undo a successful `acquireTarget` whose frame the core could not submit.
    /// WSI consumes the acquire semaphore and releases the checked-out image with
    /// `VK_KHR_swapchain_maintenance1`. DRM returns its recording reservation.
    /// Any submitted GPU use independently retains the target to completion.
    func discardAcquiredTarget(_ outputID: UInt64)

    /// Whether the backend needs `outputID` to present this pass even though the
    /// retained tree has no pending damage — e.g. the hardware cursor plane moved and
    /// its new position must reach a commit. The core folds this into its per-output
    /// damage gate alongside the forced-present cases (session lock). Default: false.
    func wantsPresent(_ outputID: UInt64) -> Bool

    /// A pointer the output pass must blend over the clean scene.
    func cursorComposition(_ outputID: UInt64) -> CursorComposition

    /// Called after a render pass in which at least one output presented, so the
    /// backend can release any per-frame resources it deferred (e.g. signal a
    /// client buffer's release syncobj).
    func didPresentFrame()

    /// Suspend presentation (VT-switch-away on Linux; surface loss on Android).
    func pauseSession()

    /// Resume presentation (VT-switch-back on Linux; surface re-create on Android).
    func resumeSession()
}

extension PresentationBackend {
    package var defersGpuResourceRetirement: Bool { false }
    package func didSubmitTarget(_ outputID: UInt64) -> Bool { true }
    /// A backend with no outstanding reservation has nothing to undo.
    package func discardAcquiredTarget(_ outputID: UInt64) {}

    /// Default: no extra present demand. The DRM backend overrides this to force a
    /// present when the hardware cursor moved with no tree damage.
    package func wantsPresent(_ outputID: UInt64) -> Bool { false }

    package func cursorComposition(_ outputID: UInt64) -> CursorComposition { .init() }

    /// Default: never direct-scanout. The DRM backend overrides this; the WSI/Android
    /// backend always composites.
    package func tryDirectScanout(_ outputID: UInt64) -> UInt64? { nil }

    /// Default: the final pass converts every frame. The DRM backend
    /// overrides this where its primary plane's color pipeline can.
    package func convertsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool {
        false
    }
}
