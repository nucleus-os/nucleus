import FrameExecution
internal import BitmeadowRendering
import BitmeadowGraphics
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
    /// Run `work` with the renderer at `place`, on its thread and after
    /// everything asked of it before.
    func onRenderer<Answer: Sendable>(
        at place: Int = 0, _ work: @Sendable (ScanoutRenderer) throws -> Answer
    ) async throws -> Answer {
        let renderer = try requireValue(renderers[place], "no renderer at \(place)")
        let answer = try await renderer.owner.run(work)
        return try requireValue(answer, "the renderer ended")
    }

    /// Run `work` with the display device at `device`'s place, on its thread
    /// and after everything asked of it before.
    func onDisplay<Answer: Sendable>(
        device: Int = 0, _ work: @Sendable (DRMDisplayDevice) throws -> Answer
    ) async throws -> Answer {
        let display = try requireValue(displays[device]?.display, "no display device is open there")
        let answer = try await display.run(work)
        return try requireValue(answer, "the display ended")
    }

    /// Publish the scene in `store` as it is now and ask for it on `id` under
    /// `cursor`, as the desktop does. `reply` hears what became of it.
    func renderOutput(
        _ id: UInt64, of store: RetainedTreeStore, cursor: OutputCursor? = nil,
        reply: @escaping @MainActor (OutputRenderResult) -> Void
    ) throws {
        let output = try requireValue(outputs[id], "the output has no binding")
        let publication = try requireValue(
            store.publishScene(), "the store had no room for the scene")
        renderOutput(
            id, generation: output.generation, requestID: 1, targetNs: 0, publication: publication,
            colorAdjustment: .init(), cursor: cursor, scanout: nil, reply: reply)
    }
}

extension ScanoutRenderer {
    /// Draw `request`'s frame of `publication` as a frame pass does, and
    /// prepare it here.
    func draw(
        _ request: ScanoutFrameRequest, of publication: ScenePublication,
        colorAdjustment: OutputColorAdjustment
    ) -> ScanoutDrawing {
        prepared(
            start(request, of: publication, colorAdjustment: colorAdjustment), request,
            of: publication)
    }

    /// Compose `request`'s frame after its display refused a client's buffer.
    func composed(
        _ request: ScanoutFrameRequest, of publication: ScenePublication
    ) -> ScanoutDrawing {
        prepared(compose(request, of: publication), request, of: publication)
    }

    private func prepared(
        _ step: ScanoutStep, _ request: ScanoutFrameRequest, of publication: ScenePublication
    ) -> ScanoutDrawing {
        switch step {
        case .drawn(let drawing): drawing
        case .preparing(let frame):
            complete(request, of: publication, frame, draft: frame.claim.draft())
        }
    }
}
