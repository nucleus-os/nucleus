package import NucleusGPUView

/// Fills its image with one color, spending `work` iterations on each pixel.
package struct FillRenderer: GPUViewRenderer, ~Copyable {
    package struct Content: Equatable, Sendable {
        /// Straight, linear color and coverage.
        package var color: SIMD4<Float>
        package var work: UInt32
        /// Fills drawn in black, each with a binding of its own, before it.
        package var covered: Int

        package init(color: SIMD4<Float>, work: UInt32 = 0, covered: Int = 0) {
            self.color = color
            self.work = work
            self.covered = covered
        }

        package static let red = Content(color: SIMD4(1, 0, 0, 1))
        package static let green = Content(color: SIMD4(0, 1, 0, 1))
        package static let white = Content(color: SIMD4(1, 1, 1, 1))
        /// Keeps a GPU busy for much longer than recording the frame takes.
        /// macOS stops a frame that holds the GPU for about a tenth of a second.
        #if os(macOS)
        package static let slow = Content(color: white.color, work: 200_000)
        #else
        package static let slow = Content(color: white.color, work: 1_000_000)
        #endif
    }

    /// The shader's uniform block.
    package struct Uniforms: BitwiseCopyable {
        var color: SIMD4<Float>
        var work: SIMD4<UInt32>
    }

    package final class Targets {
        let size: GPUViewSize
        let uniforms: GPUBuffer

        init(size: GPUViewSize, device: inout GPUViewDevice) throws {
            self.size = size
            uniforms = try device.makeBuffer(BufferDescriptor("fill", size: 512))
        }
    }

    #if os(macOS)
    package static let shaders = GPUViewShaders(.source(GPUViewShaderModules.metal))
    #elseif os(Windows)
    package static let shaders = GPUViewShaders(
        containers: GPUViewShaderContainers.dxil,
        uniformBuffers: [0: MemoryLayout<Uniforms>.size])
    #elseif arch(wasm32)
    package static let shaders = GPUViewShaders(
        modules: GPUViewShaderModules.wgsl, uniformBuffers: [0: MemoryLayout<Uniforms>.size])
    #else
    package static let shaders = GPUViewShaders(
        modules: GPUViewShaderModules.spirv, uniformBuffers: [0: MemoryLayout<Uniforms>.size])
    #endif

    private let pipeline: RenderPipeline

    package init(device: inout GPUViewDevice) throws {
        pipeline = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "fill", vertexEntry: "fillVertex", fragmentEntry: "fillFragment",
                colorFormats: [.gpuViewOutput]))
    }

    package func makeTargets(size: GPUViewSize, device: inout GPUViewDevice) throws -> Targets {
        try Targets(size: size, device: &device)
    }

    package func draw(
        _ content: Content, targets: Targets, output: borrowing GPUTexture,
        device: inout GPUViewDevice
    ) throws {
        let uniforms = [Uniforms(color: content.color, work: SIMD4(content.work, 0, 0, 0))]
        device.write(uniforms.span, to: targets.uniforms, offset: 0)
        let black = [Uniforms(color: SIMD4(0, 0, 0, 1), work: .zero)]
        device.write(black.span, to: targets.uniforms, offset: 256)
        let table = ArgumentTable().buffer(targets.uniforms.handle, at: 0)
        let under = ArgumentTable().buffer(targets.uniforms.handle, offset: 256, at: 0)
        let pass = RenderPassDescriptor(
            width: targets.size.width, height: targets.size.height,
            colors: [ColorAttachment(output.handle, load: .clear(.zero))])
        let fill = pipeline.handle
        device.frame { frame in
            frame.render("fill", pass) { encoder in
                for _ in 0..<content.covered {
                    encoder.draw(fill, geometry: under, fragment: under, vertexCount: 3)
                }
                encoder.draw(fill, geometry: table, fragment: table, vertexCount: 3)
            }
        }
    }
}
