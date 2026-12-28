import Testing

@testable import RenderModel

@MainActor
@Suite struct RenderLayerStyleTests {
    @Test func renderLayerStyle() {
        // VisualStyle equality is structural.
        var a = VisualStyle()
        a.backgroundColor = .init(1, 0, 0, 1)
        a.cornerRadii = (4, 4, 4, 4)
        a.shadow = LayerShadow(blurRadius: 2, color: .init(0, 0, 0, 1))
        var b = a
        #expect(a == b, "style-equal")
        b.cornerRadii = (4, 4, 4, 5)
        #expect(a != b, "style-corner-differs")
        b = a
        b.shadow = nil
        #expect(a != b, "style-shadow-presence-differs")

        // BorderEdge defaults + equality.
        #expect(
            BorderEdge() == BorderEdge(width: 0, color: .init(0, 0, 0, 0)),
            "border-default")
        #expect(BorderEdge(width: 1) != BorderEdge(width: 2), "border-width-differs")

        // Delta cases.
        #expect(VisualStyleDelta.set(a) == VisualStyleDelta.set(a), "delta-set-equal")
        #expect(VisualStyleDelta.clear != VisualStyleDelta.unchanged, "delta-distinct")
        let shadow = LayerShadow(offsetX: -3, blurRadius: 7, color: .init(0, 0, 0, 0.5))
        #expect(ShadowDelta.set(shadow) == ShadowDelta.set(shadow), "shadow-delta-equal")

        // Renderer material roles retain their catalog indexing contract.
        #expect(BackdropMaterialRole.default.rawValue == 0, "role-default-0")
        #expect(BackdropMaterialRole.shellOverlay.rawValue == 15, "role-shell-overlay-15")
        #expect(BackdropMaterialRole.allCases.count == 16, "role-count-16")
    }
}
