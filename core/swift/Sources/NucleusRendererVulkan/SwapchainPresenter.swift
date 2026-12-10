#if os(Linux) || os(Android)
import NucleusDiagnostics
internal import NucleusRenderer
import Vulkan
import VulkanC

/// The per-frame outcome exposed to platform adapters.
package enum SwapchainStatus: Sendable {
    case none, noSurface, invalidSurface, recreated, acquireFailed, renderFailed, presentFailed,
        posted
}

/// The platform clock that paces a swapchain's presents: on Wayland, the
/// surface's frame callbacks.
@MainActor
package protocol SwapchainFrameClock: AnyObject {
    /// Whether the surface may present a new frame now.
    var isDue: Bool { get }
    /// The next present carries the clock's request: the clock asks for its
    /// next tick on the surface's pending state, which that present commits.
    /// `targetNanoseconds` is the presentation the frame was rendered for,
    /// nil when it presents as soon as it is ready.
    func willPresent(aimingAt targetNanoseconds: UInt64?)
    /// The present the clock armed for never reached the display system.
    func presentFailed()
}

/// Generic Vulkan WSI backend shared by Android and the Wayland client shell.
///
/// Synchronization ownership is deliberately split:
/// - two frame slots own acquire semaphores and submission-completion fences;
/// - each swapchain image owns the binary semaphore consumed by presentation and
///   the `VK_KHR_swapchain_maintenance1` presentation-completion fence;
/// - retired swapchain generations stay alive until every armed presentation
///   fence signals. No steady-state queue/device idle operation is used.
@MainActor
/// Main-actor isolation serializes every handle access. The presenter owns all
/// synchronization objects and generations until their completion fences signal.
@safe package final class SwapchainPresenter: PresentationBackend {
    package typealias GPU = VulkanRenderGPU

    package let outputID: UInt64

    /// Graphite requires input-attachment usage on every Vulkan color render
    /// target in addition to ordinary color-attachment usage.
    static let requiredImageUsage: VK.ImageUsageFlags = [
        .colorAttachmentBit,
        .inputAttachmentBit,
        .transferDstBit,
    ]

    /// Owns one semaphore/fence pair until presenter teardown.
    @safe private final class FrameSlot {
        let acquireSemaphore: VkSemaphore
        let completionFence: VkFence
        var inFlight = false

        init(acquireSemaphore: VkSemaphore, completionFence: VkFence) {
            unsafe self.acquireSemaphore = acquireSemaphore
            unsafe self.completionFence = completionFence
        }
    }

    /// Owns one swapchain generation and its per-image synchronization handles.
    @safe private final class Generation {
        let swapchain: VkSwapchainKHR
        let images: [VkImage?]
        let presentSemaphores: [VkSemaphore]
        let presentFences: [VkFence]
        var presentFenceArmed: [Bool]
        /// The time domain the swapchain takes absolute present times in;
        /// nil when it presents each image when ready.
        let presentTimeDomain: PresentTimeDomain?

        init(
            swapchain: VkSwapchainKHR, images: [VkImage?],
            presentSemaphores: [VkSemaphore], presentFences: [VkFence],
            presentTimeDomain: PresentTimeDomain?
        ) {
            unsafe self.swapchain = swapchain
            unsafe self.images = images
            unsafe self.presentSemaphores = presentSemaphores
            unsafe self.presentFences = presentFences
            self.presentTimeDomain = presentTimeDomain
            self.presentFenceArmed = unsafe [Bool](repeating: false, count: images.count)
        }
    }

    /// A swapchain time domain absolute present times are given in.
    private struct PresentTimeDomain {
        let domain: VkTimeDomainKHR
        let id: UInt64
    }

    private struct Acquired {
        let generation: Generation
        let imageIndex: UInt32
        let slotIndex: Int
        var rendererSubmitted: Bool
        var completionEnqueued: Bool
    }

    private let instance: VkInstance
    private let instanceDispatch: VK.InstanceDispatch
    private let physicalDevice: VkPhysicalDevice
    private let queueFamily: UInt32
    private let device: VkDevice
    private let deviceDispatch: VK.DeviceDispatch
    private let queue: VkQueue
    private let presentsAtAbsoluteTime: Bool
    private var nextPresentID: UInt64 = 0

    private var surface: VkSurfaceKHR?
    private var surfaceOwner: VulkanSurface?
    private var activeGeneration: Generation?
    private var retiredGenerations: [Generation] = []
    private var frameSlots: [FrameSlot] = []
    private var nextFrameSlot = 0
    private var acquired: Acquired?

    private var extent = VkExtent2D(width: 0, height: 0)
    private var surfaceFormat = VkSurfaceFormatKHR()
    private var hasAlpha = false
    private var didTeardown = false

    package private(set) var lastStatus: SwapchainStatus = .none
    /// Paces presents: while it is not due, the presenter accepts no frame.
    package var frameClock: (any SwapchainFrameClock)?
    /// The presentation, on `CLOCK_MONOTONIC`, the next frame's content was
    /// rendered for. A swapchain that presents at an absolute time holds the
    /// frame until then, so a frame finished early shows when its animations
    /// meant it to; one that cannot presents it when ready. Each present
    /// takes it.
    package var targetPresentationNanoseconds: UInt64?
    package private(set) var lastExtentWidth: Int32 = 0
    package private(set) var lastExtentHeight: Int32 = 0

    package init?(
        gpu: VulkanRenderGPU, outputID: UInt64 = 1,
        surface: VulkanSurface
    ) {
        self.outputID = outputID
        unsafe self.instance = gpu.instanceHandle
        self.instanceDispatch = gpu.instanceDispatch
        unsafe self.physicalDevice = gpu.physicalDevice
        self.queueFamily = gpu.graphicsFamily
        unsafe self.device = gpu.deviceHandle
        self.deviceDispatch = gpu.deviceDispatch
        unsafe self.queue = gpu.graphicsQueue
        self.presentsAtAbsoluteTime = gpu.presentsAtAbsoluteTime
        guard unsafe surface.instance == gpu.instanceHandle else { return nil }
        unsafe self.surface = surface.handle
        self.surfaceOwner = surface
        guard createFrameSlots(count: 2) else {
            destroyFrameSlots()
            return nil
        }
    }

    isolated deinit { teardown() }

    package func teardown() {
        guard !didTeardown else { return }
        didTeardown = true

        if acquired != nil { discardAcquiredTarget(outputID) }
        waitForFrameSlots()
        if let activeGeneration {
            waitForPresentations(activeGeneration)
            destroyGeneration(activeGeneration)
            self.activeGeneration = nil
        }
        for generation in retiredGenerations {
            waitForPresentations(generation)
            destroyGeneration(generation)
        }
        retiredGenerations.removeAll()
        destroyFrameSlots()
        unsafe surface = nil
        surfaceOwner = nil
    }

    private func createFrameSlots(count: Int) -> Bool {
        guard let createSemaphore = unsafe deviceDispatch.vkCreateSemaphore,
            let createFence = unsafe deviceDispatch.vkCreateFence
        else { return false }
        var semaphoreInfo = unsafe VkSemaphoreCreateInfo()
        unsafe semaphoreInfo.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO
        var fenceInfo = unsafe VkFenceCreateInfo()
        unsafe fenceInfo.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO
        unsafe fenceInfo.flags = VK_FENCE_CREATE_SIGNALED_BIT.rawValue

        for _ in 0..<count {
            var semaphore: VkSemaphore? = nil
            var fence: VkFence? = nil
            guard unsafe createSemaphore(device, &semaphoreInfo, nil, &semaphore) == VK_SUCCESS,
                let semaphore = unsafe semaphore,
                unsafe createFence(device, &fenceInfo, nil, &fence) == VK_SUCCESS,
                let fence = unsafe fence
            else {
                if let semaphore = unsafe semaphore {
                    unsafe deviceDispatch.vkDestroySemaphore?(device, semaphore, nil)
                }
                if let fence = unsafe fence {
                    unsafe deviceDispatch.vkDestroyFence?(device, fence, nil)
                }
                return false
            }
            unsafe frameSlots.append(FrameSlot(acquireSemaphore: semaphore, completionFence: fence))
        }
        return true
    }

    private func destroyFrameSlots() {
        for slot in frameSlots {
            unsafe deviceDispatch.vkDestroySemaphore?(device, slot.acquireSemaphore, nil)
            unsafe deviceDispatch.vkDestroyFence?(device, slot.completionFence, nil)
        }
        frameSlots.removeAll()
    }

    @discardableResult
    package func configure(
        width: Int32, height: Int32, hasAlpha: Bool
    ) -> Bool {
        self.hasAlpha = hasAlpha
        guard unsafe surface != nil else {
            lastStatus = .noSurface
            return false
        }
        return createSwapchain(width: width, height: height)
    }

    private func createSwapchain(width: Int32, height: Int32) -> Bool {
        guard acquired == nil, let surface = unsafe surface,
            let getCaps = unsafe instanceDispatch.vkGetPhysicalDeviceSurfaceCapabilitiesKHR,
            let getFormats = unsafe instanceDispatch.vkGetPhysicalDeviceSurfaceFormatsKHR,
            let getSupport = unsafe instanceDispatch.vkGetPhysicalDeviceSurfaceSupportKHR,
            let createSwapchain = unsafe deviceDispatch.vkCreateSwapchainKHR,
            let getImages = unsafe deviceDispatch.vkGetSwapchainImagesKHR
        else {
            lastStatus = .invalidSurface
            return false
        }

        var supported: VkBool32 = 0
        guard unsafe getSupport(physicalDevice, queueFamily, surface, &supported) == VK_SUCCESS,
            supported != 0
        else {
            lastStatus = .invalidSurface
            return false
        }

        var caps = VkSurfaceCapabilitiesKHR()
        guard unsafe getCaps(physicalDevice, surface, &caps) == VK_SUCCESS else {
            lastStatus = .invalidSurface
            return false
        }
        var formatCount: UInt32 = 0
        guard unsafe getFormats(physicalDevice, surface, &formatCount, nil) == VK_SUCCESS,
            formatCount > 0
        else {
            lastStatus = .invalidSurface
            return false
        }
        var formats = [VkSurfaceFormatKHR](repeating: VkSurfaceFormatKHR(), count: Int(formatCount))
        guard unsafe getFormats(physicalDevice, surface, &formatCount, &formats) == VK_SUCCESS
        else {
            lastStatus = .invalidSurface
            return false
        }
        let newFormat =
            formats.first {
                $0.format == VK_FORMAT_B8G8R8A8_UNORM
                    && $0.colorSpace == VK_COLOR_SPACE_SRGB_NONLINEAR_KHR
            } ?? formats[0]

        let newExtent: VkExtent2D
        if caps.currentExtent.width != UInt32.max {
            newExtent = caps.currentExtent
        } else {
            newExtent = VkExtent2D(
                width: clampU32(
                    UInt32(max(0, width)), caps.minImageExtent.width, caps.maxImageExtent.width),
                height: clampU32(
                    UInt32(max(0, height)), caps.minImageExtent.height, caps.maxImageExtent.height))
        }
        var imageCount = caps.minImageCount + 1
        if caps.maxImageCount > 0 { imageCount = min(imageCount, caps.maxImageCount) }
        let requiredUsage = Self.requiredImageUsage.rawValue
        guard caps.supportedUsageFlags & requiredUsage == requiredUsage else {
            lastStatus = .invalidSurface
            return false
        }

        let wantPremultiplied =
            hasAlpha
            && (caps.supportedCompositeAlpha & VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR.rawValue)
                != 0
        var info = unsafe VkSwapchainCreateInfoKHR()
        unsafe info.sType = VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR
        unsafe info.surface = surface
        unsafe info.minImageCount = imageCount
        unsafe info.imageFormat = newFormat.format
        unsafe info.imageColorSpace = newFormat.colorSpace
        unsafe info.imageExtent = newExtent
        unsafe info.imageArrayLayers = 1
        unsafe info.imageUsage = requiredUsage
        unsafe info.imageSharingMode = VK_SHARING_MODE_EXCLUSIVE
        unsafe info.preTransform = caps.currentTransform
        unsafe info.compositeAlpha =
            wantPremultiplied
            ? VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR : VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR
        unsafe info.presentMode = VK_PRESENT_MODE_FIFO_KHR
        unsafe info.clipped = 1
        unsafe info.oldSwapchain = activeGeneration?.swapchain
        let timed = unsafe presentsAtAbsoluteTime && surfacePresentsAtAbsoluteTime(surface)
        if timed {
            unsafe info.flags |=
                VK_SWAPCHAIN_CREATE_PRESENT_TIMING_BIT_EXT.rawValue
                | VK_SWAPCHAIN_CREATE_PRESENT_ID_2_BIT_KHR.rawValue
        }

        var handle: VkSwapchainKHR? = nil
        guard unsafe createSwapchain(device, &info, nil, &handle) == VK_SUCCESS,
            let handle = unsafe handle
        else {
            lastStatus = .invalidSurface
            return false
        }
        guard
            let generation = unsafe makeGeneration(
                swapchain: handle, getImages: getImages,
                presentTimeDomain: timed ? presentTimeDomain(of: handle) : nil)
        else {
            unsafe deviceDispatch.vkDestroySwapchainKHR?(device, handle, nil)
            lastStatus = .invalidSurface
            return false
        }

        let presentsAtTarget = generation.presentTimeDomain != nil
        if activeGeneration.map({ ($0.presentTimeDomain != nil) != presentsAtTarget }) ?? true {
            NucleusLogger(subsystem: "vulkan-swapchain").info(
                "output \(outputID) presents "
                    + (presentsAtTarget
                        ? "each frame at its target presentation"
                        : presentsAtAbsoluteTime
                            ? "each frame when ready: its surface takes no absolute present time"
                            : "each frame when ready: the device has no present timing"))
        }
        if let old = activeGeneration { retiredGenerations.append(old) }
        activeGeneration = generation
        extent = newExtent
        surfaceFormat = newFormat
        lastExtentWidth = Int32(truncatingIfNeeded: newExtent.width)
        lastExtentHeight = Int32(truncatingIfNeeded: newExtent.height)
        collectRetiredGenerations()
        return true
    }

    /// Whether `surface` presents at an absolute time and numbers presents,
    /// as present timing needs.
    private func surfacePresentsAtAbsoluteTime(_ surface: VkSurfaceKHR) -> Bool {
        guard
            let getCapabilities =
                unsafe instanceDispatch.vkGetPhysicalDeviceSurfaceCapabilities2KHR
        else { return false }
        var surfaceInfo = unsafe VkPhysicalDeviceSurfaceInfo2KHR()
        unsafe surfaceInfo.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SURFACE_INFO_2_KHR
        unsafe surfaceInfo.surface = surface
        var presentId2 = unsafe VkSurfaceCapabilitiesPresentId2KHR()
        unsafe presentId2.sType = VK_STRUCTURE_TYPE_SURFACE_CAPABILITIES_PRESENT_ID_2_KHR
        var timing = unsafe VkPresentTimingSurfaceCapabilitiesEXT()
        unsafe timing.sType = VK_STRUCTURE_TYPE_PRESENT_TIMING_SURFACE_CAPABILITIES_EXT
        var capabilities = unsafe VkSurfaceCapabilities2KHR()
        unsafe capabilities.sType = VK_STRUCTURE_TYPE_SURFACE_CAPABILITIES_2_KHR
        return withUnsafeMutablePointer(to: &presentId2) { id2 in
            withUnsafeMutablePointer(to: &timing) { timingPointer in
                unsafe timingPointer.pointee.pNext = UnsafeMutableRawPointer(id2)
                unsafe capabilities.pNext = UnsafeMutableRawPointer(timingPointer)
                guard
                    unsafe getCapabilities(physicalDevice, &surfaceInfo, &capabilities)
                        == VK_SUCCESS
                else { return false }
                return unsafe timingPointer.pointee.presentTimingSupported != 0
                    && timingPointer.pointee.presentAtAbsoluteTimeSupported != 0
                    && id2.pointee.presentId2Supported != 0
            }
        }
    }

    /// The time domain `swapchain` takes present times in: `CLOCK_MONOTONIC`,
    /// the one frame targets are on, when it offers it, and otherwise its
    /// first-pixel-out stage's or its own clock, which a present calibrates
    /// against the monotonic clock. Nil when it offers none of them.
    private func presentTimeDomain(of swapchain: VkSwapchainKHR) -> PresentTimeDomain? {
        guard let getDomains = unsafe deviceDispatch.vkGetSwapchainTimeDomainPropertiesEXT
        else { return nil }
        var properties = unsafe VkSwapchainTimeDomainPropertiesEXT()
        unsafe properties.sType = VK_STRUCTURE_TYPE_SWAPCHAIN_TIME_DOMAIN_PROPERTIES_EXT
        guard unsafe getDomains(device, swapchain, &properties, nil) == VK_SUCCESS,
            unsafe properties.timeDomainCount > 0
        else { return nil }
        let count = unsafe Int(properties.timeDomainCount)
        var domains = [VkTimeDomainKHR](repeating: VkTimeDomainKHR(rawValue: 0), count: count)
        var ids = [UInt64](repeating: 0, count: count)
        let result = domains.withUnsafeMutableBufferPointer { domainBuffer in
            ids.withUnsafeMutableBufferPointer { idBuffer in
                unsafe properties.pTimeDomains = domainBuffer.baseAddress
                unsafe properties.pTimeDomainIds = idBuffer.baseAddress
                let result = unsafe getDomains(device, swapchain, &properties, nil)
                unsafe properties.pTimeDomains = nil
                unsafe properties.pTimeDomainIds = nil
                return result
            }
        }
        guard result == VK_SUCCESS || result == VK_INCOMPLETE else { return nil }
        let filled = unsafe min(count, Int(properties.timeDomainCount))
        for preferred in [
            VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR, VK_TIME_DOMAIN_PRESENT_STAGE_LOCAL_EXT,
            VK_TIME_DOMAIN_SWAPCHAIN_LOCAL_EXT,
        ] {
            if let index = (0..<filled).first(where: { domains[$0] == preferred }) {
                return PresentTimeDomain(domain: preferred, id: ids[index])
            }
        }
        return nil
    }

    private func makeGeneration(
        swapchain: VkSwapchainKHR, getImages: PFN_vkGetSwapchainImagesKHR,
        presentTimeDomain: PresentTimeDomain?
    ) -> Generation? {
        guard let createSemaphore = unsafe deviceDispatch.vkCreateSemaphore,
            let createFence = unsafe deviceDispatch.vkCreateFence
        else { return nil }
        var count: UInt32 = 0
        guard unsafe getImages(device, swapchain, &count, nil) == VK_SUCCESS, count > 0 else {
            return nil
        }
        var images = unsafe [VkImage?](repeating: nil, count: Int(count))
        guard unsafe getImages(device, swapchain, &count, &images) == VK_SUCCESS else { return nil }

        var semaphoreInfo = unsafe VkSemaphoreCreateInfo()
        unsafe semaphoreInfo.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO
        var fenceInfo = unsafe VkFenceCreateInfo()
        unsafe fenceInfo.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO
        unsafe fenceInfo.flags = VK_FENCE_CREATE_SIGNALED_BIT.rawValue
        var semaphores: [VkSemaphore] = unsafe []
        var fences: [VkFence] = unsafe []
        for unsafe _ in unsafe images {
            var semaphore: VkSemaphore? = nil
            var fence: VkFence? = nil
            guard unsafe createSemaphore(device, &semaphoreInfo, nil, &semaphore) == VK_SUCCESS,
                let semaphore = unsafe semaphore,
                unsafe createFence(device, &fenceInfo, nil, &fence) == VK_SUCCESS,
                let fence = unsafe fence
            else {
                if let semaphore = unsafe semaphore {
                    unsafe deviceDispatch.vkDestroySemaphore?(device, semaphore, nil)
                }
                if let fence = unsafe fence {
                    unsafe deviceDispatch.vkDestroyFence?(device, fence, nil)
                }
                for unsafe value in unsafe semaphores {
                    unsafe deviceDispatch.vkDestroySemaphore?(device, value, nil)
                }
                for unsafe value in unsafe fences {
                    unsafe deviceDispatch.vkDestroyFence?(device, value, nil)
                }
                return nil
            }
            unsafe semaphores.append(semaphore)
            unsafe fences.append(fence)
        }
        return unsafe Generation(
            swapchain: swapchain, images: images,
            presentSemaphores: semaphores, presentFences: fences,
            presentTimeDomain: presentTimeDomain)
    }

    package func presentableOutputIDs() -> [UInt64] {
        unsafe surface != nil && activeGeneration != nil ? [outputID] : []
    }

    package func isReadyToPresent(_ outputID: UInt64) -> Bool {
        guard outputID == self.outputID, acquired == nil, activeGeneration != nil,
            frameClock?.isDue ?? true,
            !frameSlots.isEmpty, let getFenceStatus = unsafe deviceDispatch.vkGetFenceStatus
        else { return false }
        let slot = frameSlots[nextFrameSlot]
        return unsafe !slot.inFlight || getFenceStatus(device, slot.completionFence) == VK_SUCCESS
    }

    package func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? {
        guard outputID == self.outputID, acquired == nil,
            let generation = activeGeneration,
            let acquireNextImage = unsafe deviceDispatch.vkAcquireNextImageKHR,
            isReadyToPresent(outputID)
        else { return nil }
        collectRetiredGenerations()

        let slotIndex = nextFrameSlot
        let slot = frameSlots[slotIndex]
        var imageIndex: UInt32 = 0
        let result = unsafe acquireNextImage(
            device, generation.swapchain, 0, slot.acquireSemaphore, nil, &imageIndex)
        if result == VK_NOT_READY || result == VK_TIMEOUT {
            lastStatus = .none
            return nil
        }
        if result == VK_ERROR_OUT_OF_DATE_KHR {
            _ = createSwapchain(width: lastExtentWidth, height: lastExtentHeight)
            lastStatus = .recreated
            return nil
        }
        guard result == VK_SUCCESS || result == VK_SUBOPTIMAL_KHR,
            unsafe Int(imageIndex) < generation.images.count,
            let image = unsafe generation.images[Int(imageIndex)],
            let resetFences = unsafe deviceDispatch.vkResetFences
        else {
            lastStatus = .acquireFailed
            return nil
        }

        var completionFence: VkFence? = unsafe slot.completionFence
        guard
            withUnsafePointer(
                to: &completionFence,
                {
                    unsafe resetFences(device, 1, $0) == VK_SUCCESS
                })
        else {
            releaseImage(generation: generation, imageIndex: imageIndex)
            lastStatus = .acquireFailed
            return nil
        }
        slot.inFlight = true
        acquired = Acquired(
            generation: generation, imageIndex: imageIndex,
            slotIndex: slotIndex, rendererSubmitted: false, completionEnqueued: false)
        nextFrameSlot = (slotIndex + 1) % frameSlots.count

        return unsafe VulkanFrameTarget(
            image: image, width: lastExtentWidth, height: lastExtentHeight,
            format: surfaceFormat.format, tiling: VK_IMAGE_TILING_OPTIMAL,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: Self.requiredImageUsage,
            queueFamily: queueFamily,
            hasAlpha: hasAlpha, kind: .swapchainColor,
            waitSemaphore: slot.acquireSemaphore,
            signalSemaphore: generation.presentSemaphores[Int(imageIndex)])
    }

    package func didSubmitTarget(_ outputID: UInt64) -> Bool {
        guard outputID == self.outputID, var acquired,
            let submit = unsafe deviceDispatch.vkQueueSubmit
        else { return false }
        let slot = frameSlots[acquired.slotIndex]
        acquired.rendererSubmitted = true
        self.acquired = acquired
        guard unsafe submit(queue, 0, nil, slot.completionFence) == VK_SUCCESS else {
            lastStatus = .renderFailed
            return false
        }
        acquired.completionEnqueued = true
        self.acquired = acquired
        return true
    }

    /// Runs `body` with the head of a present's `pNext` chain: `next`, behind
    /// the frame's target presentation when the swapchain presents at an
    /// absolute time. The target is the refresh the frame was rendered for,
    /// so the swapchain presents at the refresh nearest it rather than
    /// rounding a stamp that falls just past it to the next. Every pointer
    /// lives only for `body`.
    private func withPresentTiming(
        generation: Generation, target: UInt64?, next: UnsafeRawPointer,
        _ body: (UnsafeRawPointer) -> Void
    ) {
        guard let domain = generation.presentTimeDomain, let target,
            let targetTime = unsafe time(of: target, in: domain, swapchain: generation.swapchain)
        else {
            return unsafe body(next)
        }
        nextPresentID &+= 1
        var presentID = nextPresentID
        var timingInfo = unsafe VkPresentTimingInfoEXT()
        unsafe timingInfo.sType = VK_STRUCTURE_TYPE_PRESENT_TIMING_INFO_EXT
        unsafe timingInfo.flags =
            VK_PRESENT_TIMING_INFO_PRESENT_AT_NEAREST_REFRESH_CYCLE_BIT_EXT.rawValue
        unsafe timingInfo.targetTime = targetTime
        unsafe timingInfo.timeDomainId = domain.id
        unsafe timingInfo.targetTimeDomainPresentStage =
            VK_PRESENT_STAGE_IMAGE_FIRST_PIXEL_OUT_BIT_EXT.rawValue
        withUnsafePointer(to: &presentID) { idPointer in
            var ids = unsafe VkPresentId2KHR()
            unsafe ids.sType = VK_STRUCTURE_TYPE_PRESENT_ID_2_KHR
            unsafe ids.pNext = next
            unsafe ids.swapchainCount = 1
            unsafe ids.pPresentIds = idPointer
            withUnsafePointer(to: &ids) { idsPointer in
                withUnsafePointer(to: &timingInfo) { timingPointer in
                    var timings = unsafe VkPresentTimingsInfoEXT()
                    unsafe timings.sType = VK_STRUCTURE_TYPE_PRESENT_TIMINGS_INFO_EXT
                    unsafe timings.pNext = UnsafeRawPointer(idsPointer)
                    unsafe timings.swapchainCount = 1
                    unsafe timings.pTimingInfos = timingPointer
                    withUnsafePointer(to: &timings) { unsafe body(UnsafeRawPointer($0)) }
                }
            }
        }
    }

    /// `monotonicNanoseconds` in `domain`: itself on the monotonic clock,
    /// and otherwise offset by a calibration of `domain` against it taken
    /// now. Nil when the calibration fails.
    private func time(
        of monotonicNanoseconds: UInt64, in domain: PresentTimeDomain, swapchain: VkSwapchainKHR
    ) -> UInt64? {
        guard domain.domain != VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR else {
            return monotonicNanoseconds
        }
        guard let calibrate = unsafe deviceDispatch.vkGetCalibratedTimestampsKHR else { return nil }
        var stage = unsafe VkSwapchainCalibratedTimestampInfoEXT()
        unsafe stage.sType = VK_STRUCTURE_TYPE_SWAPCHAIN_CALIBRATED_TIMESTAMP_INFO_EXT
        unsafe stage.swapchain = swapchain
        unsafe stage.presentStage = VK_PRESENT_STAGE_IMAGE_FIRST_PIXEL_OUT_BIT_EXT.rawValue
        unsafe stage.timeDomainId = domain.id
        var timestamps: [UInt64] = [0, 0]
        var deviation: UInt64 = 0
        let result = withUnsafePointer(to: &stage) { stagePointer in
            var infos = unsafe [VkCalibratedTimestampInfoKHR](
                repeating: VkCalibratedTimestampInfoKHR(), count: 2)
            unsafe infos[0].sType = VK_STRUCTURE_TYPE_CALIBRATED_TIMESTAMP_INFO_KHR
            unsafe infos[0].pNext = UnsafeRawPointer(stagePointer)
            unsafe infos[0].timeDomain = domain.domain
            unsafe infos[1].sType = VK_STRUCTURE_TYPE_CALIBRATED_TIMESTAMP_INFO_KHR
            unsafe infos[1].timeDomain = VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR
            return unsafe calibrate(device, 2, infos, &timestamps, &deviation)
        }
        guard result == VK_SUCCESS else { return nil }
        return monotonicNanoseconds &+ timestamps[0] &- timestamps[1]
    }

    package func present(_ outputID: UInt64) -> Bool {
        guard outputID == self.outputID, let acquired, acquired.completionEnqueued,
            let present = unsafe deviceDispatch.vkQueuePresentKHR
        else {
            lastStatus = .presentFailed
            return false
        }
        self.acquired = nil
        let target = targetPresentationNanoseconds
        targetPresentationNanoseconds = nil

        let generation = acquired.generation
        let index = Int(acquired.imageIndex)
        let presentFence = unsafe generation.presentFences[index]
        if generation.presentFenceArmed[index] {
            // Reacquiring this image guarantees its preceding presentation will
            // complete, but the acquire semaphore may be signaled after the host
            // acquire call returns. Wait here, after CPU recording overlapped that
            // completion, before resetting the presentation-owned fence.
            unsafe waitForFence(presentFence)
            generation.presentFenceArmed[index] = false
        }
        var presentFenceOptional: VkFence? = unsafe presentFence
        guard let resetFences = unsafe deviceDispatch.vkResetFences,
            withUnsafePointer(
                to: &presentFenceOptional,
                {
                    unsafe resetFences(device, 1, $0) == VK_SUCCESS
                })
        else {
            unsafe waitForFence(frameSlots[acquired.slotIndex].completionFence)
            releaseImage(generation: generation, imageIndex: acquired.imageIndex)
            lastStatus = .presentFailed
            return false
        }

        var fenceInfo = unsafe VkSwapchainPresentFenceInfoKHR()
        unsafe fenceInfo.sType = VK_STRUCTURE_TYPE_SWAPCHAIN_PRESENT_FENCE_INFO_KHR
        unsafe fenceInfo.swapchainCount = 1
        var waitSemaphore: VkSemaphore? = unsafe generation.presentSemaphores[index]
        var swapchain: VkSwapchainKHR? = unsafe generation.swapchain
        var imageIndex = acquired.imageIndex
        var result = VK_SUCCESS
        withUnsafePointer(to: &presentFenceOptional) { fencePointer in
            unsafe fenceInfo.pFences = fencePointer
            withUnsafePointer(to: &fenceInfo) { fenceInfoPointer in
                withUnsafePointer(to: &waitSemaphore) { waitPointer in
                    withUnsafePointer(to: &swapchain) { swapchainPointer in
                        withUnsafePointer(to: &imageIndex) { indexPointer in
                            var info = unsafe VkPresentInfoKHR()
                            unsafe info.sType = VK_STRUCTURE_TYPE_PRESENT_INFO_KHR
                            unsafe info.waitSemaphoreCount = 1
                            unsafe info.pWaitSemaphores = waitPointer
                            unsafe info.swapchainCount = 1
                            unsafe info.pSwapchains = swapchainPointer
                            unsafe info.pImageIndices = indexPointer
                            unsafe withPresentTiming(
                                generation: generation, target: target,
                                next: UnsafeRawPointer(fenceInfoPointer)
                            ) { head in
                                unsafe info.pNext = head
                                frameClock?.willPresent(aimingAt: target)
                                result = unsafe present(queue, &info)
                            }
                        }
                    }
                }
            }
        }

        if result == VK_SUCCESS || result == VK_SUBOPTIMAL_KHR {
            generation.presentFenceArmed[index] = true
        } else {
            frameClock?.presentFailed()
        }
        if result == VK_ERROR_OUT_OF_DATE_KHR || result == VK_SUBOPTIMAL_KHR {
            if result == VK_ERROR_OUT_OF_DATE_KHR {
                unsafe waitForFence(frameSlots[acquired.slotIndex].completionFence)
                releaseImage(generation: generation, imageIndex: acquired.imageIndex)
            }
            _ = createSwapchain(width: lastExtentWidth, height: lastExtentHeight)
            lastStatus = .recreated
            return result == VK_SUBOPTIMAL_KHR
        }
        guard result == VK_SUCCESS else {
            unsafe waitForFence(frameSlots[acquired.slotIndex].completionFence)
            releaseImage(generation: generation, imageIndex: acquired.imageIndex)
            lastStatus = .presentFailed
            return false
        }
        lastStatus = .posted
        return true
    }

    package func discardAcquiredTarget(_ outputID: UInt64) {
        guard outputID == self.outputID, let acquired else { return }
        self.acquired = nil
        let slot = frameSlots[acquired.slotIndex]

        if acquired.rendererSubmitted && !acquired.completionEnqueued {
            // The renderer already queued a wait on the acquire semaphore, so it
            // must not be waited a second time. This is an exceptional recovery
            // path for failure to enqueue the fence-only completion marker.
            _ = unsafe deviceDispatch.vkQueueWaitIdle?(queue)
            slot.inFlight = false
        } else if !acquired.completionEnqueued {
            guard let submit = unsafe deviceDispatch.vkQueueSubmit else {
                lastStatus = .renderFailed
                return
            }
            var waitSemaphore: VkSemaphore? = unsafe slot.acquireSemaphore
            var waitStage = VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT.rawValue
            let submitted = withUnsafePointer(to: &waitSemaphore) { waitPointer in
                withUnsafePointer(to: &waitStage) { stagePointer in
                    var info = unsafe VkSubmitInfo()
                    unsafe info.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO
                    unsafe info.waitSemaphoreCount = 1
                    unsafe info.pWaitSemaphores = waitPointer
                    unsafe info.pWaitDstStageMask = stagePointer
                    return unsafe submit(queue, 1, &info, slot.completionFence) == VK_SUCCESS
                }
            }
            guard submitted else {
                lastStatus = .renderFailed
                return
            }
        }
        if slot.inFlight { unsafe waitForFence(slot.completionFence) }
        releaseImage(generation: acquired.generation, imageIndex: acquired.imageIndex)
    }

    package func didPresentFrame() { collectRetiredGenerations() }
    package func pauseSession() {}
    package func resumeSession() {}

    private func releaseImage(generation: Generation, imageIndex: UInt32) {
        guard let release = unsafe deviceDispatch.vkReleaseSwapchainImagesKHR else {
            lastStatus = .renderFailed
            return
        }
        var index = imageIndex
        withUnsafePointer(to: &index) { pointer in
            var info = unsafe VkReleaseSwapchainImagesInfoKHR()
            unsafe info.sType = VK_STRUCTURE_TYPE_RELEASE_SWAPCHAIN_IMAGES_INFO_KHR
            unsafe info.swapchain = generation.swapchain
            unsafe info.imageIndexCount = 1
            unsafe info.pImageIndices = pointer
            if unsafe release(device, &info) != VK_SUCCESS { lastStatus = .renderFailed }
        }
    }

    private func collectRetiredGenerations() {
        guard let getFenceStatus = unsafe deviceDispatch.vkGetFenceStatus else { return }
        var survivors: [Generation] = []
        for generation in retiredGenerations {
            let complete = unsafe generation.presentFences.indices.allSatisfy {
                unsafe !generation.presentFenceArmed[$0]
                    || getFenceStatus(device, generation.presentFences[$0]) == VK_SUCCESS
            }
            if complete { destroyGeneration(generation) } else { survivors.append(generation) }
        }
        retiredGenerations = survivors
    }

    private func destroyGeneration(_ generation: Generation) {
        for unsafe semaphore in unsafe generation.presentSemaphores {
            unsafe deviceDispatch.vkDestroySemaphore?(device, semaphore, nil)
        }
        for unsafe fence in unsafe generation.presentFences {
            unsafe deviceDispatch.vkDestroyFence?(device, fence, nil)
        }
        unsafe deviceDispatch.vkDestroySwapchainKHR?(device, generation.swapchain, nil)
    }

    private func waitForFrameSlots() {
        for slot in frameSlots where slot.inFlight { unsafe waitForFence(slot.completionFence) }
    }

    private func waitForPresentations(_ generation: Generation) {
        for index in unsafe generation.presentFences.indices
        where generation.presentFenceArmed[index] {
            unsafe waitForFence(generation.presentFences[index])
        }
    }

    private func waitForFence(_ fence: VkFence) {
        guard let wait = unsafe deviceDispatch.vkWaitForFences else { return }
        var optional: VkFence? = unsafe fence
        withUnsafePointer(to: &optional) { _ = unsafe wait(device, 1, $0, 1, UInt64.max) }
    }
}

private func clampU32(_ value: UInt32, _ minimum: UInt32, _ maximum: UInt32) -> UInt32 {
    min(max(value, minimum), maximum)
}
#endif
