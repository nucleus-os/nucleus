package import FramePlanning
package import NucleusGraphics
// The presentation-backend boundary: the render core is platform-agnostic and
// trades in these types; the concrete backend (Linux DRM/KMS scanout, a Vulkan
// swapchain, Metal targets) supplies the frame target for its drawing backend.
//
// The render core drives the loop: for each presentable output it asks the
// backend to acquire the GPU image to record into, records the retained tree into
// it through Graphite, and asks the backend to scan out / queue-present it. The
// backend owns the per-output ring/slot or swapchain.

/// The platform presentation backend the agnostic render core drives. Outputs are
/// identified by a stable `UInt64` id (the connector id on Linux, a single id on
/// Android); the backend maps the id to its own per-output state (DRM output +
/// scanout ring, or the swapchain). The core calls it from the core's owner; a
/// backend isolated to an actor can serve only a core that actor owns.
package protocol PresentationBackend: AnyObject {
    associatedtype DrawingTarget

    /// True when the backend's submit is asynchronous and it will explicitly tell
    /// RenderCore when GPU-referenced retired resources are safe to reclaim.
    var defersGpuResourceRetirement: Bool { get }
    /// The outputs that currently have a render destination, in render order.
    func presentableOutputIDs() -> [UInt64]

    /// Whether `outputID` can accept a new frame this turn (e.g. no KMS page flip
    /// is still in flight). The core skips outputs that are not ready.
    func isReadyToPresent(_ outputID: UInt64) -> Bool

    /// Prepare `outputID`'s next target to hold `contentRange`'s colors. The
    /// core calls this before every `acquireTarget`; a backend whose target
    /// format follows its content reallocates here, between frames, so the
    /// frame that first draws a color beyond sRGB is already recorded into
    /// a target that holds it.
    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange)

    /// Derive surface hints from the actual frame before its buffer commits.
    func prepareSurfaceHints(_ frame: PreparedFrame)

    /// Whether the display converts `outputID`'s next frame, composed of
    /// `contentRange`'s colors in sRGB, so the core records it without the
    /// output's final pass. The core asks before every frame its final pass
    /// would convert; a backend that answers true converts the frame it
    /// presents next.
    func convertsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool

    /// Whether `outputID`'s images keep their contents and hold every color of
    /// `contentRange`, so that the core may draw a frame into them itself
    /// instead of into an image it keeps. Such a backend gives every image a
    /// `finalPassTarget`.
    func holdsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool

    /// Acquire the GPU image the core records this frame into for `outputID`
    /// (reserving a writable slot or acquiring the next swapchain image). Returns
    /// nil when no image is available this turn (the core skips the output). The
    /// backend remembers which slot/image it handed out so `present` scans out the
    /// same one.
    func acquireTarget(_ outputID: UInt64) -> DrawingTarget?

    /// Only for acquired images whose contents survive presentation.
    func finalPassTarget(_ outputID: UInt64) -> FinalPassHistory.Target?

    /// Close the backend's frame slot after the renderer successfully submitted
    /// `frame` into the acquired target. WSI uses this to enqueue a fence-bearing
    /// completion marker after Graphite's opaque queue submission.
    func didSubmitTarget(_ frame: RecordedFrame) -> Bool

    /// Hand `frame`, recorded into the image last acquired for its output, to
    /// the display: scan out / queue-present it. Nothing shows it, and the
    /// core settles nothing about it, until the display accepts it.
    func present(_ frame: RecordedFrame) -> PresentationAnswer

    /// Whether the display shows the buffer of `cover`'s client by itself and
    /// `cover`'s area of another image over it, in `outputID`'s next frame.
    /// The core then draws that area alone, or nothing where the display still
    /// has it, and offers the frame with `present` or `presentCovered`.
    func showsCovered(_ cover: ClientCover, outputID: UInt64) -> Bool

    /// Hand over `offer`, which shows the client `showsCovered` agreed to
    /// under the image that covers it now, or under nothing.
    func presentCovered(
        _ offer: FrameOffer, cover: ClientCover, contributions: [FrameContribution]
    ) -> PresentationAnswer

    /// Undo a successful `acquireTarget` whose frame the core could not submit.
    /// WSI consumes the acquire semaphore and releases the checked-out image with
    /// `VK_KHR_swapchain_maintenance1`. DRM returns its recording reservation.
    /// Any submitted GPU use independently retains the target to completion.
    func discardAcquiredTarget(_ outputID: UInt64)

    /// Whether an animation is sampled for the output's next frame, so the frame
    /// is prepared though its revision was already shown. It presents only if
    /// the sample changed something.
    func samplesAnimation(_ outputID: UInt64) -> Bool

    /// Whether the backend needs `outputID` to present this pass even though the
    /// retained tree has no pending damage — e.g. the hardware cursor plane moved and
    /// its new position must reach a commit. The core folds this into its per-output
    /// damage gate alongside the forced-present cases (session lock). Default: false.
    func wantsPresent(_ outputID: UInt64) -> Bool

    /// A pointer the output pass must blend over the clean scene.
    func cursorComposition(_ outputID: UInt64) -> CursorComposition

    /// Called after a render pass in which a display accepted a frame, so the
    /// backend can release any per-frame resources it deferred (e.g. signal a
    /// client buffer's release syncobj).
    func didPresentFrame()
}

extension PresentationBackend {
    package func finalPassTarget(_ outputID: UInt64) -> FinalPassHistory.Target? { nil }
    package func prepareSurfaceHints(_ frame: PreparedFrame) {}
    package var defersGpuResourceRetirement: Bool { false }
    package func didSubmitTarget(_ frame: RecordedFrame) -> Bool { true }
    /// Default: every frame is composed whole.
    package func showsCovered(_ cover: ClientCover, outputID: UInt64) -> Bool { false }
    package func presentCovered(
        _ offer: FrameOffer, cover: ClientCover, contributions: [FrameContribution]
    ) -> PresentationAnswer { .refused }
    /// A backend with no outstanding reservation has nothing to undo.
    package func discardAcquiredTarget(_ outputID: UInt64) {}

    package func samplesAnimation(_ outputID: UInt64) -> Bool { false }
    /// Default: no extra present demand. The DRM backend overrides this to force a
    /// present when the hardware cursor moved with no tree damage.
    package func wantsPresent(_ outputID: UInt64) -> Bool { false }

    package func cursorComposition(_ outputID: UInt64) -> CursorComposition { .init() }

    /// Default: the final pass converts every frame. The DRM backend
    /// overrides this where its primary plane's color pipeline can.
    package func convertsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool {
        false
    }

    package func holdsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool {
        false
    }
}

package protocol DirectScanoutPresenter: PresentationBackend {
    /// Offer the display a client's buffer for `offer`'s output, where one
    /// can fill it by itself.
    func tryDirectScanout(_ offer: FrameOffer) -> DirectScanoutAnswer
}
