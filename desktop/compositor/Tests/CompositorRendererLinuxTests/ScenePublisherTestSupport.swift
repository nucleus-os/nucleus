internal import NucleusRendering
import RenderModel
import Testing

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

extension ScenePublisher {
    /// Publish the scene as it is now and show it through `backend`, which
    /// may scan client buffers out.
    @discardableResult
    func renderWithScanout<Backend: DirectScanoutPresenter>(
        backend: Backend, outputs: [UInt64]? = nil,
        report: (UInt64, OutputRenderOutcome, RenderFrameTelemetry?) -> Void = { _, _, _ in }
    ) -> Bool where Backend.DrawingTarget == GPU.FrameTarget, GPU: ScanoutImageExchange {
        guard let publication = publish() else {
            Issue.record("the store had no room for the scene")
            return false
        }
        return core.renderWithScanout(
            backend: backend, outputs: outputs, adopted: publication, report: report)
    }
}

extension DRMScanoutPresenter {
    /// Publish `scene` as it is now and show it on `id` under `cursor`, as
    /// the desktop's frame request does.
    func renderOutput(
        _ id: UInt64, of scene: ScenePublisher<VulkanRenderGPU>, cursor: OutputCursor? = nil
    ) throws -> OutputRenderResult {
        renderOutput(
            id, adopted: try requireValue(scene.publish(), "the store had no room for the scene"),
            cursor: cursor, scanout: nil)
    }
}
