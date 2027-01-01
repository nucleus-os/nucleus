package import DmaBufLayout
// device as a VkImage. Used for both committed Wayland client buffers and the
// GBM scanout BO. The pNext chain assembly (external-memory + explicit DRM
// modifier plane layouts) and live import bind imported memory to the image.

#if os(Linux)
import BitmeadowDiagnostics
import BitmeadowGraphics
package import Vulkan
package import VulkanC

import Glibc

/// Only the driver's copied DRM values leave the physical-device probe.
@unsafe package func vulkanDRMProperties(
    _ physicalDevice: VkPhysicalDevice, query: PFN_vkGetPhysicalDeviceProperties2
) -> VkPhysicalDeviceDrmPropertiesEXT {
    var drm = unsafe VkPhysicalDeviceDrmPropertiesEXT()
    var properties = unsafe VkPhysicalDeviceProperties2()
    unsafe VK.withOutput(&properties, &drm) { unsafe query(physicalDevice, $0.pointer) }
    return unsafe drm
}

private func logDmaBufImportFailure(_ descriptor: DmaBufImageDescriptor, _ stage: String) {
    BitmeadowLogger(subsystem: "dmabuf-import").error(
        "failed stage=\(stage) size=\(descriptor.width)x\(descriptor.height) "
            + "format=\(descriptor.drmFormat) modifier=\(descriptor.modifier) "
            + "planes=\(descriptor.planes.count)")
}

extension DmaBufImageUse {
    package var usage: VK.ImageUsageFlags {
        switch self {
        case .sampled: [.sampledBit]
        case .renderTarget: [.colorAttachmentBit, .inputAttachmentBit, .transferSrcBit]
        case .copyDestination: [.transferDstBit]
        case .copySource: [.transferSrcBit]
        }
    }

    /// The `VkFormatFeatureFlags2` a modifier must offer for `usage`.
    var requiredFeatures: UInt64 {
        switch self {
        case .sampled:
            UInt64(VK_FORMAT_FEATURE_2_SAMPLED_IMAGE_BIT)
        case .renderTarget:
            UInt64(VK_FORMAT_FEATURE_2_COLOR_ATTACHMENT_BIT)
                | UInt64(VK_FORMAT_FEATURE_2_TRANSFER_SRC_BIT)
        case .copyDestination:
            UInt64(VK_FORMAT_FEATURE_2_TRANSFER_DST_BIT)
        case .copySource:
            UInt64(VK_FORMAT_FEATURE_2_TRANSFER_SRC_BIT)
        }
    }
}

/// Map a DRM fourcc to the Vulkan format Skia/the compositor sample it as.
package func vulkanFormatForDrm(_ fourcc: UInt32) -> VkFormat {
    switch fourcc {
    case DrmFourcc.xrgb8888, DrmFourcc.argb8888:
        return VK_FORMAT_B8G8R8A8_UNORM
    case DrmFourcc.xbgr8888, DrmFourcc.abgr8888:
        return VK_FORMAT_R8G8B8A8_UNORM
    case DrmFourcc.abgr16161616f:
        return VK_FORMAT_R16G16B16A16_SFLOAT
    case DrmFourcc.abgr2101010:
        return VK_FORMAT_A2B10G10R10_UNORM_PACK32
    case DrmFourcc.nv12:
        return VK_FORMAT_G8_B8R8_2PLANE_420_UNORM
    case DrmFourcc.p010:
        return VK_FORMAT_G10X6_B10X6R10X6_2PLANE_420_UNORM_3PACK16
    default:
        return VK_FORMAT_UNDEFINED
    }
}

