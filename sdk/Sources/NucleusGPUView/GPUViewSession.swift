// A renderer on its device, the same on every platform. Each platform supplies
// what differs beside it: `GPUViewDevice`, a `GPUViewTarget` that names the
// window's device, `openDevice(for:shaders:)`, and a `GPUViewLoan` that lends
// an image to the window, with `makeLentTexture(_:)` for the image itself.

#if !NUCLEUS_WASM_PTHREADS
internal import GPUViewLifecycle
internal import NucleusGPU
internal import NucleusUI

/// What a worker prepared, on its way to the UI actor.
struct PreparedGPUView<Renderer: ~Copyable>: ~Copyable {
    var device: GPUViewDevice
    var renderer: Renderer
}

/// Open `target`'s device and create the renderer on a worker.
@concurrent
func prepareGPUView<Renderer: ~Copyable>(
    target: GPUViewTarget, shaders: GPUViewShaders,
    prepare: @Sendable (inout sending GPUViewDevice) throws -> sending Renderer
) async throws -> sending PreparedGPUView<Renderer> {
    var device = try openDevice(for: target, shaders: shaders)
    // Building pipelines takes longest, and the view may have left by now.
    try Task.checkCancellation()
    let renderer = try prepare(&device)
    #if arch(wasm32)
    // The browser checks shaders and pipelines after creating them.
    try await device.finishCreation()
    #endif
    return PreparedGPUView(device: device, renderer: renderer)
}

/// A renderer on its device, lending the images it draws to the window.
@MainActor
final class DeviceViewSession<Renderer: GPUViewRenderer & ~Copyable>: GPUViewSession {
    @MainActor
    final class Image {
        let texture: GPUTexture
        let targets: Renderer.Targets
        let loan: GPUViewLoan

        init(
            texture: consuming GPUTexture, targets: Renderer.Targets, loan: GPUViewLoan
        ) {
            self.texture = texture
            self.targets = targets
            self.loan = loan
        }
    }

    private var device: GPUViewDevice
    private var renderer: Renderer
    private weak var viewport: ExternalImageView?

    init(_ prepared: consuming PreparedGPUView<Renderer>, viewport: ExternalImageView?) {
        device = prepared.device
        renderer = prepared.renderer
        self.viewport = viewport
    }

    func checkDevice() throws { try device.checkHealth() }

    var canBeginFrame: Bool { device.canBeginFrameWithoutWaiting }

    func makeImage(size: ExternalImageView.PixelSize) throws -> Image {
        let texture = try device.makeLentTexture(
            TextureDescriptor(
                "GPUView", width: size.width, height: size.height, format: .gpuViewOutput,
                usage: [.renderTarget, .sampled]))
        let loan = try GPUViewLoan(of: texture, on: device)
        return Image(
            texture: texture,
            targets: try renderer.makeTargets(size: GPUViewSize(size), device: &device),
            loan: loan)
    }

    func isFree(_ image: Image) -> Bool {
        image.loan.isReturned && image.loan.isDrawn(image.texture, on: device)
    }

    func draw(_ content: Renderer.Content, into image: Image) throws {
        try renderer.draw(
            content, targets: image.targets, output: image.texture, device: &device)
        image.loan.didSubmit(on: device)
    }

    func present(_ image: Image) throws {
        guard let viewport else { throw ExternalImageError.unavailable }
        try image.loan.present(image.texture, from: device, on: viewport)
    }
}
#endif
