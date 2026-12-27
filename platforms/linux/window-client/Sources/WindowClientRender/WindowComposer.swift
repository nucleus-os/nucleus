#if os(Linux)
package import Renderer
package import RendererVulkan

/// What draws the frames that windows are given. The render thread makes one
/// for each graphics context it brings up, and nothing else uses it.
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
#endif
