// device as a VkImage. Used for both committed Wayland client buffers and the
// GBM scanout BO. The pNext chain assembly (external-memory + explicit DRM
// modifier plane layouts) and live import bind imported memory to the image.

#if os(Linux) || os(Android)
import NucleusDiagnostics
import NucleusRenderer
package import Vulkan
package import VulkanC

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#endif

private func logDmaBufImportFailure(_ descriptor: DmaBufImageDescriptor, _ stage: String) {
    NucleusLogger(subsystem: "dmabuf-import").error(
        "failed stage=\(stage) size=\(descriptor.width)x\(descriptor.height) "
            + "format=\(descriptor.drmFormat) modifier=\(descriptor.modifier) "
            + "planes=\(descriptor.planes.count)")
}

package struct DmaBufPlane: Equatable, Sendable {
    /// Borrowed or owned dmabuf fd for this plane. `-1` means use the
    /// descriptor's primary fd. `importDmaBufImage` consumes the fds it receives.
    package var fd: Int32
    package var offset: UInt64
    package var rowPitch: UInt64
    package init(fd: Int32 = -1, offset: UInt64, rowPitch: UInt64) {
        self.fd = fd
        self.offset = offset
        self.rowPitch = rowPitch
    }
}

package struct DmaBufImageDescriptor {
    package var fd: Int32
    package var width: UInt32
    package var height: UInt32
    /// DRM fourcc (e.g. `DRM_FORMAT_XRGB8888`).
    package var drmFormat: UInt32
    package var modifier: UInt64
    package var planes: [DmaBufPlane]
    /// The image usage the import is created with, fixed by its use.
    package var usage: VK.ImageUsageFlags

    package init(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane], use: DmaBufImageUse = .sampled
    ) {
        self.fd = fd
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
        self.usage = use.usage
    }
}

/// What the renderer does with an imported DMA-BUF. The use fixes both the
/// usage the image is created with and the format features its modifier must
/// offer, so the modifier table a use advertises and the import it performs
/// agree.
package enum DmaBufImageUse: Sendable, CaseIterable {
    /// Client content the compositor samples.
    case sampled
    /// A buffer the renderer draws into and reads back: an output's scanout
    /// slot or a capture target. Graphite wraps it as a render target, which
    /// needs input-attachment usage for its blends and transfer-source usage
    /// for readback.
    case renderTarget
    /// A buffer another device scans out that the renderer copies each frame
    /// into, because it cannot render in the layout that device takes:
    /// NVIDIA offers linear only as a copy destination.
    case copyDestination

    package var usage: VK.ImageUsageFlags {
        switch self {
        case .sampled: [.sampledBit]
        case .renderTarget: [.colorAttachmentBit, .inputAttachmentBit, .transferSrcBit]
        case .copyDestination: [.transferDstBit]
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
        }
    }
}

package struct DmaBufFormatModifier: Equatable, Sendable {
    package var format: UInt32
    package var modifier: UInt64

    package init(format: UInt32, modifier: UInt64) {
        self.format = format
        self.modifier = modifier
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
    default:
        return VK_FORMAT_UNDEFINED
    }
}

@unsafe private func supportsDmaBufImage(
    physicalDevice: VkPhysicalDevice,
    getImageFormatProperties:
        PFN_vkGetPhysicalDeviceImageFormatProperties2,
    format: VkFormat,
    modifier: UInt64,
    usage: VK.ImageUsageFlags,
    requiredExternalFeature: UInt32
) -> Bool {
    var externalInfo =
        unsafe VkPhysicalDeviceExternalImageFormatInfo()
    unsafe externalInfo.sType =
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTERNAL_IMAGE_FORMAT_INFO
    unsafe externalInfo.handleType =
        VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT

    var modifierInfo =
        unsafe VkPhysicalDeviceImageDrmFormatModifierInfoEXT()
    unsafe modifierInfo.sType =
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_DRM_FORMAT_MODIFIER_INFO_EXT
    unsafe modifierInfo.drmFormatModifier = modifier
    unsafe modifierInfo.sharingMode = VK_SHARING_MODE_EXCLUSIVE

    var imageInfo = unsafe VkPhysicalDeviceImageFormatInfo2()
    unsafe imageInfo.sType =
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_FORMAT_INFO_2
    unsafe imageInfo.format = format
    unsafe imageInfo.type = VK_IMAGE_TYPE_2D
    unsafe imageInfo.tiling =
        VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT
    unsafe imageInfo.usage = usage.rawValue

    var externalProperties =
        unsafe VkExternalImageFormatProperties()
    unsafe externalProperties.sType =
        VK_STRUCTURE_TYPE_EXTERNAL_IMAGE_FORMAT_PROPERTIES
    var imageProperties = unsafe VkImageFormatProperties2()
    unsafe imageProperties.sType =
        VK_STRUCTURE_TYPE_IMAGE_FORMAT_PROPERTIES_2
    let result = withUnsafePointer(to: &externalInfo) {
        externalPointer in
        unsafe modifierInfo.pNext =
            UnsafeRawPointer(externalPointer)
        return withUnsafePointer(to: &modifierInfo) {
            modifierPointer in
            unsafe imageInfo.pNext =
                UnsafeRawPointer(modifierPointer)
            return withUnsafeMutablePointer(
                to: &externalProperties
            ) { externalPropertiesPointer in
                unsafe imageProperties.pNext =
                    UnsafeMutableRawPointer(
                        externalPropertiesPointer)
                return unsafe getImageFormatProperties(
                    physicalDevice,
                    &imageInfo,
                    &imageProperties)
            }
        }
    }
    guard result == VK_SUCCESS else { return false }
    let features =
        unsafe externalProperties
        .externalMemoryProperties.externalMemoryFeatures
    return features & requiredExternalFeature != 0
}

