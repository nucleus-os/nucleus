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

    package static func run(adapter: D3D12Adapter) throws -> Outcome {
        var device = try D3D12Device(
            adapter: adapter, shaders: SceneShaders.dxil, uniformBuffers: [0: 16],
            storageBuffers: [])
        let target = try device.makeTexture(
            TextureDescriptor(
                "scene", width: size, height: size, format: .bgra8UnormSrgb, usage: [.renderTarget])
        )
        let pipeline = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "triangle", vertexEntry: "vertexMain", fragmentEntry: "fragmentMain",
                colorFormats: [.bgra8UnormSrgb], cullBack: true))
        let color = try device.makeBuffer(BufferDescriptor("color", size: 256))
        let values = [fill]
        device.write(values.span, to: color, offset: 0)
        var arguments = ArgumentTable()
        arguments.setBuffer(color.handle, at: 0)

        func draw(_ winding: Winding, into device: inout D3D12Device) throws -> [Mismatch] {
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
            device.waitIdle()
            let pixels = try device.readPixels(target)
            var mismatches: [Mismatch] = []
            for y in 0..<size {
                for x in 0..<size {
                    guard let inside = covers(x: x, y: y) else { continue }
                    let expected = bytes(inside && winding == .counterClockwise ? fill : clear)
                    let found = Array(pixels[(y * size + x) * 4..<(y * size + x) * 4 + 4])
                    if found != expected {
                        mismatches.append(Mismatch(x: x, y: y, found: found, expected: expected))
                    }
                }
            }
            return mismatches
        }
        let front = try draw(.counterClockwise, into: &device)
        let back = try draw(.clockwise, into: &device)
        return Outcome(adapterName: device.adapterName, front: front, back: back)
    }
}
#endif