/// Query the selected Vulkan physical device for the DRM format modifiers it
/// can import as DMA-BUF memory for `use`: each modifier offers the use's format
/// features and admits an image created with exactly the use's usage. The
/// sampled table is the source for zwp_linux_dmabuf feedback; the render-target
/// table bounds scanout allocation and capture targets. YCbCr is only sampled,
/// and a client's buffer has its format's planes alone, so the sampled table
/// leaves out modifiers that add planes.
package func queryDmaBufFormats(
    physicalDevice: VkPhysicalDevice,
    instanceDispatch: VK.InstanceDispatch,
    use: DmaBufImageUse
) -> [DmaBufFormatModifier] {
    guard let getFormatProperties = unsafe instanceDispatch.vkGetPhysicalDeviceFormatProperties2,
        let getImageFormatProperties =
            unsafe instanceDispatch.vkGetPhysicalDeviceImageFormatProperties2
    else {
        return []
    }

    var out: [DmaBufFormatModifier] = []
    for drmFormat in use == .sampled ? DrmFourcc.dmaBufFormats : DrmFourcc.rgbFormats {
        let vulkanFormat = vulkanFormatForDrm(drmFormat)
        guard vulkanFormat != VK_FORMAT_UNDEFINED else { continue }
        let planeCount = DrmFourcc.planes(drmFormat).count
        let modifiers = unsafe drmModifiers {
            unsafe getFormatProperties(physicalDevice, vulkanFormat, $0)
        }
        for modifier in modifiers {
            let features = modifier.drmFormatModifierTilingFeatures
            if features & use.requiredFeatures != use.requiredFeatures { continue }
            if use == .sampled, Int(modifier.drmFormatModifierPlaneCount) != planeCount { continue }
            if DrmFourcc.isYCbCr(drmFormat), YCbCrSampling(features: features) == nil { continue }

            let value = modifier.drmFormatModifier
            guard
                unsafe supportsDmaBufImage(
                    physicalDevice: physicalDevice,
                    getImageFormatProperties: getImageFormatProperties,
                    format: vulkanFormat,
                    modifier: value,
                    usage: use.usage,
                    requiredExternalFeature:
                        VK_EXTERNAL_MEMORY_FEATURE_IMPORTABLE_BIT.rawValue)
            else { continue }
            out.append(
                DmaBufFormatModifier(
                    format: drmFormat, modifier: value))
        }
    }
    return out
}

/// How the device samples one YCbCr format and modifier.
struct YCbCrSampling: Equatable {
    /// The modifier's `VkFormatFeatureFlags`.
    let features: UInt32

    /// Nil when the device places no chroma samples for it.
    init?(features: UInt64) {
        self.features = UInt32(truncatingIfNeeded: features)
        guard
            offers(VK_FORMAT_FEATURE_COSITED_CHROMA_SAMPLES_BIT)
                || offers(VK_FORMAT_FEATURE_MIDPOINT_CHROMA_SAMPLES_BIT)
        else { return nil }
    }

    /// Whether planes in memory of their own bind to one image.
    var bindsPlanesSeparately: Bool { offers(VK_FORMAT_FEATURE_DISJOINT_BIT) }

    private var chromaFilter: VkFilter {
        offers(VK_FORMAT_FEATURE_SAMPLED_IMAGE_YCBCR_CONVERSION_LINEAR_FILTER_BIT)
            ? VK_FILTER_LINEAR : VK_FILTER_NEAREST
    }

    /// How an image of `format` that holds `encoding` is read.
    func conversion(
        of format: VkFormat, holding encoding: YCbCrEncoding
    ) -> VulkanYCbCrConversion {
        let filtersApart = offers(
            VK_FORMAT_FEATURE_SAMPLED_IMAGE_YCBCR_CONVERSION_SEPARATE_RECONSTRUCTION_FILTER_BIT)
        return VulkanYCbCrConversion(
            format: format, model: encoding.matrix.model, range: encoding.range.samplerRange,
            chromaX: location(encoding.chromaX), chromaY: location(encoding.chromaY),
            chromaFilter: chromaFilter, filter: filtersApart ? VK_FILTER_LINEAR : chromaFilter)
    }

