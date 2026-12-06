// The surface path without a window: a CAMetalLayer still vends drawables, so acquire → render →
// present → release runs headless. On-screen presentation is checked live in phase 3's shell.

#if canImport(Metal)
import EngineGPU
import EngineGPUMetal
import CoreFoundation
import Metal
import QuartzCore
import Testing

@Suite(.serialized) struct SurfaceTests {
    @Test func acquireRenderPresentResize() throws {
        var device = try MetalDevice(shaders: .source(testShaders))
        let layer = device.makeSurfaceLayer(width: 64, height: 32, scale: 2)
        #expect(layer.pixelFormat == .bgra8Unorm_srgb)
        #expect(device.surfaceFormat == .bgra8UnormSrgb)
        let solid = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "solid", vertexEntry: "fullscreen", fragmentEntry: "solid",
                colorFormats: [device.surfaceFormat]))
        let baseline = device.liveTextureCount
        var presented = 0
        for frameIndex in 0..<6 {
            if frameIndex == 3 { device.resizeSurface(width: 48, height: 48) }
            device.frame { frame in
                guard let surface = frame.acquireSurface() else { return }
                let size = frameIndex < 3 ? (64, 32) : (48, 48)
                frame.render(
                    "present",
                    RenderPassDescriptor(
                        width: size.0, height: size.1,
                        colors: [ColorAttachment(surface, load: .clear(SIMD4(0, 0, 0, 1)))])
                ) { pass in
                    pass.setConstants(SIMD4<Float>(1, 0.5, 0, 1), stage: .fragment, at: 0)
                    pass.draw(
                        solid.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                        vertexCount: 3)
                }
                presented += 1
            }
            // The drawable's slot is cleared once the frame is submitted.
            #expect(device.liveTextureCount == baseline)
        }
        device.waitIdle()
        #expect(presented == 6)
        #expect(layer.drawableSize.width == 48)
    }
}
#endif
