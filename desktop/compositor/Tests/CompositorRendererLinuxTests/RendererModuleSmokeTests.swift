import RenderModel
import Testing

@testable import CompositorRendererLinux

// Converted from RendererModuleSmokeFixture — module + link proof for the
// `Renderer` graph module. Constructs trivial pure public values and
// drives the renderer-owner bring-up entry through its fail-closed path.
@Suite struct RendererModuleSmokeTests {
    @Test func pureValueTypes() {
        // A pure public value type from the module's vk surface.
        let layout = GbmPlaneLayout(offset: 0, stride: 256, handle: 7)
        #expect(layout.stride == 256 && layout.handle == 7, "gbm-plane-layout-fields")

        let layout2 = GbmPlaneLayout(offset: 4096, stride: 512, handle: 9)
        #expect(layout2.offset == 4096 && layout2 != layout, "gbm-plane-layout-distinct")
    }

    // Exercise the renderer-owner's bring-up entry. A missing render node
    // fails before Vulkan access.
    @Test @MainActor func bringUpFailsClosed() {
        #expect(
            CompositorRenderer.create(
                renderNode: "/nonexistent/bitmeadow-test/renderD999",
                enableValidation: false,
                resourceHost: SwiftResourceHost(),
                asyncRenderWakeSink: RendererTestWakeSink()) == nil,
            "runtime-failed-closed")
    }
}
