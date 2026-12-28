internal import NucleusRendering
import RenderModel
import Testing

@testable import FramePlanning
@testable import Renderer

struct RendererTestWakeSink: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

/// What a frame finds that its plan samples.
@Suite struct FrameDriverTests {
    static func layer(
        _ id: UInt64,
        kind: RenderModel.LayerKind = .container,
        x: Float, y: Float, w: Float, h: Float
    ) -> LayerCreated {
        LayerCreated(
            nodeId: id,
            kind: kind,
            position: Point2D(x: x, y: y),
            anchorPoint: Point2D(x: 0, y: 0),
            bounds: Bounds(w: w, h: h))
    }

    @Test func acquireWaitsIncludeOnlyClientSurfacesSampledByThePlan() {
        var plan = FramePlan()
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: PlanTextureHandle(raw: 41),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                role: .paint, texture: PlanTextureHandle(raw: 99),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: PlanTextureHandle(raw: 7),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: PlanTextureHandle(raw: 41),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        #expect(plan.resourceSummary.clientSurfaceIDs == [41, 7])
    }

    @Test func textureResolutionKeepsEqualRawHandlesDistinctByRole() {
        var plan = FramePlan()
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: PlanTextureHandle(raw: 1),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                role: .paint, texture: PlanTextureHandle(raw: 1),
                dst: PlanRect(x: 0, y: 0, w: 10, h: 10),
                src: PlanRect(x: 0, y: 0, w: 10, h: 10), alpha: 1))

        let references = plan.resourceSummary.textureReferences
        #expect(references.count == 2)
        #expect(
            Set(references) == [
                PlanTextureReference(
                    role: .content, handle: PlanTextureHandle(raw: 1)),
                PlanTextureReference(
                    role: .paint, handle: PlanTextureHandle(raw: 1)),
            ])
    }
}
