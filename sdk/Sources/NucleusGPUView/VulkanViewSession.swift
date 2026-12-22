internal import GPUViewLifecycle
internal import NucleusDmaBuf
internal import NucleusGPU
internal import NucleusUI

/// What a worker prepared, on its way to the UI actor.
struct PreparedVulkanView<Renderer: ~Copyable>: ~Copyable {
    var device: VulkanDevice
    var renderer: Renderer
}

/// Open `target`'s device and create the renderer on a worker.
@concurrent
func prepareVulkanView<Renderer: ~Copyable>(
    target: DmaBufTarget, shaders: GPUViewShaders,
    prepare: @Sendable (inout GPUViewDevice) throws -> sending Renderer
) async throws -> sending PreparedVulkanView<Renderer> {
    var device = try VulkanDevice(
        renderDevice: target.renderDevice,
        modifiers: target.formats.filter { $0.fourcc == VulkanDevice.argb8888 }.map(\.modifier),
        shaders: try shaders.load(), uniformBuffers: shaders.uniformBuffers,
        storageBuffers: shaders.storageBuffers)
    // Building pipelines takes longest, and the view may have left by now.
    try Task.checkCancellation()
    let renderer = try prepare(&device)
    return PreparedVulkanView(device: device, renderer: renderer)
}

/// A renderer on its Vulkan device, lending DMA-BUF images to the window.
@MainActor
final class VulkanViewSession<Renderer: GPUViewRenderer & ~Copyable>: GPUViewSession {
    @MainActor
    final class Image {
        let texture: GPUTexture
        let targets: Renderer.Targets
        /// Whether the window may still sample the image.
        var isHeld = false

        init(texture: consuming GPUTexture, targets: Renderer.Targets) {
            self.texture = texture
            self.targets = targets
        }
    }

    private var device: VulkanDevice
    private var renderer: Renderer
    private weak var viewport: ExternalImageView?

    init(_ prepared: consuming PreparedVulkanView<Renderer>, viewport: ExternalImageView?) {
        device = prepared.device
        renderer = prepared.renderer
        self.viewport = viewport
    }

    var canBeginFrame: Bool { device.canBeginFrameWithoutWaiting }

    func makeImage(size: GPUViewSize) throws -> Image {
        let texture = try device.makeTexture(
            TextureDescriptor(
                "GPUView", width: size.width, height: size.height, format: .bgra8UnormSrgb,
                usage: .renderTarget))
        return Image(
            texture: texture, targets: try renderer.makeTargets(size: size, device: &device))
    }

    func isFree(_ image: Image) -> Bool {
        !image.isHeld && device.hasCompletedWork(on: image.texture)
    }

    func draw(_ content: Renderer.Content, into image: Image) throws {
        try renderer.draw(
            content, targets: image.targets, output: image.texture, device: &device)
    }

    func present(_ image: Image) throws {
        guard let viewport else { throw ExternalImageError.unavailable }
        let info = image.texture.info
        try device.withPresentationImage(image.texture) { descriptor, modifier, planes, fence in
            try viewport.present(
                DmaBufImageFrame(
                    width: info.width, height: info.height,
                    format: DmaBufFormat(fourcc: VulkanDevice.argb8888, modifier: modifier),
                    planes: planes.map {
                        DmaBufImagePlane(
                            fileDescriptor: descriptor, offset: $0.offset, rowPitch: $0.rowPitch)
                    },
                    acquireFence: fence, onRelease: { image.isHeld = false }))
        }
        image.isHeld = true
    }
}

extension ExternalImageView {
    /// Where this view's window takes frames.
    var gpuViewHost: GPUViewHost<DmaBufTarget> {
        guard let target = dmaBufTarget else { return .unavailable }
        // The window's renderer lists no formats until it is running.
        guard !target.formats.isEmpty, window?.surfaceAssociation != nil else { return .pending }
        guard let size = pixelSize else { return .empty }
        return .ready(target, size)
    }
}
