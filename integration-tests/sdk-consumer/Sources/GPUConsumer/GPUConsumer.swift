import NucleusGPU
import Foundation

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
        let file = Bundle.module.url(forResource: "color", withExtension: "spv")!
        let code = try Data(contentsOf: file)
        precondition(code.count > 20 && code.prefix(4) == Data([3, 2, 35, 7]))
        // Reject incompatible set-zero bindings before opening any adapter.
        do {
            _ = try VulkanDevice(
                renderDevice: 0, shaders: [:], uniformBuffers: [0: 16], storageBuffers: [0])
            fatalError("accepted overlapping Vulkan bindings")
        } catch GPUError.invalidResource {}
        #endif
        print("NucleusGPU verified")
    }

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
