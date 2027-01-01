#if os(Windows)
import FrameExecution
import BitmeadowGraphics
import BitmeadowPresentation
import Renderer
import RendererVulkan

/// One render-thread swapchain. Revocation can race recording. Register the
/// completion fence even when the submitted image must then be discarded.
final class WindowsSwapchainOutput: PresentationBackend {
    let swapchain: SwapchainPresenter
    let id: UInt64
    let bridge: WindowsRenderBridge
    var generation: UInt64 = 0
    var sampling = false
    var published = false
    var drawn = false
    var launchCheck: DesktopLaunchCheck?
    var requested = false
    var retry = false
    var lastSubmission: UInt64 = 0
    var next: UInt64 = 0

    init(swapchain: SwapchainPresenter, id: UInt64, bridge: WindowsRenderBridge) {
        self.swapchain = swapchain
        self.id = id
        self.bridge = bridge
    }

    func presentableOutputIDs() -> [UInt64] { swapchain.presentableOutputIDs() }
    func wantsPresent(_ outputID: UInt64) -> Bool { sampling && outputID == id }
    func isReadyToPresent(_ outputID: UInt64) -> Bool {
        bridge.current(id, generation) && swapchain.isReadyToPresent(outputID)
    }
    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {
        swapchain.prepareTarget(outputID, contentRange: contentRange)
    }
    func acquireTarget(_ outputID: UInt64) -> SwapchainPresenter.DrawingTarget? {
        guard bridge.current(id, generation) else { return nil }
        return swapchain.acquireTarget(outputID)
    }
    func didSubmitTarget(_ frame: RecordedFrame) -> Bool {
        swapchain.didSubmitTarget(frame) && bridge.current(id, generation)
    }
    func present(_ frame: RecordedFrame) -> PresentationAnswer { swapchain.present(frame) }
    func discardAcquiredTarget(_ outputID: UInt64) { swapchain.discardAcquiredTarget(outputID) }
    func didPresentFrame() { swapchain.didPresentFrame() }
}
#endif
