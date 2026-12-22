#if os(Windows)
import GPUCore
import GPUD3D12
import WinSDK
import WinSDK.DirectX.Direct3D12
import WindowsGraphics

/// The Direct3D 12 half of a frame it shares with another drawer on one
/// `ID3D12Device`: it draws the triangle scene to a shared texture, and
/// presents the texture once the other has drawn over it.
package struct SharedScene: ~Copyable {
    /// What the other drawer puts over the scene.
    package struct Overlay {
        /// An opaque rectangle on the scene's clear colour.
        package static let solid = (x: 48..<60, y: 4..<12)
        /// Black at three fifths, which leaves two fifths of the triangle.
        package static let blended = (x: 20..<30, y: 36..<46)
        package static let blendedAlpha: Float = 0.6
        /// The opaque rectangle's BGRA8 bytes.
        package var solidBytes: [UInt8]
        package init(solidBytes: [UInt8]) { self.solidBytes = solidBytes }
    }

    package var device: D3D12Device
    private let pipeline: RenderPipeline
    private let color: GPUBuffer
    private let arguments: ArgumentTable
    private var window: Window?
    private var generation: UInt64 = 0
    private var texture: Texture?

    /// The shared texture's owner, one reference of which each frame may
    /// hold.
    private final class Texture {
        let texture: GPUTexture
        init(_ texture: consuming GPUTexture) { self.texture = texture }
    }

    /// The shared texture, which stays registered until the next one
    /// replaces it.
    package var handle: TextureHandle { texture!.texture.handle }
    package private(set) var width = 0
    package private(set) var height = 0

    /// Draws on `device`, an `ID3D12Device` the other drawer made.
    package init(adopting device: UnsafeMutableRawPointer) throws {
        var device = unsafe try D3D12Device(
            adopting: device, shaders: SceneShaders.dxil, uniformBuffers: [0: 16],
            storageBuffers: [])
        let pipeline = try TriangleScene.pipeline(&device)
        let color = try TriangleScene.color(&device)
        arguments = TriangleScene.arguments(color)
        self.pipeline = pipeline
        self.color = color
        self.device = device
    }

    /// Makes the shared texture and returns its resource. The earlier
    /// texture is released once the GPU is done with it.
    package mutating func makeTexture(width: Int, height: Int) throws -> UnsafeMutableRawPointer {
        let texture = try device.makeSharedTexture(
            TextureDescriptor(
                "shared", width: width, height: height, format: .bgra8UnormSrgb,
                usage: [.renderTarget]))
        guard let resource = unsafe device.sharedResource(texture.handle) else {
            throw GPUError.invalidResource
        }
        self.texture = Texture(texture)
        self.width = width
        self.height = height
        return unsafe resource
    }

    /// Opens the scene's window at the texture's size, or resizes it.
    package mutating func showWindow() throws {
        if let window {
            window.resize(width: width, height: height)
            try device.resizeSurface(width: width, height: height, scale: 1)
            return
        }
        let window = try Window(width: width, height: height)
        generation += 1
        try unsafe device.makeSurface(
            window: UnsafeMutableRawPointer(window.handle), width: width, height: height, scale: 1,
            generation: generation)
        self.window = window
    }

    /// Draws the scene to the shared texture in one frame: the triangle
    /// when the texture is the triangle's size, the clear colour otherwise.
    package mutating func draw() {
        let target = handle
        let (width, height) = (width, height)
        let triangle = drawsTriangle
        let pipeline = pipeline.handle
        let arguments = arguments
        device.frame { frame in
            frame.render(
                "scene",
                RenderPassDescriptor(
                    width: width, height: height,
                    colors: [ColorAttachment(target, load: .clear(TriangleScene.clear))])
            ) { pass in
                guard triangle else { return }
                pass.draw(pipeline, geometry: arguments, fragment: arguments, vertexCount: 3)
            }
        }
    }

    /// Clears the shared texture to `color` in one frame.
    package mutating func clear(_ color: SIMD4<Float>) { clear(handle, color) }

    /// Clears the surface's image to `color` and presents it, with no
    /// shared texture between.
    package mutating func presentDirectly(_ color: SIMD4<Float>) throws {
        window?.pump()
        guard let image = device.acquireSurface(generation: generation) else {
            throw GPUError.deviceUnavailable("the window handed out no image")
        }
        clear(image, color)
        if let loss = device.presentation?.loss { throw loss }
    }

    private mutating func clear(_ target: TextureHandle, _ color: SIMD4<Float>) {
        let (width, height) = (width, height)
        device.frame { frame in
            frame.render(
                "clear",
                RenderPassDescriptor(
                    width: width, height: height,
                    colors: [ColorAttachment(target, load: .clear(color))])
            ) { _ in }
        }
    }

    private var drawsTriangle: Bool { width == TriangleScene.size && height == TriangleScene.size }

    /// Presents a copy of the shared texture, and returns the image DXGI
    /// was given when `capturing`.
    package mutating func present(capturing: Bool) throws -> [UInt8]? {
        window?.pump()
        if capturing { device.captureNextSurface() }
        guard device.acquireSurface(generation: generation) != nil else {
            throw GPUError.deviceUnavailable("the window handed out no image")
        }
        try device.presentCopy(of: handle)
        device.frame { _ in }
        if let loss = device.presentation?.loss { throw loss }
        return capturing ? try device.capturedSurface()?.pixels : nil
    }

    package mutating func readTexture() throws -> [UInt8] {
        let texture = texture!
        return try device.readPixels(texture.texture)
    }

    /// Where BGRA8 `pixels` of the shared texture's size differ from the
    /// scene, under `overlay` when one was drawn. A blended channel may
    /// round either way.
    package func mismatches(_ pixels: [UInt8]?, overlay: Overlay?) -> [String] {
        guard let pixels, pixels.count == width * height * 4 else {
            return ["the image holds \((pixels?.count ?? 0) / 4) pixels, not \(width)×\(height)"]
        }
        var found: [String] = []
        for y in 0..<height {
            for x in 0..<width {
                var inside: Bool? = false
                if drawsTriangle { inside = TriangleScene.covers(x: x, y: y) }
                guard let inside else { continue }
                var expected = TriangleScene.bytes(
                    inside ? TriangleScene.fill : TriangleScene.clear)
                var tolerance = 0
                if let overlay {
                    if Overlay.solid.x.contains(x) && Overlay.solid.y.contains(y) {
                        expected = overlay.solidBytes
                    } else if Overlay.blended.x.contains(x) && Overlay.blended.y.contains(y) {
                        // Whole levels: 255 × 2/5 is 102.
                        expected = expected.prefix(3).map { $0 / 5 * 2 } + [255]
                        tolerance = 1
                    }
                }
                let offset = (y * width + x) * 4
                let got = Array(pixels[offset..<offset + 4])
                if zip(got, expected).contains(where: { abs(Int($0) - Int($1)) > tolerance }) {
                    found.append("(\(x), \(y)) is \(got), expected \(expected)")
                }
            }
        }
        return found.isEmpty ? [] : ["\(found.count) pixels differ"] + found.prefix(4)
    }

    /// Releases the surface before its window.
    package mutating func finish() {
        device.releaseSurface()
        window = nil
        device.waitIdle()
    }
}

/// A fence no queue signals: work that waits for it stays on the GPU until
/// ``open()``.
@safe package final class FenceGate: @unchecked Sendable {
    private let fence: D3D12.Fence

    /// A gate for the queues of `device`, an `ID3D12Device`.
    package init(device: UnsafeMutableRawPointer) throws {
        let device = unsafe D3D12.Device(retaining: device)
        fence = try device.createFence(initialValue: 0, flags: D3D12_FENCE_FLAG_SHARED)
    }

    /// The point the gate opens at, borrowed while it lives.
    package var point: D3D12FencePoint { unsafe D3D12FencePoint(fence: fence.raw, value: 1) }

    /// Lets the work through. Direct3D 12 fences may be signalled from any
    /// thread.
    package func open() { _ = try? fence.signal(value: 1) }

    deinit { open() }
}
#endif
