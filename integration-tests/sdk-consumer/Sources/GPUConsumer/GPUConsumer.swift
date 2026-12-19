import NucleusGPU
import Foundation
#if os(Linux)
import Glibc
#endif

#if canImport(Metal)
import Metal
#endif

@main
struct GPUConsumer {
    static func main() throws {
        let view = Profile.zone("Camera transform") {
            Matrix4x4<Float>.lookAt(
                eye: SIMD3(0, 2, 5), target: SIMD3(0, 0, 0), up: SIMD3(0, 1, 0))
        }
        precondition(view != .identity)
        #if canImport(Metal)
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".metallib")
        let supportsMetal4 = MTLCreateSystemDefaultDevice()?.supportsFamily(.metal4) ?? false
        do {
            _ = try MetalDevice(shaders: .library(missing))
            fatalError("accepted a missing library")
        } catch GPUError.deviceUnavailable where !supportsMetal4 {
            print("Verified unavailable Metal 4 device")
            return
        } catch GPUError.shaderLibrary {
            // The caller can recover by providing source.
        }
        var device = try MetalDevice(
            shaders: .source(
                """
                #include <metal_stdlib>
                using namespace metal;
                kernel void stamp(device uint *out [[buffer(0)]]) { out[0] = 42u; }
                """))
        try dispatch(on: &device)
        device.waitIdle()
        precondition(device.pendingReleaseCount == 0 && device.liveBufferCount == 0)
        #endif
        #if os(Linux)
        var shaders: [String: [UInt32]] = [:]
        for name in ["color", "fill_vertex", "combine"] {
            let file = Bundle.module.url(forResource: name, withExtension: "spv")!
            let code = try Data(contentsOf: file)
            precondition(code.count > 20 && code.prefix(4) == Data([3, 2, 35, 7]))
            var words = [UInt32](repeating: 0, count: code.count / 4)
            _ = words.withUnsafeMutableBytes { code.copyBytes(to: $0) }
            shaders[name] = words
        }
        if let path = getenv("NUCLEUS_TEST_DRM_RENDER_NODE") {
            var node = stat()
            precondition(lstat(path, &node) == 0)
            try composite(renderDevice: UInt64(node.st_rdev), shaders: shaders)
        }
        // Reject incompatible set-zero bindings before opening any adapter.
        do {
            _ = try VulkanDevice(
                renderDevice: 0, shaders: [:], uniformBuffers: [0: 16], storageBuffers: [0])
            fatalError("accepted overlapping Vulkan bindings")
        } catch GPUError.invalidResource {}
        #endif
        print("NucleusGPU verified")
    }

    #if os(Linux)
    static func composite(renderDevice: UInt64, shaders: [String: [UInt32]]) throws {
        var device = try VulkanDevice(
            renderDevice: renderDevice, shaders: shaders, uniformBuffers: [:], storageBuffers: [])
        let fill = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "fill", vertexEntry: "fill_vertex", fragmentEntry: "color",
                colorFormats: [.rgba16Float],
                blend: .over, depthStencil: DepthStencilState(compare: .less, write: true)))
        let combine = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "combine", vertexEntry: "fill_vertex", fragmentEntry: "combine",
                colorFormats: [.bgra8UnormSrgb]), sampledTextures: [0, 1])
        // Rotate through the submission ring with fresh attachments. Drop
        // each public owner before the next frame and drain only at shutdown.
        for _ in 0..<7 {
            let color = try device.makeTexture(
                TextureDescriptor(
                    "color", width: 32, height: 32, format: .rgba16Float,
                    usage: [.renderTarget, .sampled]))
            let depth = try device.makeTexture(
                TextureDescriptor(
                    "depth", width: 32, height: 32, format: .depth32Float,
                    usage: [.renderTarget, .sampled]))
            let output = try device.makeTexture(
                TextureDescriptor(
                    "output", width: 32, height: 32, format: .bgra8UnormSrgb, usage: .renderTarget))
            let first = RenderPassDescriptor(
                width: 32, height: 32, colors: [ColorAttachment(color.handle, load: .clear(.zero))],
                depth: DepthAttachment(depth.handle, clear: 1, store: true))
            let last = RenderPassDescriptor(
                width: 32, height: 32, colors: [ColorAttachment(output.handle, load: .clear(.zero))]
            )
            device.frame { frame in
                frame.render("fill", first) { pass in
                    pass.draw(
                        fill.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                        vertexCount: 3)
                }
                frame.render("combine", last) { pass in
                    pass.draw(
                        combine.handle, geometry: ArgumentTable(),
                        fragment: ArgumentTable().texture(color.handle, at: 0).texture(
                            depth.handle, at: 1),
                        vertexCount: 3)
                }
            }
            try device.withPresentationImage(output) { fd, _, planes, _ in
                precondition(fd >= 0 && !planes.isEmpty)
            }
        }
        device.waitIdle()
    }
    #endif

    #if canImport(Metal)
    static func dispatch(on device: inout MetalDevice) throws {
        let pipeline = try device.makeComputePipeline("stamp")
        let output = try device.makeBuffer(BufferDescriptor("result", size: 4))
        device.frame { frame in
            frame.compute("stamp") { pass in
                pass.dispatch(
                    pipeline.handle, ArgumentTable().buffer(output.handle, at: 0),
                    threads: SIMD3(1, 1, 1), groupSize: SIMD3(1, 1, 1))
            }
        }
        device.waitIdle()
        var result: [UInt32] = [0]
        var span = result.mutableSpan
        device.read(output, offset: 0, into: &span)
        precondition(result == [42])
    }
    #endif
}
