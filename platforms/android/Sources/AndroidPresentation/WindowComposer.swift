package import Renderer
package import RendererVulkan

/// What draws a window's frames. The render looper makes one for each graphics
/// context it brings up, and nothing else uses it.
package struct WindowComposer: Sendable {
    let make: @Sendable (VulkanRenderGPU, FrameDriver) -> (any FrameComposer<VulkanFrameTarget>)?

    /// Without one, Graphite draws the frames itself.
    package init(
        _ make:
            @escaping @Sendable (
                VulkanRenderGPU, FrameDriver
            ) -> (any FrameComposer<VulkanFrameTarget>)?
    ) {
        self.make = make
    }
}