    /// `position`, or the other where the device places samples there alone.
    private func location(_ position: YCbCrEncoding.ChromaPosition) -> VkChromaLocation {
        let cosited = offers(VK_FORMAT_FEATURE_COSITED_CHROMA_SAMPLES_BIT)
        let midpoint = offers(VK_FORMAT_FEATURE_MIDPOINT_CHROMA_SAMPLES_BIT)
        return switch position {
        case .cosited: cosited ? VK_CHROMA_LOCATION_COSITED_EVEN : VK_CHROMA_LOCATION_MIDPOINT
        case .midpoint: midpoint ? VK_CHROMA_LOCATION_MIDPOINT : VK_CHROMA_LOCATION_COSITED_EVEN
        }
    }

    private func offers(_ feature: VkFormatFeatureFlagBits) -> Bool {
        features & feature.rawValue != 0
    }
}

extension YCbCrEncoding.Matrix {
    var model: VkSamplerYcbcrModelConversion {
        switch self {
        case .bt601: VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_601
        case .bt709: VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_709
        case .bt2020: VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_2020
        }
    }
}

extension YCbCrEncoding.Range {
    var samplerRange: VkSamplerYcbcrRange {
        switch self {
        case .full: VK_SAMPLER_YCBCR_RANGE_ITU_FULL
        case .limited: VK_SAMPLER_YCBCR_RANGE_ITU_NARROW
        }
    }
}

/// How the device samples each YCbCr layout in `layouts`.
func queryYCbCrSampling(
    _ layouts: [DmaBufFormatModifier], physicalDevice: VkPhysicalDevice,
    instanceDispatch: VK.InstanceDispatch
) -> [DmaBufFormatModifier: YCbCrSampling] {
    guard let getFormatProperties = unsafe instanceDispatch.vkGetPhysicalDeviceFormatProperties2
    else { return [:] }
    var sampling: [DmaBufFormatModifier: YCbCrSampling] = [:]
    for drmFormat in DrmFourcc.ycbcrFormats {
        let properties = unsafe drmModifiers {
            unsafe getFormatProperties(physicalDevice, vulkanFormatForDrm(drmFormat), $0)
        }
        for entry in properties {
            let layout = DmaBufFormatModifier(
                format: drmFormat, modifier: entry.drmFormatModifier)
            guard layouts.contains(layout) else { continue }
            sampling[layout] = YCbCrSampling(features: entry.drmFormatModifierTilingFeatures)
        }
    }
    return sampling
}

/// Build the `VkImageCreateInfo` chain for an imported DRM-modifier DMA-BUF and
/// invoke `body` with a borrowed pointer to the head. The explicit plane-layout
/// array and the external-memory/modifier links stay alive for the call only.
package func withDmaBufImportImageInfo<R>(
    _ descriptor: DmaBufImageDescriptor,
    _ body: (UnsafePointer<VkImageCreateInfo>) -> R
) -> R {
    let layouts = descriptor.planes.map { plane -> VkSubresourceLayout in
        var layout = VkSubresourceLayout()
        layout.offset = plane.offset
        layout.rowPitch = plane.rowPitch
        return layout
    }
    // A validated DMA-BUF has one to four planes.
    precondition((1...4).contains(layouts.count))
    return unsafe withVulkanArray(layouts.span) { count, pointer -> R in
        var modifierInfo = unsafe VkImageDrmFormatModifierExplicitCreateInfoEXT()
        unsafe modifierInfo.drmFormatModifier = descriptor.modifier
        unsafe modifierInfo.drmFormatModifierPlaneCount = count
        unsafe modifierInfo.pPlaneLayouts = pointer
        var externalInfo = unsafe VkExternalMemoryImageCreateInfo()
        unsafe externalInfo.handleTypes = VK.ExternalMemoryHandleTypeFlags.dmaBufBitEXT.rawValue
        var info = unsafe VkImageCreateInfo()
        let planeFds = descriptor.planes.map { $0.fd >= 0 ? $0.fd : descriptor.fd }
        if Set(planeFds).count > 1 {
            unsafe info.flags = VK.ImageCreateFlags.disjointBit.rawValue
        }
        unsafe info.imageType = VK_IMAGE_TYPE_2D
        unsafe info.format = vulkanFormatForDrm(descriptor.drmFormat)
        unsafe info.extent = VkExtent3D(
            width: descriptor.width, height: descriptor.height, depth: 1)
        unsafe info.mipLevels = 1
        unsafe info.arrayLayers = 1
        unsafe info.samples = VK_SAMPLE_COUNT_1_BIT
        unsafe info.tiling = VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT
        unsafe info.usage = descriptor.use.usage.rawValue
        unsafe info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
        unsafe info.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED
        return unsafe VK.withInput(&info, &externalInfo, &modifierInfo) { unsafe body($0.pointer) }
    }!
}