/// Query the selected Vulkan physical device for the DRM format modifiers it
/// can import as DMA-BUF memory for `use`: each modifier offers the use's format
/// features and admits an image created with exactly the use's usage. The
/// sampled table is the source for zwp_linux_dmabuf feedback; the render-target
/// table bounds scanout allocation and capture targets.
package func queryDmaBufFormats(
    physicalDevice: VkPhysicalDevice,
    instanceDispatch: VK.InstanceDispatch,
    use: DmaBufImageUse,
    drmFormats: [UInt32] = DrmFourcc.dmaBufFormats
) -> [DmaBufFormatModifier] {
    guard let getFormatProperties = unsafe instanceDispatch.vkGetPhysicalDeviceFormatProperties2,
        let getImageFormatProperties =
            unsafe instanceDispatch.vkGetPhysicalDeviceImageFormatProperties2
    else {
        return []
    }

    var out: [DmaBufFormatModifier] = []
    for drmFormat in drmFormats {
        let vulkanFormat = vulkanFormatForDrm(drmFormat)
        guard vulkanFormat != VK_FORMAT_UNDEFINED else { continue }
        var list = unsafe VkDrmFormatModifierPropertiesList2EXT()
        unsafe list.sType = VK_STRUCTURE_TYPE_DRM_FORMAT_MODIFIER_PROPERTIES_LIST_2_EXT

        var props = unsafe VkFormatProperties2()
        unsafe props.sType = VK_STRUCTURE_TYPE_FORMAT_PROPERTIES_2
        withUnsafeMutablePointer(to: &list) { listPtr in
            unsafe props.pNext = UnsafeMutableRawPointer(listPtr)
            unsafe getFormatProperties(physicalDevice, vulkanFormat, &props)
        }
        guard unsafe list.drmFormatModifierCount > 0 else { continue }

        var modifiers = unsafe [VkDrmFormatModifierProperties2EXT](
            repeating: VkDrmFormatModifierProperties2EXT(),
            count: Int(list.drmFormatModifierCount))
        modifiers.withUnsafeMutableBufferPointer { buffer in
            unsafe list.pDrmFormatModifierProperties = buffer.baseAddress
            withUnsafeMutablePointer(to: &list) { listPtr in
                unsafe props.pNext = UnsafeMutableRawPointer(listPtr)
                unsafe getFormatProperties(physicalDevice, vulkanFormat, &props)
            }
        }

        for modifier in modifiers {
            let features = modifier.drmFormatModifierTilingFeatures
            if features & use.requiredFeatures != use.requiredFeatures { continue }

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
    return layouts.withUnsafeBufferPointer { layoutBuffer -> R in
        var modifierInfo = unsafe VkImageDrmFormatModifierExplicitCreateInfoEXT()
        unsafe modifierInfo.sType =
            VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_EXPLICIT_CREATE_INFO_EXT
        unsafe modifierInfo.drmFormatModifier = descriptor.modifier
        unsafe modifierInfo.drmFormatModifierPlaneCount = UInt32(descriptor.planes.count)
        unsafe modifierInfo.pPlaneLayouts = layoutBuffer.baseAddress

        return withUnsafePointer(to: &modifierInfo) { modifierPtr -> R in
            var externalInfo = unsafe VkExternalMemoryImageCreateInfo()
            unsafe externalInfo.sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO
            unsafe externalInfo.pNext = unsafe UnsafeRawPointer(modifierPtr)
            unsafe externalInfo.handleTypes = VK.ExternalMemoryHandleTypeFlags.dmaBufBitEXT.rawValue

            return withUnsafePointer(to: &externalInfo) { externalPtr -> R in
                var info = unsafe VkImageCreateInfo()
                unsafe info.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
                unsafe info.pNext = unsafe UnsafeRawPointer(externalPtr)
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
                unsafe info.usage = descriptor.usage.rawValue
                unsafe info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
                unsafe info.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED
                return withUnsafePointer(to: &info) { unsafe body($0) }
            }
        }
    }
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
        unsafe self.getImageMemoryRequirements = unsafe getImageMemoryRequirements
        unsafe self.getImageMemoryRequirements2 = unsafe getImageMemoryRequirements2
    }
}

package func importDmaBufImage(
    device: VulkanDeviceLifetime,
    descriptor: DmaBufImageDescriptor
) -> VkOwned<VkImage>? {
    unsafe importDmaBufImage(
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
) -> VkOwned<VkImage>? {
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
    guard descriptor.width > 0,
        descriptor.height > 0,
        vulkanFormatForDrm(descriptor.drmFormat) != VK_FORMAT_UNDEFINED,
        (1...3).contains(descriptor.planes.count),
        ownedPlaneFds.allSatisfy({ $0 >= 0 }),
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
    // Distinct fds ⇒ each plane imports its own dedicated memory; a shared fd ⇒ one
    // memory covers every plane (imported once, below).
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
        let memoryTypeIndex = UInt32(typeBits.trailingZeroBitCount)

        var dedicated = unsafe VkMemoryDedicatedAllocateInfo()
        unsafe dedicated.sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO
        unsafe dedicated.image = unsafe image

        var memory: VkDeviceMemory? = nil
        let allocated = withUnsafeMutablePointer(to: &dedicated) { dedicatedPtr -> Bool in
            var importInfo = unsafe VkImportMemoryFdInfoKHR()
            unsafe importInfo.sType = VK_STRUCTURE_TYPE_IMPORT_MEMORY_FD_INFO_KHR
            unsafe importInfo.pNext = UnsafeRawPointer(dedicatedPtr)
            unsafe importInfo.handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT
            unsafe importInfo.fd = fd
            return withUnsafePointer(to: &importInfo) { importPtr -> Bool in
                var allocInfo = unsafe VkMemoryAllocateInfo()
                unsafe allocInfo.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO
                unsafe allocInfo.pNext = unsafe UnsafeRawPointer(importPtr)
                unsafe allocInfo.allocationSize = requirements.size
                unsafe allocInfo.memoryTypeIndex = memoryTypeIndex
                return unsafe allocateMemory(device, &allocInfo, nil, &memory) == VK_SUCCESS
            }
        }
        guard allocated, let memory = unsafe memory else {
            logDmaBufImportFailure(descriptor, "vkAllocateMemory")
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
            unsafe planeReq.sType = VK_STRUCTURE_TYPE_IMAGE_PLANE_MEMORY_REQUIREMENTS_INFO
            unsafe planeReq.planeAspect = dmaBufPlaneAspect(i)

            var reqInfo = unsafe VkImageMemoryRequirementsInfo2()
            unsafe reqInfo.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_REQUIREMENTS_INFO_2
            unsafe reqInfo.image = unsafe image

            var req2 = unsafe VkMemoryRequirements2()
            unsafe req2.sType = VK_STRUCTURE_TYPE_MEMORY_REQUIREMENTS_2
            withUnsafeMutablePointer(to: &planeReq) { planeReqPtr in
                unsafe reqInfo.pNext = UnsafeRawPointer(planeReqPtr)
                unsafe getImageMemoryRequirements2(device, &reqInfo, &req2)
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
            unsafe planeInfo.sType = VK_STRUCTURE_TYPE_BIND_IMAGE_PLANE_MEMORY_INFO
            unsafe planeInfo.planeAspect = dmaBufPlaneAspect(i)
            unsafe planeInfos.append(planeInfo)

            var bind = unsafe VkBindImageMemoryInfo()
            unsafe bind.sType = VK_STRUCTURE_TYPE_BIND_IMAGE_MEMORY_INFO
            unsafe bind.image = unsafe image
            unsafe bind.memory = unsafe memory
            unsafe bind.memoryOffset = 0
            unsafe binds.append(bind)
        }
        let bindResult = planeInfos.withUnsafeMutableBufferPointer { planeBuffer in
            for i in unsafe binds.indices {
                unsafe binds[i].pNext = unsafe UnsafeRawPointer(
                    planeBuffer.baseAddress!.advanced(by: i))
            }
            return binds.withUnsafeMutableBufferPointer { bindBuffer in
                unsafe bindImageMemory2(device, UInt32(bindBuffer.count), bindBuffer.baseAddress)
            }
        }
        guard bindResult == VK_SUCCESS else {
            logDmaBufImportFailure(descriptor, "vkBindImageMemory2-result-\(bindResult.rawValue)")
            for unsafe m in unsafe memories { unsafe freeMemory(device, m, nil) }
            return nil
        }
    } else {
        var requirements = VkMemoryRequirements()
        unsafe getImageMemoryRequirements(device, image, &requirements)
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
        adopting: image, device: owner,
        destroy: { d, img in
            unsafe destroyImage(d, img, nil)
            for unsafe memory in unsafe memories { unsafe freeMemory(d, memory, nil) }
        })
}

private func dmaBufPlaneAspect(_ index: Int) -> VkImageAspectFlagBits {
    switch index {
    case 0: return VK_IMAGE_ASPECT_PLANE_0_BIT
    case 1: return VK_IMAGE_ASPECT_PLANE_1_BIT
    default: return VK_IMAGE_ASPECT_PLANE_2_BIT
    }
}
#endif
