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
        report: (OutputFrameReport) -> Void = { _ in }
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
    /// Run `work` with the renderer, on its thread and after everything asked
    /// of it before.
    func onRenderer<Answer: Sendable>(
        _ work: @Sendable (ScanoutRenderer) throws -> Answer
    ) async throws -> Answer {
        let answer = try await renderer.run(work)
        return try requireValue(answer, "the renderer ended")
    }

    /// Publish the scene in `store` as it is now and show it on `id` under
    /// `cursor`, as the desktop's frame request does.
    func renderOutput(
        _ id: UInt64, of store: RetainedTreeStore, cursor: OutputCursor? = nil
    ) async throws -> OutputRenderResult {
        let binding = try requireValue(display.bindings[id], "the output has no binding")
        let publication = try requireValue(
            store.publishScene(), "the store had no room for the scene")
        return await renderOutput(
            id, generation: binding.generation, requestID: 1, publication: publication,
            colorAdjustment: .init(), cursor: cursor, scanout: nil)
    }
}