/// Import a DMA-BUF as a Vulkan image: create the image with the modifier chain,
/// import the dmabuf fd(s) as dedicated device memory, and bind them. Returns a
/// VkOwned image (which frees the bound memory on destruction via the closure)
/// or nil on any failure. Consumes ownership of every fd in `descriptor` on
/// success or failure.
/// The device owner outlives this table and import is render-thread confined;
/// every stored entry point is validated non-null before construction.
@safe struct DmaBufImportOperations {
    let createImage: PFN_vkCreateImage
    let destroyImage: PFN_vkDestroyImage
    let allocateMemory: PFN_vkAllocateMemory
    let freeMemory: PFN_vkFreeMemory
    let bindImageMemory: PFN_vkBindImageMemory
    let bindImageMemory2: PFN_vkBindImageMemory2
    let getMemoryFdProperties: PFN_vkGetMemoryFdPropertiesKHR
    let getImageSubresourceLayout: PFN_vkGetImageSubresourceLayout
    let getImageMemoryRequirements: PFN_vkGetImageMemoryRequirements
    let getImageMemoryRequirements2: PFN_vkGetImageMemoryRequirements2

    init?(_ dispatch: VK.DeviceDispatch) {
        guard let createImage = unsafe dispatch.vkCreateImage,
            let destroyImage = unsafe dispatch.vkDestroyImage,
            let allocateMemory = unsafe dispatch.vkAllocateMemory,
            let freeMemory = unsafe dispatch.vkFreeMemory,
            let bindImageMemory = unsafe dispatch.vkBindImageMemory,
            let bindImageMemory2 = unsafe dispatch.vkBindImageMemory2,
            let getMemoryFdProperties = unsafe dispatch.vkGetMemoryFdPropertiesKHR,
            let getImageSubresourceLayout = unsafe dispatch.vkGetImageSubresourceLayout,
            let getImageMemoryRequirements =
                unsafe dispatch.vkGetImageMemoryRequirements,
            let getImageMemoryRequirements2 =
                unsafe dispatch.vkGetImageMemoryRequirements2
        else { return nil }
        unsafe self.init(
            createImage: createImage,
            destroyImage: destroyImage,
            allocateMemory: allocateMemory,
            freeMemory: freeMemory,
            bindImageMemory: bindImageMemory,
            bindImageMemory2: bindImageMemory2,
            getMemoryFdProperties: getMemoryFdProperties,
            getImageSubresourceLayout: getImageSubresourceLayout,
            getImageMemoryRequirements: getImageMemoryRequirements,
            getImageMemoryRequirements2: getImageMemoryRequirements2)
    }

