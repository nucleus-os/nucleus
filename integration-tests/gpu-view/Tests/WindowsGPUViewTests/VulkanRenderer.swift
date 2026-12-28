import FrameExecution
import GPUViewTestSupport
import NucleusGraphics
import NucleusRendering
import NucleusUI
import PaintingVulkan
import RenderModel
import Renderer
import RendererVulkan
import Vulkan
import VulkanC

struct IgnoredWake: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

/// The Windows host's renderer, composing offscreen the images applications
/// draw on devices of their own.
@MainActor
final class VulkanRenderer: GPUViewTestRenderer {
    private let bootstrap: VulkanBootstrap
    private let core: RenderCore<VulkanRenderGPU>
    private let scene: ScenePublisher<VulkanRenderGPU>
    private let presenter: OffscreenPresenter
    private let service: Images

    init() throws {
        let host = SwiftResourceHost()
        guard
            let bootstrap = VulkanBootstrap.create(
                applicationName: "GPUViewTests", pipelineCache: nil, presentation: .headless),
            let core = RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap, qualification: .none, resourceHost: host,
                asyncRenderWakeSink: IgnoredWake(),
                makeComposer: { VulkanFrameComposer($0, $1) })
        else { throw Unavailable(what: "Vulkan device") }
        guard let uuid = core.gpu.lentImageDeviceUUID else {
            throw Unavailable(what: "import of shared images")
        }
        self.bootstrap = bootstrap
        self.core = core
        scene = ScenePublisher(
            store: RetainedTreeStore(resourceHost: host), core: core, wake: IgnoredWake())
        presenter = try OffscreenPresenter(device: core.gpu.device)
        let timelines = LentTimelines()
        service = unsafe Images(
            uuid: uuid,
            show: { surface, frame in
                let image = unsafe VulkanClientImage(
                    width: frame.width, height: frame.height, memory: frame.memory,
                    timeline: frame.timeline, drawn: frame.drawn, owner: frame.owner,
                    timelines: timelines, giveBack: frame.onRelease)
                return core.registerClientSurfaceImage(
                    clientSurfaceID: surface, image: image, width: UInt32(image.width),
                    height: UInt32(image.height),
                    contentGeneration: core.freshContentGeneration())
            }, release: { core.releaseSurfaceTexture(clientSurfaceID: $0) })
    }

    var images: any ExternalImageService { service }
    var store: RetainedTreeStore { scene.store }

    func attachOutput() {
        core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: 32, logicalHeight: 32,
            pixelWidth: 64, pixelHeight: 64, fractionalScale: 2)
    }

    func capture() throws -> GPUViewTestPixels {
        var bytes: [UInt8]?
        let request = FrameCopyRequest<VulkanFrameTarget>(
            outputID: 1, width: 64, height: 64, destination: .pixels)
        guard
            core.requestFrameCopy(
                1, request,
                completion: {
                    if case .copied(let pixels?) = $0 { bytes = pixels.bytes() }
                }), scene.renderReady(backend: presenter)
        else { throw Unavailable(what: "frame") }
        core.waitForGpuIdle()
        let deadline = ContinuousClock.now + .seconds(10)
        while bytes == nil, ContinuousClock.now < deadline { core.pollWork() }
        core.releaseRetiredGpuResources()
        guard let bytes else { throw Unavailable(what: "frame copy") }
        return GPUViewTestPixels(bytes: bytes, width: 64)
    }

    func shutDown() {
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
    }
}

/// Presents output 1 to an image nothing displays.
@MainActor
private final class OffscreenPresenter: @MainActor PresentationBackend {
    private static let usage: VK.ImageUsageFlags = [
        .colorAttachmentBit, .inputAttachmentBit, .sampledBit, .transferSrcBit, .transferDstBit,
    ]
    private let image: SharedImage
    private let queueFamily: UInt32

    init(device: VulkanDeviceLifetime) throws {
        guard let image = device.makeOffscreenImage(usage: Self.usage) else {
            throw Unavailable(what: "output image")
        }
        self.image = SharedImage(
            image, width: 64, height: 64, format: VK_FORMAT_B8G8R8A8_UNORM)
        queueFamily = device.graphicsQueueFamily
    }

    func presentableOutputIDs() -> [UInt64] { [1] }
    func isReadyToPresent(_ outputID: UInt64) -> Bool { outputID == 1 }
    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {}

    func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? {
        VulkanFrameTarget(
            image, tiling: VK_IMAGE_TILING_OPTIMAL, initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: Self.usage, queueFamily: queueFamily, hasAlpha: true, kind: .offscreen)
    }

    func didSubmitTarget(_ frame: RecordedFrame) -> Bool { true }
    func present(_ frame: RecordedFrame) -> PresentationAnswer { .accepted }
    func didPresentFrame() {}
    func discardAcquiredTarget(_ outputID: UInt64) {}
}

extension VulkanDeviceLifetime {
    /// A 64-pixel image in this device's memory.
    fileprivate func makeOffscreenImage(usage: VK.ImageUsageFlags) -> VkOwnedImageBox? {
        guard let createImage = unsafe dispatch.vkCreateImage,
            let destroyImage = unsafe dispatch.vkDestroyImage,
            let requirementsOf = unsafe dispatch.vkGetImageMemoryRequirements,
            let allocate = unsafe dispatch.vkAllocateMemory,
            let free = unsafe dispatch.vkFreeMemory,
            let bind = unsafe dispatch.vkBindImageMemory
        else { return nil }
        var info = unsafe VkImageCreateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
        unsafe info.imageType = VK_IMAGE_TYPE_2D
        unsafe info.format = VK_FORMAT_B8G8R8A8_UNORM
        unsafe info.extent = VkExtent3D(width: 64, height: 64, depth: 1)
        unsafe info.mipLevels = 1
        unsafe info.arrayLayers = 1
        unsafe info.samples = VK_SAMPLE_COUNT_1_BIT
        unsafe info.usage = usage.rawValue
        var image: VkImage?
        guard unsafe createImage(handle, &info, nil, &image) == VK_SUCCESS,
            let image = unsafe image
        else { return nil }
        var requirements = VkMemoryRequirements()
        unsafe requirementsOf(handle, image, &requirements)
        var allocation = unsafe VkMemoryAllocateInfo()
        unsafe allocation.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO
        unsafe allocation.allocationSize = requirements.size
        unsafe allocation.memoryTypeIndex = UInt32(requirements.memoryTypeBits.trailingZeroBitCount)
        var memory: VkDeviceMemory?
        guard unsafe allocate(handle, &allocation, nil, &memory) == VK_SUCCESS,
            let memory = unsafe memory,
            unsafe bind(handle, image, memory, 0) == VK_SUCCESS
        else { return nil }
        return unsafe VkOwnedImageBox(
            consuming: VkOwned(
                adopting: VK.Image(image), device: self,
                destroy: { device, image in
                    unsafe destroyImage(device, image.raw, nil)
                    unsafe free(device, memory, nil)
                }))
    }
}
