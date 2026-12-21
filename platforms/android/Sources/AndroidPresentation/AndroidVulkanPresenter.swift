internal import NucleusGraphics
internal import Renderer
internal import RendererVulkan
internal import VulkanC

// The Android presentation backend — a thin adapter over the shared `SwapchainPresenter`
// (in RendererVulkan). Android surface creation and physical-device qualification happen
// during render-engine bootstrap; this adapter supplies only opaque composite alpha. All the
// swapchain machinery (create/acquire/present/recreate and teardown) lives
// in `SwapchainPresenter` and releases when the presenter does. It conforms to
// `PresentationBackend` by forwarding to the shared presenter, and maps the shared
// `SwapchainStatus` to the JNI-boundary `RenderStatus`.
//
final class AndroidVulkanPresenter: PresentationBackend {
    var acceptSubmission: (() -> Bool)?
    var current: (@Sendable () -> Bool)?

    // The single Android output id (one ANativeWindow surface).
    static let outputID: UInt64 = 1

    let audit: SwapchainAudit?
    var defersGpuResourceRetirement: Bool { audit?.holdingSubmissions == true }
    var sampling = false
    func wantsPresent(_ outputID: UInt64) -> Bool { sampling && outputID == Self.outputID }

    private let swapchain: SwapchainPresenter
    /// Build over the render GPU's device. Its instance must enable
    /// `VK_KHR_surface` + `VK_KHR_android_surface` and its device `VK_KHR_swapchain`
    /// + `VK_KHR_swapchain_maintenance1`
    /// (`VkRequirements` `#if os(Android)`).
    init?(gpu: VulkanRenderGPU, surface: VulkanSurface, audit: SwapchainAudit?) {
        guard
            let swapchain = SwapchainPresenter(
                gpu: gpu, outputID: Self.outputID, surface: surface, audit: audit)
        else {
            return nil
        }
        self.audit = audit
        self.swapchain = swapchain
    }

    /// The presentation the next frame was rendered for; see
    /// `SwapchainPresenter.targetPresentationNanoseconds`.
    var targetPresentationNanoseconds: UInt64? {
        get { swapchain.targetPresentationNanoseconds }
        set { swapchain.targetPresentationNanoseconds = newValue }
    }

    var lastExtentWidth: Int32 { swapchain.lastExtentWidth }
    var lastExtentHeight: Int32 { swapchain.lastExtentHeight }
    var lastStatus: RenderStatus { Self.map(swapchain.lastStatus) }
    var acquisitionDeferred: Bool { swapchain.acquisitionDeferred && current?() == true }

    /// (Re)create the swapchain for the drawable size. Android surfaces are opaque here.
    @discardableResult
    func configure(width: Int32, height: Int32) -> Bool {
        swapchain.configure(width: width, height: height, hasAlpha: false)
    }

    // MARK: PresentationBackend — forwarded to the shared presenter.
    func presentableOutputIDs() -> [UInt64] { swapchain.presentableOutputIDs() }
    func isReadyToPresent(_ outputID: UInt64) -> Bool { swapchain.isReadyToPresent(outputID) }
    /// Android presents sRGB until its wide-color path lands with the Android
    /// render stack plan; the accumulator still follows the content.
    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {
        swapchain.prepareTarget(outputID, contentRange: contentRange)
    }
    func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? {
        guard current?() == true else { return nil }
        return swapchain.acquireTarget(outputID)
    }
    func didSubmitTarget(_ frame: RecordedFrame) -> Bool {
        // Recording already submitted the acquire wait. Register its fence
        // even on revocation so discard never consumes the semaphore twice.
        swapchain.didSubmitTarget(frame) && acceptSubmission?() == true
    }
    private(set) var presentedSerial: UInt64 = 0
    func present(_ frame: RecordedFrame) -> PresentationAnswer {
        let answer = swapchain.present(frame)
        if answer == .accepted { presentedSerial = frame.serial }
        return answer
    }
    func discardAcquiredTarget(_ outputID: UInt64) { swapchain.discardAcquiredTarget(outputID) }
    func didPresentFrame() { swapchain.didPresentFrame() }

    private static func map(_ s: SwapchainStatus) -> RenderStatus {
        switch s {
        case .none: return .none
        case .posted: return .posted
        case .invalidSurface: return .invalid_surface
        case .recreated: return .recreated
        case .acquireFailed: return .acquire_failed
        case .renderFailed: return .render_failed
        case .presentFailed: return .present_failed
        }
    }
}
