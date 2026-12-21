// One window's presentation: a Vulkan swapchain over its HWND, on the device
// every window shares. The host supplies the window's size and published
// content; the output records the scene into the swapchain's next image and
// presents it. FIFO presentation paces the frames to the display.

#if os(Windows)
package import NucleusPresentation
import Renderer
import RendererVulkan

@MainActor
package final class WindowsSwapchainOutput {
    package let outputID: UInt64
    private let scene: ScenePublisher<VulkanRenderGPU>
    private let swapchain: SwapchainPresenter
    /// A minimized or zero-sized window presents nothing.
    package private(set) var isVisible = false

    init?(scene: ScenePublisher<VulkanRenderGPU>, outputID: UInt64, surface: VulkanSurface) {
        guard
            let swapchain = SwapchainPresenter(
                gpu: scene.core.gpu, outputID: outputID, surface: surface)
        else { return nil }
        self.scene = scene
        self.outputID = outputID
        self.swapchain = swapchain
    }

    /// The swapchain belongs to this actor, so its release runs there.
    isolated deinit {}

    /// Size the swapchain to the window's client area, in pixels, at
    /// `scale` pixels per logical point. False when the swapchain cannot be
    /// made at that size.
    package func resize(pixelWidth: Int32, pixelHeight: Int32, scale: Double) -> Bool {
        guard pixelWidth > 0, pixelHeight > 0 else {
            isVisible = false
            return true
        }
        guard swapchain.configure(width: pixelWidth, height: pixelHeight, hasAlpha: false) else {
            isVisible = false
            return false
        }
        isVisible = true
        let width = max(1, swapchain.lastExtentWidth)
        let height = max(1, swapchain.lastExtentHeight)
        scene.core.attachOutputGeometry(
            outputID: outputID, logicalX: 0, logicalY: 0,
            logicalWidth: Double(width) / scale, logicalHeight: Double(height) / scale,
            pixelWidth: UInt32(width), pixelHeight: UInt32(height),
            fractionalScale: scale)
        return true
    }

    /// Stop presenting until the next resize: the window is minimized.
    package func suspend() {
        isVisible = false
    }

    package func publish(contextID: UInt32, root: UInt64?) {
        scene.setOutputRoots(
            outputID: outputID, contextID: contextID, rootLayerIDs: root.map { [$0] } ?? [])
    }

    /// Advance the scene's layer animations to `target` and present the
    /// window's output. `consumed` says the frame presented what changed;
    /// `needsFrame` that another frame must follow.
    package func render(at target: FrameTarget) -> (consumed: Bool, needsFrame: Bool) {
        let animating = scene.store.evaluateAnimations(
            atPresentationNs: target.presentationNanoseconds)
        guard isVisible, swapchain.isReadyToPresent(outputID) else {
            return (false, animating)
        }
        swapchain.targetPresentationNanoseconds = target.presentationNanoseconds
        defer { swapchain.targetPresentationNanoseconds = nil }
        scene.renderReady(backend: swapchain)
        let failed: Bool =
            switch swapchain.lastStatus {
            case .acquireFailed, .renderFailed, .presentFailed, .invalidSurface: true
            case .none, .posted, .recreated: false
            }
        return (!failed, animating || failed)
    }

    package func detach() {
        scene.detachOutput(outputID)
    }
}
#endif
