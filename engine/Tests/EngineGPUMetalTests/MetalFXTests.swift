// MetalFX through the device: temporal upscaling between passes (ordered by the MetalFX fence),
// and frame-interpolator creation.

#if canImport(Metal)
import EngineGPU
import EngineGPUMetal
import EngineMath
import Testing

@Suite(.serialized) struct MetalFXTests {
    @Test func temporalUpscaleOfAConstantImage() throws {
        var device = try MetalDevice(shaders: .source(testShaders + "\n" + metalFXShaders))
        let (inWidth, inHeight, outWidth, outHeight) = (64, 64, 128, 128)
        let storage: TextureUsage = [.sampled, .storage]
        let color = try device.makeTexture(
            TextureDescriptor(
                "color", width: inWidth, height: inHeight, format: .rgba16Float, usage: storage))
        let depth = try device.makeTexture(
            TextureDescriptor(
                "depth", width: inWidth, height: inHeight, format: .r32Float, usage: storage))
        let motion = try device.makeTexture(
            TextureDescriptor(
                "motion", width: inWidth, height: inHeight, format: .rg16Float, usage: storage))
        let output = try device.makeTexture(
            TextureDescriptor(
                "output", width: outWidth, height: outHeight, format: .rgba16Float, usage: storage))
        guard
            let upscaler = try device.makeUpscaler(
                UpscalerDescriptor(
                    denoise: false, inputWidth: inWidth, inputHeight: inHeight,
                    outputWidth: outWidth, outputHeight: outHeight,
                    colorFormat: .rgba16Float, depthFormat: .r32Float, motionFormat: .rg16Float,
                    outputFormat: .rgba16Float))
        else {
            Issue.record("this Mac has no MetalFX temporal scaler")
            return
        }
        let fill = try device.makeComputePipeline("fx_inputs")
        let read = try device.makeComputePipeline("read_texture")
        let texels = try device.makeBuffer(
            BufferDescriptor("texels", size: outWidth * outHeight * 16, usage: .readback))
        let value = SIMD4<Float>(0.5, 0.25, 0.125, 1)
        for frameIndex in 0..<4 {
            device.frame { frame in
                frame.compute("inputs") { pass in
                    pass.setConstants(value, at: 0)
                    pass.dispatch2D(
                        fill.handle,
                        ArgumentTable().texture(color.handle, at: 0).texture(depth.handle, at: 1)
                            .texture(motion.handle, at: 2),
                        width: inWidth, height: inHeight)
                }
                frame.upscale(
                    upscaler.handle,
                    UpscaleInputs(
                        color: color.handle, depth: depth.handle, motion: motion.handle,
                        output: output.handle,
                        jitter: .zero, motionScale: SIMD2(Float(inWidth), Float(inHeight)),
                        reset: frameIndex == 0,
                        depthReversed: true, worldToView: .identity, viewToClip: .identity))
                // Waits on the MetalFX fence before reading its output.
                frame.compute("read_output") { pass in
                    pass.dispatch2D(
                        read.handle,
                        ArgumentTable().texture(output.handle, at: 0).buffer(texels.handle, at: 0),
                        width: outWidth, height: outHeight)
                }
            }
        }
        device.waitIdle()
        var out = [SIMD4<Float>](repeating: .zero, count: outWidth * outHeight)
        var span = out.mutableSpan
        device.read(texels, offset: 0, into: &span)
        // A constant input upscales to the same constant (within half-float and filter error).
        let worst =
            out.map { texel -> Float in
                let d = texel - value
                return max(abs(d.x), abs(d.y), abs(d.z), abs(d.w))
            }.max() ?? .infinity
        #expect(worst < 0.01, "largest deviation \(worst)")
    }

    @Test func frameInterpolatorEncodes() throws {
        var device = try MetalDevice(shaders: .source(testShaders + "\n" + metalFXShaders))
        let (width, height) = (64, 64)
        let storage: TextureUsage = [.sampled, .storage, .renderTarget]
        guard
            let interpolator = try device.makeInterpolator(
                InterpolatorDescriptor(
                    inputWidth: width, inputHeight: height, outputWidth: width,
                    outputHeight: height,
                    colorFormat: .bgra8Unorm, outputFormat: .bgra8Unorm, depthFormat: .r32Float,
                    motionFormat: .rg16Float),
                upscaler: nil)
        else {
            Issue.record("this Mac has no MetalFX frame interpolator")
            return
        }
        let color = try device.makeTexture(
            TextureDescriptor(
                "color", width: width, height: height, format: .bgra8Unorm, usage: storage))
        let previous = try device.makeTexture(
            TextureDescriptor(
                "previous", width: width, height: height, format: .bgra8Unorm, usage: storage))
        let depth = try device.makeTexture(
            TextureDescriptor(
                "depth", width: width, height: height, format: .r32Float, usage: storage))
        let motion = try device.makeTexture(
            TextureDescriptor(
                "motion", width: width, height: height, format: .rg16Float, usage: storage))
        let output = try device.makeTexture(
            TextureDescriptor(
                "output", width: width, height: height, format: .bgra8Unorm, usage: storage))
        for frameIndex in 0..<3 {
            device.frame { frame in
                frame.interpolate(
                    interpolator.handle,
                    InterpolateInputs(
                        color: color.handle, previousColor: previous.handle, depth: depth.handle,
                        motion: motion.handle,
                        output: output.handle, motionScale: SIMD2(Float(width), Float(height)),
                        jitter: .zero, deltaTime: 1.0 / 60,
                        near: 0.1, far: 1000, fovYDegrees: 60, aspect: 1, reset: frameIndex == 0,
                        depthReversed: true,
                        worldToView: .identity, viewToClip: .identity))
            }
        }
        device.waitIdle()
    }
}
#endif