    init(
        createImage: @escaping PFN_vkCreateImage,
        destroyImage: @escaping PFN_vkDestroyImage,
        allocateMemory: @escaping PFN_vkAllocateMemory,
        freeMemory: @escaping PFN_vkFreeMemory,
        bindImageMemory: @escaping PFN_vkBindImageMemory,
        bindImageMemory2: @escaping PFN_vkBindImageMemory2,
        getMemoryFdProperties: @escaping PFN_vkGetMemoryFdPropertiesKHR,
        getImageSubresourceLayout: @escaping PFN_vkGetImageSubresourceLayout,
        getImageMemoryRequirements:
            @escaping PFN_vkGetImageMemoryRequirements,
        getImageMemoryRequirements2:
            @escaping PFN_vkGetImageMemoryRequirements2
    ) {
        unsafe self.createImage = unsafe createImage
        unsafe self.destroyImage = unsafe destroyImage
        unsafe self.allocateMemory = unsafe allocateMemory
        unsafe self.freeMemory = unsafe freeMemory
        unsafe self.bindImageMemory = unsafe bindImageMemory
        unsafe self.bindImageMemory2 = unsafe bindImageMemory2
        unsafe self.getMemoryFdProperties = unsafe getMemoryFdProperties
        unsafe self.getImageSubresourceLayout = unsafe getImageSubresourceLayout
        unsafe self.getImageMemoryRequirements = unsafe getImageMemoryRequirements
        unsafe self.getImageMemoryRequirements2 = unsafe getImageMemoryRequirements2
    }
}

package func importDmaBufImage(
    device: VulkanDeviceLifetime,
    descriptor: DmaBufImageDescriptor
) -> VkOwned<VK.Image>? {
    importDmaBufImage(
        device: device,
        operations: DmaBufImportOperations(device.dispatch),
        descriptor: descriptor)
}

