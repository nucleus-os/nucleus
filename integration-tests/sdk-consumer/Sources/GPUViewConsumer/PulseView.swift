import Foundation
import Nucleus
import NucleusGPUView

/// A translucent disc that swells when pressed, then rests.
@MainActor
public final class PulseView: View {
    private let viewport: GPUView<DiscRenderer>
    private var energy = 0.0

    public override init() {
        viewport = GPUView(
            shaders: GPUViewShaders(
                directory: Bundle.module.resourceURL!, uniformBuffers: [0: 16])
        ) { try DiscRenderer(device: &$0) }
        super.init()
        addSubview(viewport)
        viewport.update = { [weak self] frame in
            guard let self else { return nil }
            energy *= exp(-4 * min(frame.elapsed, 0.05))
            if energy < 0.001 { energy = 0 }
            return GPUViewUpdate(Float(0.7 + 0.3 * energy), continues: energy > 0)
        }
    }

    public func pulse() {
        energy = 1
        viewport.setNeedsDraw()
    }

    public override func layout() { viewport.frame = bounds }
}

final class DiscRenderer: GPUViewRenderer {
    final class Targets {
        let size: GPUViewSize
        let uniforms: GPUBuffer

        init(size: GPUViewSize, device: inout GPUViewDevice) throws {
            self.size = size
            uniforms = try device.makeBuffer(BufferDescriptor("disc", size: 256))
        }
    }

    private let pipeline: RenderPipeline

    init(device: inout GPUViewDevice) throws {
        pipeline = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "disc", vertexEntry: "disc_vertex", fragmentEntry: "disc_fragment",
                colorFormats: [.gpuViewOutput]))
    }

    func makeTargets(size: GPUViewSize, device: inout GPUViewDevice) throws -> Targets {
        try Targets(size: size, device: &device)
    }

    func draw(
        _ radius: Float, targets: Targets, output: borrowing GPUTexture,
        device: inout GPUViewDevice
    ) throws {
        let size = targets.size
        let uniforms = [SIMD4(Float(size.width), Float(size.height), radius, 0)]
        device.write(uniforms.span, to: targets.uniforms, offset: 0)
        let table = ArgumentTable().buffer(targets.uniforms.handle, at: 0)
        let pass = RenderPassDescriptor(
            width: size.width, height: size.height,
            colors: [ColorAttachment(output.handle, load: .clear(.zero))])
        let disc = pipeline.handle
        device.frame { frame in
            frame.render("disc", pass) { encoder in
                encoder.draw(disc, geometry: table, fragment: table, vertexCount: 3)
            }
        }
    }
}
