#if os(macOS)
package import Renderer
package import RendererMetal

/// What draws the frames of an application's windows. The render thread makes
/// one for each graphics context it brings up, and nothing else uses it.
package struct WindowComposer: Sendable {
    let make: @Sendable (MetalRenderGPU, FrameDriver) -> (any FrameComposer<MetalFrameTarget>)?

    /// Without one, Graphite draws the frames itself.
    package init(
        _ make:
            @escaping @Sendable (
                MetalRenderGPU, FrameDriver
            ) -> (any FrameComposer<MetalFrameTarget>)?
    ) {
        self.make = make
    }
}
#endif