/// The operation-table overload is intentionally internal. Tests inject Vulkan
/// failures through it without a loader, while production always constructs the
/// table from the generated device dispatch above.
func importDmaBufImage(
    device owner: VulkanDeviceLifetime,
    operations: DmaBufImportOperations?,
    descriptor: DmaBufImageDescriptor
) -> VkOwned<VK.Image>? {
    let device = unsafe owner.handle
    var ownedPlaneFds = descriptor.planes.map { $0.fd >= 0 ? $0.fd : descriptor.fd }
    if ownedPlaneFds.isEmpty { ownedPlaneFds = [descriptor.fd] }
    // Ownership is per *unique fd value*: several planes of one buffer can share a
    // single dmabuf fd (e.g. NV12 packed in one BO), and Vulkan takes ownership of
    // an imported fd exactly once (freeing the bound `VkDeviceMemory` closes it).
    // Track consumption and cleanup by value — never per plane index — so an aliased
    // fd is not closed twice, nor closed after Vulkan already owns it.
    var uniqueOwnedFds = Set(ownedPlaneFds.filter { $0 >= 0 })
    // The contract consumes *every* fd in the descriptor, including the primary
    // `descriptor.fd`. It is already covered whenever a plane defers to it (fd < 0),
    // but a descriptor whose planes all carry explicit fds would otherwise strand a
    // distinct primary fd — track it so cleanup closes it too (the Set dedups the
    // common aliased case, and per-value consume-tracking prevents any double close).
    if descriptor.fd >= 0 { uniqueOwnedFds.insert(descriptor.fd) }
    var consumedFds = Set<Int32>()
    defer {
        for fd in uniqueOwnedFds where !consumedFds.contains(fd) {
            close(fd)
        }
    }

    // A DRM-modifier image has one to three planes. Every plane must resolve to
    // an owned descriptor, and a multi-plane layout must either alias one fd or
    // provide one distinct fd per plane. Partially aliased layouts cannot be
    // represented by the Vulkan disjoint-plane binding model and would attempt
    // to import the same consumed fd twice.
    let distinctPlaneFds = Set(ownedPlaneFds)
    guard descriptor.hasValidLayout,
        vulkanFormatForDrm(descriptor.drmFormat) != VK_FORMAT_UNDEFINED,
        distinctPlaneFds.count == 1
            || distinctPlaneFds.count == ownedPlaneFds.count,
        let operations
    else {
        logDmaBufImportFailure(descriptor, "invalid-layout-or-dispatch")
        return nil
    }

    let createImage = unsafe operations.createImage
    let destroyImage = unsafe operations.destroyImage
    let allocateMemory = unsafe operations.allocateMemory
    let freeMemory = unsafe operations.freeMemory
    let bindImageMemory = unsafe operations.bindImageMemory
    let bindImageMemory2 = unsafe operations.bindImageMemory2
    let getMemoryFdProperties = unsafe operations.getMemoryFdProperties
    let getImageMemoryRequirements = unsafe operations.getImageMemoryRequirements
    let getImageMemoryRequirements2 = unsafe operations.getImageMemoryRequirements2

    var image: VkImage? = nil
    let createResult = unsafe withDmaBufImportImageInfo(descriptor) { infoPtr in
        unsafe createImage(device, infoPtr, nil, &image)
    }
    guard createResult == VK_SUCCESS, let image = unsafe image else {
        logDmaBufImportFailure(descriptor, "vkCreateImage-result-\(createResult.rawValue)")
        return nil
    }

    var ok = false
    defer { if !ok { unsafe destroyImage(device, image, nil) } }

    var memories: [VkDeviceMemory] = unsafe []
    // Separate planes each import their own memory. A shared fd binds once.
    let separatePlaneMemory = distinctPlaneFds.count > 1

    func allocateImportedMemory(fdIndex: Int, requirements: VkMemoryRequirements) -> VkDeviceMemory?
    {
        var fdProps = unsafe VkMemoryFdPropertiesKHR()
        unsafe fdProps.sType = VK_STRUCTURE_TYPE_MEMORY_FD_PROPERTIES_KHR
        let fd = ownedPlaneFds[fdIndex]
        let fdPropertiesResult = unsafe getMemoryFdProperties(
            device, VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT, fd, &fdProps)
        guard fdPropertiesResult == VK_SUCCESS else {
            logDmaBufImportFailure(
                descriptor, "vkGetMemoryFdProperties-result-\(fdPropertiesResult.rawValue)")
            return nil
        }
        let typeBits = unsafe requirements.memoryTypeBits & fdProps.memoryTypeBits
        guard typeBits != 0 else {
            logDmaBufImportFailure(descriptor, "no-compatible-memory-type")
            return nil
        }
        // As the buffer was allocated: a frame copied for another device lies
        // in the system memory that device reads, and a client's buffer lies
        // in either kind.
        let memoryTypeIndex =
            VulkanDmaBuf.memoryTypeIndex(
                device: owner, allowed: typeBits, hostCached: descriptor.use == .copyDestination)
            ?? UInt32(typeBits.trailingZeroBitCount)

        var dedicated = unsafe VkMemoryDedicatedAllocateInfo()
        // Memory of one plane among several is dedicated to no image.
        if !separatePlaneMemory { unsafe dedicated.image = image }
        var importInfo = unsafe VkImportMemoryFdInfoKHR()
        unsafe importInfo.handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT
        unsafe importInfo.fd = fd
        var allocInfo = unsafe VkMemoryAllocateInfo()
        unsafe allocInfo.allocationSize = requirements.size
        unsafe allocInfo.memoryTypeIndex = memoryTypeIndex
        var memory: VkDeviceMemory? = nil
        let allocated = unsafe VK.withInput(&allocInfo, &importInfo, &dedicated) {
            unsafe allocateMemory(device, $0.pointer, nil, &memory)
        }
        guard allocated == VK_SUCCESS, let memory = unsafe memory else {
            logDmaBufImportFailure(descriptor, "vkAllocateMemory-result-\(allocated.rawValue)")
            return nil
        }
        consumedFds.insert(fd)
        return unsafe memory
    }

    if separatePlaneMemory {
        var binds: [VkBindImageMemoryInfo] = unsafe []
        var planeInfos: [VkBindImagePlaneMemoryInfo] = unsafe []
        for i in descriptor.planes.indices {
            var planeReq = unsafe VkImagePlaneMemoryRequirementsInfo()
            unsafe planeReq.planeAspect = dmaBufPlaneAspect(i)

            var reqInfo = unsafe VkImageMemoryRequirementsInfo2()
            unsafe reqInfo.image = unsafe image

            var req2 = unsafe VkMemoryRequirements2()
            unsafe req2.sType = VK_STRUCTURE_TYPE_MEMORY_REQUIREMENTS_2
            unsafe VK.withInput(&reqInfo, &planeReq) {
                unsafe getImageMemoryRequirements2(device, $0.pointer, &req2)
            }

            guard
                let memory = unsafe allocateImportedMemory(
                    fdIndex: i, requirements: req2.memoryRequirements)
            else {
                for unsafe m in unsafe memories { unsafe freeMemory(device, m, nil) }
                return nil
            }
            unsafe memories.append(memory)

            var planeInfo = unsafe VkBindImagePlaneMemoryInfo()
            unsafe planeInfo.planeAspect = dmaBufPlaneAspect(i)
            unsafe planeInfos.append(planeInfo)

            var bind = unsafe VkBindImageMemoryInfo()
            unsafe bind.image = unsafe image
            unsafe bind.memory = unsafe memory
            unsafe bind.memoryOffset = 0
            unsafe binds.append(bind)
        }
        let bindResult = unsafe VK.withPlaneBindings(&binds, planes: &planeInfos) {
            unsafe bindImageMemory2(device, $0, $1.pointer)
        }
        guard let bindResult else {
            for unsafe m in unsafe memories { unsafe freeMemory(device, m, nil) }
            return nil
        }
        guard bindResult == VK_SUCCESS else {
            logDmaBufImportFailure(descriptor, "vkBindImageMemory2-result-\(bindResult.rawValue)")
            for unsafe m in unsafe memories { unsafe freeMemory(device, m, nil) }
            return nil
        }
    } else {
        var requirements = VkMemoryRequirements()
        unsafe getImageMemoryRequirements(device, image, &requirements)
        if descriptor.modifier == 0, DrmFourcc.isYCbCr(descriptor.drmFormat) {
            // A driver can accept the explicit offsets but map each plane
            // through its last whole page. Check the actual footprints before
            // binding both planes in one allocation, even for direct scanout.
            func footprint(_ index: Int) -> Range<UInt64>? {
                var part = VkImageSubresource()
                part.aspectMask = dmaBufPlaneAspect(index).rawValue
                var layout = VkSubresourceLayout()
                unsafe operations.getImageSubresourceLayout(device, image, &part, &layout)
                let plane = descriptor.planes[index]
                guard layout.offset == plane.offset, layout.rowPitch == plane.rowPitch,
                    layout.size > 0, layout.size <= requirements.size,
                    layout.offset <= requirements.size - layout.size
                else { return nil }
                return layout.offset..<(layout.offset + layout.size)
            }
            guard descriptor.planes.count == 2, let luma = footprint(0),
                let chroma = footprint(1), !luma.overlaps(chroma)
            else {
                logDmaBufImportFailure(descriptor, "invalid-shared-video-layout")
                return nil
            }
        }
        guard let memory = unsafe allocateImportedMemory(fdIndex: 0, requirements: requirements)
        else {
            return nil
        }
        unsafe memories.append(memory)
        let bindResult = unsafe bindImageMemory(device, image, memory, 0)
        guard bindResult == VK_SUCCESS else {
            logDmaBufImportFailure(descriptor, "vkBindImageMemory-result-\(bindResult.rawValue)")
            for unsafe m in unsafe memories { unsafe freeMemory(device, m, nil) }
            return nil
        }
    }

    guard unsafe !memories.isEmpty else {
        return nil
    }

    ok = true
    return unsafe VkOwned(
        adopting: VK.Image(image), device: owner,
        destroy: { d, img in
            unsafe destroyImage(d, img.raw, nil)
            for unsafe memory in unsafe memories { unsafe freeMemory(d, memory, nil) }
        })
}

/// An image laid out by a DRM modifier binds memory planes.
private func dmaBufPlaneAspect(_ index: Int) -> VkImageAspectFlagBits {
    switch index {
    case 0: return VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT
    case 1: return VK_IMAGE_ASPECT_MEMORY_PLANE_1_BIT_EXT
    default: return VK_IMAGE_ASPECT_MEMORY_PLANE_2_BIT_EXT
    }
}
#endif
