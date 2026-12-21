#if os(Windows)
import GPUCore
import GPUD3D12

/// Draws the scene shaders' triangle through GPUCore's encoders on a
/// Direct3D 12 device and compares every pixel with the geometry it should
/// cover. The comparison derives coverage from the triangle's corners
/// alone, independently of any rasterizer.
package enum TriangleScene {
    package static let size = 64
    static let clear = SIMD4<Float>(0, 0, 1, 1)
    static let fill = SIMD4<Float>(0, 1, 0, 1)

    /// One pixel that differs from what the geometry requires.
    package struct Mismatch: CustomStringConvertible {
        package let x: Int
        package let y: Int
        package let found: [UInt8]
        package let expected: [UInt8]
        package var description: String { "pixel (\(x), \(y)) is \(found), expected \(expected)" }
    }

    /// The outcome of one run.
    package struct Outcome {
        package let adapterName: String
        /// With counter-clockwise faces in front, a back-culling pipeline
        /// draws the counter-clockwise triangle.
        package let front: [Mismatch]
        /// With clockwise faces in front, it culls it.
        package let back: [Mismatch]
    }

    /// Whether the pixel centre (x + 0.5, y + 0.5) lies inside the triangle
    /// with corners (16, 48), (48, 48) and (16, 16), or nil when it lies on
    /// the diagonal, where the fill rule decides.
    static func covers(x: Int, y: Int) -> Bool? {
        guard x != y else { return nil }
        return x >= 16 && y < 48 && y > x
    }

    /// The BGRA8 bytes of an sRGB colour whose components are 0 or 1, which
    /// convert exactly.
    static func bytes(_ color: SIMD4<Float>) -> [UInt8] {
        [color.z, color.y, color.x, color.w].map { UInt8($0 * 255) }
    }

    /// The pixels of a BGRA8 target that differ from the triangle, drawn or
    /// culled.
    static func compare(_ pixels: [UInt8], drawn: Bool) -> [Mismatch] {
        var mismatches: [Mismatch] = []
        for y in 0..<size {
            for x in 0..<size {
                guard let inside = covers(x: x, y: y) else { continue }
                let expected = bytes(inside && drawn ? fill : clear)
                let found = Array(pixels[(y * size + x) * 4..<(y * size + x) * 4 + 4])
                if found != expected {
                    mismatches.append(Mismatch(x: x, y: y, found: found, expected: expected))
                }
            }
        }
        return mismatches
    }

    static func device(_ adapter: D3D12Adapter) throws -> D3D12Device {
        try D3D12Device(
            adapter: adapter, shaders: SceneShaders.dxil, uniformBuffers: [0: 16],
            storageBuffers: [])
    }

    static func target(_ device: inout D3D12Device) throws -> GPUTexture {
        try device.makeTexture(
            TextureDescriptor(
                "scene", width: size, height: size, format: .bgra8UnormSrgb, usage: [.renderTarget])
        )
    }

    static func pipeline(_ device: inout D3D12Device) throws -> RenderPipeline {
        try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "triangle", vertexEntry: "vertexMain", fragmentEntry: "fragmentMain",
                colorFormats: [.bgra8UnormSrgb], cullBack: true))
    }

    /// A buffer holding the fill colour.
    static func color(_ device: inout D3D12Device) throws -> GPUBuffer {
        let color = try device.makeBuffer(BufferDescriptor("color", size: 256))
        let values = [fill]
        device.write(values.span, to: color, offset: 0)
        return color
    }

    /// The arguments that bind `color` to the shaders' constant buffer.
    static func arguments(_ color: borrowing GPUBuffer) -> ArgumentTable {
        var arguments = ArgumentTable()
        arguments.setBuffer(color.handle, at: 0)
        return arguments
    }

    /// Records one frame that clears `target` and draws the triangle with
    /// `winding` in front.
    static func draw(
        _ device: inout D3D12Device, into target: borrowing GPUTexture,
        pipeline: borrowing RenderPipeline, arguments: ArgumentTable,
        winding: Winding = .counterClockwise
    ) {
        device.frame { frame in
            frame.render(
                "triangle",
                RenderPassDescriptor(
                    width: size, height: size,
                    colors: [ColorAttachment(target.handle, load: .clear(clear))])
            ) { pass in
                pass.setFrontFace(winding)
                pass.draw(
                    pipeline.handle, geometry: arguments, fragment: arguments, vertexCount: 3)
            }
        }
    }

    package static func run(adapter: D3D12Adapter) throws -> Outcome {
        var device = try device(adapter)
        let target = try target(&device)
        let pipeline = try pipeline(&device)
        let color = try color(&device)
        let arguments = arguments(color)
        var outcomes: [[Mismatch]] = []
        for winding in [Winding.counterClockwise, .clockwise] {
            draw(&device, into: target, pipeline: pipeline, arguments: arguments, winding: winding)
            device.waitIdle()
            outcomes.append(
                compare(try device.readPixels(target), drawn: winding == .counterClockwise))
        }
        _ = consume color
        return Outcome(adapterName: device.adapterName, front: outcomes[0], back: outcomes[1])
    }
}
#endif
