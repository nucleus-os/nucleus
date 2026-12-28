internal import DmaBufLayout
import PaintingVulkan
import Vulkan
import VulkanC

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

/// Which renderer composes what a test shows. What a core promises its callers
/// holds with either.
enum Composing: CaseIterable {
    case graphite, native

    var maker: RenderCore<VulkanRenderGPU>.ComposerMaker? {
        switch self {
        case .graphite: nil
        case .native: { VulkanFrameComposer($0, $1) }
        }
    }
}

extension ScanoutBuffer {
    /// The buffer as what `gpu` draws frames into, each over whatever the one
    /// before it left.
    func frameTarget(on gpu: VulkanRenderGPU) -> VulkanFrameTarget {
        let format = vulkanFormatForDrm(drmFormat)
        var target = VulkanFrameTarget(
            image: imageHandle, width: Int32(width), height: Int32(height), format: format,
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: gpu.device.graphicsQueueFamily, hasAlpha: true, kind: .clientBackingStore)
        target.backing = FrameTargetBacking(
            SharedImage(image, width: width, height: height, format: format), keeping: [self])
        return target
    }
}
