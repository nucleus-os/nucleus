import NucleusGraphics
import RenderModel
import Testing

@testable import FramePlanning

@Suite struct ClientCoverTests {
    private static let whole = PlanRect(x: 0, y: 0, w: 100, h: 100)

    private static func quad(
        _ role: TextureQuadRole, _ raw: UInt64, _ dst: PlanRect, src: PlanRect? = nil,
        opaque: Bool = false
    ) -> TextureQuad {
        TextureQuad(
            layerId: raw, role: role, texture: PlanTextureHandle(raw: raw), dst: dst,
            src: src ?? dst, alpha: 1, opaqueRect: opaque ? dst : nil)
    }

    private static func plan(under client: TextureQuad = quad(.content, 7, whole, opaque: true))
        -> FramePlan
    {
        var plan = FramePlan(FrameInfo(width: 100, height: 100))
        plan.appendTextureQuad(client)
        return plan
    }

    private static func rect(_ x: Int32, _ y: Int32, _ w: Int32, _ h: Int32) -> RegionRect {
        RegionRect(x: x, y: y, width: w, height: h)
    }

    @Test func everythingAboveTheClientLiesInOneBox() {
        var plan = Self.plan()
        #expect(
            plan.clientCover == ClientCover(clientSurfaceID: 7, area: nil, composed: Region()))
        plan.appendTextureQuad(Self.quad(.paint, 2, PlanRect(x: 10, y: 20, w: 10, h: 10)))
        plan.appendTextureQuad(Self.quad(.content, 3, PlanRect(x: 40, y: 5, w: 80, h: 10)))
        let area = Self.rect(10, 5, 90, 25)
        #expect(
            plan.clientCover
                == ClientCover(clientSurfaceID: 7, area: area, composed: Region(area)))
    }

    /// What a backdrop samples is drawn with it, but shown by the client.
    @Test func aBackdropDrawsWhatItSamplesOutsideTheCover() throws {
        var plan = Self.plan()
        plan.appendBackdropExecSpec(
            ExecSpec(
                clearBlurSigma: 4, layerId: 2, groupId: 0, blendingMode: .withinWindow,
                region: PlanRect(x: 40, y: 40, w: 20, h: 20), shape: .rect((40, 40, 20, 20)),
                mask: .none))
        let cover = try #require(plan.clientCover)
        #expect(cover.area == Self.rect(40, 40, 20, 20))
        #expect(cover.composed.bounds == Self.rect(28, 28, 44, 44))
    }

    /// A display shows a buffer's pixels where they are, whole and opaque.
    @Test func onlyAnOpaqueClientAtItsOwnSizeLiesUnderACover() {
        let whole = Self.whole
        #expect(Self.plan(under: Self.quad(.content, 7, whole)).clientCover == nil)
        #expect(Self.plan(under: Self.quad(.paint, 7, whole, opaque: true)).clientCover == nil)
        for (dst, src) in [
            (whole, PlanRect(x: 0, y: 0, w: 200, h: 200)),
            (whole, PlanRect(x: 1, y: 0, w: 100, h: 100)),
            (PlanRect(x: 0, y: 0, w: 100, h: 99), PlanRect(x: 0, y: 0, w: 100, h: 99)),
            (PlanRect(x: 1, y: 0, w: 99, h: 100), PlanRect(x: 1, y: 0, w: 99, h: 100)),
        ] {
            let client = Self.quad(.content, 7, dst, src: src, opaque: true)
            #expect(Self.plan(under: client).clientCover == nil)
        }
    }
}
