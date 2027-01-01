#if arch(wasm32)
internal import GPUViewLifecycle
internal import BitmeadowGPU
internal import BitmeadowUI
internal import WebImages

/// This object and all of its resources stay on the drawing pthread.
private final class WorkerRenderer<Renderer: GPUViewRenderer & ~Copyable> {
    final class Output {
        let size: GPUViewSize
        let texture: GPUTexture
        let targets: Renderer.Targets

        init(size: GPUViewSize, renderer: inout Renderer, device: inout GPUViewDevice) throws {
            self.size = size
            texture = try device.makeTexture(
                TextureDescriptor(
                    "GPUView", width: size.width, height: size.height, format: .gpuViewOutput,
                    usage: [.renderTarget, .sampled]))
            targets = try renderer.makeTargets(size: size, device: &device)
        }
    }

    private var device: GPUViewDevice
    private var renderer: Renderer
    private var output: Output?

    init(
        handle: sending OpaquePointer, shaders: GPUViewShaders,
        prepare: @Sendable (inout sending GPUViewDevice) throws -> sending Renderer
    ) throws {
        var device = try GPUViewDevice(
            device: handle, shaders: shaders.load(), uniformBuffers: shaders.uniformBuffers,
            storageBuffers: shaders.storageBuffers)
        renderer = try prepare(&device)
        self.device = device
    }

    func validated() throws -> Bool {
        guard device.validationComplete else { return false }
        try device.checkHealth()
        return true
    }

    // The browser returns the only submission credit after the queue fence.
    func draw(_ content: Renderer.Content, size: GPUViewSize) throws -> OpaquePointer {
        try device.checkHealth()
        if output?.size != size {
            output = try Output(size: size, renderer: &renderer, device: &device)
        }
        guard let output else { throw GPUError.invalidResource }
        try renderer.draw(content, targets: output.targets, output: output.texture, device: &device)
        guard let texture = device.presentationTexture(output.texture) else {
            throw GPUError.invalidResource
        }
        return texture.handle
    }
}

/// The document publishes values. It never opens the device or captures
/// the view in work sent to the renderer.
@MainActor
final class DeviceViewSession<Renderer: GPUViewRenderer & ~Copyable>: GPUViewSession {
    final class Image {
        let size: GPUViewSize
        var frame: WebImageFrame?
        init(_ size: GPUViewSize) { self.size = size }
    }

    private let completed: (DeviceViewSession, Renderer.Content, Result<Void, any Error>) -> Void
    private let factory: WebImageFactory
    private let target: GPUViewTarget
    private weak var viewport: ExternalImageView?

    init(
        target: GPUViewTarget, shaders: GPUViewShaders,
        prepare: @escaping @Sendable (inout sending GPUViewDevice) throws -> sending Renderer,
        viewport: ExternalImageView?,
        completed: @escaping (DeviceViewSession, Renderer.Content, Result<Void, any Error>) -> Void
    ) {
        self.completed = completed
        self.target = target
        self.viewport = viewport
        factory = WebImageFactory(
            create: { handle in
                try WorkerRenderer<Renderer>(handle: handle, shaders: shaders, prepare: prepare)
            },
            validated: {
                guard let owner = $0 as? WorkerRenderer<Renderer> else {
                    throw GPUError.invalidResource
                }
                return try owner.validated()
            })
    }

    func checkDevice() throws {
        guard target == viewport?.webImageService?.device else { throw ExternalImageError.rejected }
    }

    var canBeginFrame: Bool { true }
    func makeImage(size: ExternalImageView.PixelSize) -> Image { Image(GPUViewSize(size)) }
    func isFree(_ image: Image) -> Bool { image.frame == nil }

    func draw(_ content: Renderer.Content, into image: Image) {
        let size = image.size
        image.frame = WebImageFrame(
            width: size.width, height: size.height, factory: factory,
            completed: { [weak self] result in
                guard let self else { return }
                completed(self, content, result)
            }
        ) {
            guard let owner = $0 as? WorkerRenderer<Renderer> else {
                throw GPUError.invalidResource
            }
            return try owner.draw(content, size: size)
        }
    }

    func present(_ image: Image) throws {
        defer { image.frame = nil }
        guard let viewport, let frame = image.frame else { throw ExternalImageError.unavailable }
        try viewport.present(frame, from: target)
    }
}
#endif
