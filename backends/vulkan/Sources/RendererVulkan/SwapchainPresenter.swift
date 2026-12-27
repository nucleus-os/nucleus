package import NucleusGraphics
#if os(Linux) || os(Android) || os(Windows)
package import FrameExecution
import NucleusDiagnostics
import Vulkan
package import VulkanC

/// The per-frame outcome exposed to platform adapters.
package enum SwapchainStatus: Sendable {
    case none, invalidSurface, recreated, acquireFailed, renderFailed, presentFailed,
        posted
}

/// Owner-local qualification ledger. A slot can be reused before its image
/// returns, and the image may return before the slot is polled again.
package final class SwapchainAudit {
    enum Obligation: Hashable { case image, submission, presentation }
    struct Use {
        let audit: SwapchainAudit
        let id: UInt64

        func begin(_ obligation: Obligation) {
            let inserted = audit.live[obligation, default: []].insert(id).inserted
            precondition(inserted, "duplicate swapchain obligation")
        }

        func finish(_ obligation: Obligation) {
            let removed = audit.live[obligation]?.remove(id)
            precondition(removed == id, "unknown or duplicate swapchain retirement")
        }
    }

    // Qualification can defer observing new fences while existing slots
    // drain normally. Destruction always waits for the actual device.
    private var cutoff: UInt64?
    package var holdingSubmissions: Bool {
        get { cutoff != nil }
        set {
            if newValue != holdingSubmissions { cutoff = newValue ? serial : nil }
        }
    }

    fileprivate func withheld(_ use: Use?) -> Bool {
        guard let cutoff, let use else { return false }
        return use.id > cutoff
    }

    package var heldSubmissions: Int {
        guard let cutoff else { return 0 }
        return live[.submission]?.count(where: { $0 > cutoff }) ?? 0
    }

    private var serial: UInt64 = 0
    private(set) var live: [Obligation: Set<UInt64>] = [:]

    package init() {}

    func acquire() -> Use {
        serial += 1
        let use = Use(audit: self, id: serial)
        use.begin(.image)
        return use
    }

    func verifyDrained() {
        precondition(live.values.allSatisfy(\.isEmpty), "unretired swapchain uses: \(live)")
    }
}

/// The Vulkan WSI backend Android and Windows present through. It presents sRGB.
///
/// Synchronization ownership is deliberately split:
/// - two frame slots own acquire semaphores and submission-completion fences;
/// - each swapchain image owns the binary semaphore consumed by presentation and
///   the `VK_KHR_swapchain_maintenance1` presentation-completion fence;
/// - retired swapchain generations stay alive until every armed presentation
///   fence signals. No steady-state queue/device idle operation is used.
///
/// It belongs to the owner of the core it presents for, which serializes every
/// handle access, and it owns all synchronization objects and generations until
/// their completion fences signal.
@safe package final class SwapchainPresenter: PresentationBackend {

    package let outputID: UInt64

    /// Graphite requires input-attachment usage on every Vulkan color render
    /// target in addition to ordinary color-attachment usage.
    static let requiredImageUsage: VK.ImageUsageFlags = [
        .colorAttachmentBit,
        .inputAttachmentBit,
        .transferDstBit,
    ]

    /// Owns one acquire semaphore and completion fence. Releasing it waits
    /// for its submission, then destroys both; each retains the device.
    @safe private final class FrameSlot {
        /// Whoever submits the wait can keep the semaphore on its own, and leave
        /// the slot to the presenter.
        final class Acquire {
            private let owned: VkOwned<VK.Semaphore>
            var semaphore: VkBorrowed<VK.Semaphore> { owned.borrowed }

            init?(_ device: VulkanDeviceLifetime) {
                guard let owned = device.createSemaphore() else { return nil }
                self.owned = owned
            }
        }

        let commands: SwapchainCommands
        let acquire: Acquire
        private let completion: VkOwned<VK.Fence>
        var completionHandle: VK.Fence { completion.handle }
        var completionFence: VkFence { unsafe completion.handle.raw }
        // Only a successful queue operation arms this fence. A rejected
        // discard leaves a signaled acquire semaphore that cannot be reused.
        enum State { case available, submitted, failed }
        var state = State.available
        var submission: SwapchainAudit.Use?
        func submitted(_ use: SwapchainAudit.Use?) {
            state = .submitted
            use?.begin(.submission)
            submission = use
        }

        init?(device: VulkanDeviceLifetime, commands: SwapchainCommands) {
            self.commands = commands
            guard let acquire = Acquire(device),
                let completion = device.createFence(signaled: true)
            else { return nil }
            self.acquire = acquire
            self.completion = completion
        }

        deinit {
            if state == .submitted {
                unsafe waitForFence(completionFence, on: completion.device, commands: commands)
                submission?.finish(.submission)
            }
        }
    }

    /// A swapchain, destroyed once its generation and whatever still uses one
    /// of its images let go of it. It retains the device and the surface it
    /// presents to.
    @safe private final class Swapchain {
        let handle: VkSwapchainKHR
        private let device: VulkanDeviceLifetime
        private let commands: SwapchainCommands
        private let surface: VulkanSurface

        @unsafe init(
            adopting handle: VkSwapchainKHR, on device: VulkanDeviceLifetime,
            commands: SwapchainCommands, surface: VulkanSurface
        ) {
            unsafe self.handle = handle
            self.device = device
            self.commands = commands
            self.surface = surface
        }

        deinit { unsafe commands.vkDestroySwapchainKHR(device.handle, handle, nil) }
    }

    /// Owns one swapchain generation and its per-image synchronization
    /// handles. Releasing it waits for every armed presentation, then destroys
    /// the handles and lets go of the swapchain.
    @safe private final class Generation {
        let device: VulkanDeviceLifetime
        let commands: SwapchainCommands
        private let owner: Swapchain
        var swapchain: VkSwapchainKHR { unsafe owner.handle }
        let images: [SwapchainImage]
        /// The time domain the swapchain takes absolute present times in;
        /// nil when it presents each image when ready.
        let presentTimeDomain: PresentTimeDomain?
        let presentationRotates: Bool

        /// Creates one present semaphore and fence for each image of
        /// `swapchain`. Returns nil when any of them fails.
        init?(
            device: VulkanDeviceLifetime, commands: SwapchainCommands, swapchain: Swapchain,
            extent: VkExtent2D, format: VkFormat, presentTimeDomain: PresentTimeDomain?,
            presentationRotates: Bool
        ) {
            self.commands = commands
            self.device = device
            owner = swapchain
            self.presentTimeDomain = presentTimeDomain
            self.presentationRotates = presentationRotates
            var images: [VkImage?] = unsafe []
            do {
                unsafe images = try VkEnumerate.array(
                    VK.DeviceDispatch.Command.vkGetSwapchainImagesKHR.rawValue
                ) {
                    unsafe commands.vkGetSwapchainImagesKHR(
                        device.handle, swapchain.handle, $0, $1)
                }
            } catch {
                NucleusLogger(subsystem: "vulkan-swapchain").error("\(error)")
                return nil
            }
            guard
                let acquired = unsafe SwapchainImage.acquire(
                    images, of: swapchain, extent: extent, format: format, on: device)
            else { return nil }
            self.images = acquired
        }

        deinit {
            for image in images where image.armed {
                unsafe waitForFence(image.completion.handle.raw, on: device, commands: commands)
                image.retirePresentation()
            }
        }

        /// Whether every armed presentation has completed.
        var presentationsComplete: Bool {
            images.allSatisfy(\.presentationComplete)
        }
    }

    /// A swapchain time domain absolute present times are given in.
    private struct PresentTimeDomain {
        let domain: VkTimeDomainKHR
        let id: UInt64
    }

    private struct Acquired {
        let use: SwapchainAudit.Use?
        let generation: Generation
        let imageIndex: UInt32
        let slotIndex: Int
        var rendererSubmitted: Bool
        var completionEnqueued: Bool
    }

    /// The device every handle is created on; it presents on its queue.
    private let device: VulkanDeviceLifetime
    private let commands: SwapchainCommands
    private let timingCommands: PresentTimingCommands?
    private var presentsAtAbsoluteTime: Bool { timingCommands != nil }
    private var nextPresentID: UInt64 = 0

    private let surface: VulkanSurface
    private var activeGeneration: Generation?
    private var retiredGenerations: [Generation] = []
    private var frameSlots: [FrameSlot] = []
    private var nextFrameSlot = 0
    private var acquired: Acquired?
    private let audit: SwapchainAudit?

    private var extent = VkExtent2D(width: 0, height: 0)
    private var surfaceFormat = VkSurfaceFormatKHR()
    private var hasAlpha = false

    package private(set) var lastStatus: SwapchainStatus = .none
    /// The last nonblocking acquisition found no image available yet.
    package private(set) var acquisitionDeferred = false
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
        surface: VulkanSurface, audit: SwapchainAudit? = nil
    ) {
        self.audit = audit
        self.outputID = outputID
        self.device = gpu.device
        guard let commands = SwapchainCommands(gpu.device.dispatch) else { return nil }
        self.commands = commands
        if gpu.presentsAtAbsoluteTime {
            guard let timing = PresentTimingCommands(gpu.device.dispatch) else { return nil }
            timingCommands = timing
        } else {
            timingCommands = nil
        }
        guard surface.instance === gpu.device.instance else { return nil }
        self.surface = surface
        for _ in 0..<2 {
            guard let slot = FrameSlot(device: gpu.device, commands: commands) else { return nil }
            frameSlots.append(slot)
        }
    }

    /// Releasing the presenter returns an acquired image unpresented, waits
    /// for every frame slot's submission, then releases each swapchain
    /// generation, which waits for its presentations. Every handle retains
    /// the device and every swapchain the surface.
    deinit {
        if acquired != nil { discardAcquiredTarget(outputID) }
        frameSlots.removeAll()
        activeGeneration = nil
        retiredGenerations.removeAll()
        audit?.verifyDrained()
    }

    @discardableResult
    package func configure(
        width: Int32, height: Int32, hasAlpha: Bool
    ) -> Bool {
        self.hasAlpha = hasAlpha
        return createSwapchain(width: width, height: height)
    }

    private func createSwapchain(width: Int32, height: Int32) -> Bool {
        let surface = unsafe self.surface.handle
        guard acquired == nil,
            let getCaps = unsafe device.instance.dispatch.vkGetPhysicalDeviceSurfaceCapabilitiesKHR,
            let getFormats = unsafe device.instance.dispatch.vkGetPhysicalDeviceSurfaceFormatsKHR,
            let getSupport = unsafe device.instance.dispatch.vkGetPhysicalDeviceSurfaceSupportKHR
        else {
            lastStatus = .invalidSurface
            return false
        }

        var supported: VkBool32 = 0
        guard
            unsafe getSupport(
                device.physicalDevice, device.graphicsQueueFamily, surface, &supported)
                == VK_SUCCESS,
            supported != 0
        else {
            lastStatus = .invalidSurface
            return false
        }

        var caps = VkSurfaceCapabilitiesKHR()
        guard unsafe getCaps(device.physicalDevice, surface, &caps) == VK_SUCCESS else {
            lastStatus = .invalidSurface
            return false
        }
        let formats: [VkSurfaceFormatKHR]
        do {
            formats = try unsafe VkEnumerate.array(
                VK.InstanceDispatch.Command.vkGetPhysicalDeviceSurfaceFormatsKHR.rawValue
            ) {
                unsafe getFormats(device.physicalDevice, surface, $0, $1)
            }
        } catch {
            NucleusLogger(subsystem: "vulkan-swapchain").error("\(error)")
            lastStatus = .invalidSurface
            return false
        }
        guard !formats.isEmpty else { lastStatus = .invalidSurface; return false }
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
        var imageCount = caps.minImageCount == .max ? caps.minImageCount : caps.minImageCount + 1
        if caps.maxImageCount > 0 { imageCount = min(imageCount, caps.maxImageCount) }
        let requiredUsage = Self.requiredImageUsage.rawValue
        // Both hosts draw in window coordinates. The presentation engine
        // rotates to the display's native orientation on a rotated surface.
        guard caps.supportedUsageFlags & requiredUsage == requiredUsage,
            caps.supportedTransforms & VK.bits(VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR) != 0
        else {
            lastStatus = .invalidSurface
            return false
        }

        guard let alpha = Self.compositeAlpha(caps.supportedCompositeAlpha, hasAlpha: hasAlpha)
        else {
            lastStatus = .invalidSurface
            return false
        }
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
        unsafe info.preTransform = VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR
        unsafe info.compositeAlpha = alpha
        unsafe info.presentMode = VK_PRESENT_MODE_FIFO_KHR
        unsafe info.clipped = 1
        unsafe info.oldSwapchain = activeGeneration?.swapchain
        let timed = unsafe presentsAtAbsoluteTime && surfacePresentsAtAbsoluteTime(surface)
        if timed {
            unsafe info.flags |=
                VK.bits(VK_SWAPCHAIN_CREATE_PRESENT_TIMING_BIT_EXT)
                | VK.bits(VK_SWAPCHAIN_CREATE_PRESENT_ID_2_BIT_KHR)
        }

        var handle: VkSwapchainKHR? = nil
        guard
            unsafe commands.vkCreateSwapchainKHR(device.handle, &info, nil, &handle) == VK_SUCCESS,
            let handle = unsafe handle
        else {
            lastStatus = .invalidSurface
            return false
        }
        let swapchain = unsafe Swapchain(
            adopting: handle, on: device, commands: commands, surface: self.surface)
        guard
            let generation = unsafe Generation(
                device: device, commands: commands, swapchain: swapchain, extent: newExtent,
                format: newFormat.format,
                presentTimeDomain: timed ? presentTimeDomain(of: handle) : nil,
                presentationRotates: caps.currentTransform != VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR)
        else {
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
                            ? "each frame when ready: no usable absolute presentation clock"
                            : "each frame when ready: the device has no present timing"))
        }
        if activeGeneration == nil || newFormat.format != surfaceFormat.format
            || newFormat.colorSpace != surfaceFormat.colorSpace
        {
            NucleusLogger(subsystem: "vulkan-swapchain").info(
                "output \(outputID) presents \(Self.describe(newFormat))")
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

    private static func describe(_ format: VkSurfaceFormatKHR) -> String {
        let depth =
            switch format.format {
            case VK_FORMAT_B8G8R8A8_UNORM, VK_FORMAT_R8G8B8A8_UNORM: "8-bit"
            default: "format \(format.format.rawValue)"
            }
        let space =
            switch format.colorSpace {
            case VK_COLOR_SPACE_SRGB_NONLINEAR_KHR: "sRGB"
            default: "color space \(format.colorSpace.rawValue)"
            }
        return "\(depth) \(space)"
    }

    /// Whether `surface` presents at an absolute time and numbers presents,
    /// as present timing needs.
    private func surfacePresentsAtAbsoluteTime(_ surface: VkSurfaceKHR) -> Bool {
        guard
            let getCapabilities =
                unsafe device.instance.dispatch.vkGetPhysicalDeviceSurfaceCapabilities2KHR
        else { return false }
        var surfaceInfo = unsafe VkPhysicalDeviceSurfaceInfo2KHR()
        unsafe surfaceInfo.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SURFACE_INFO_2_KHR
        unsafe surfaceInfo.surface = surface
        var presentId2 = unsafe VkSurfaceCapabilitiesPresentId2KHR()
        var timing = unsafe VkPresentTimingSurfaceCapabilitiesEXT()
        var capabilities = unsafe VkSurfaceCapabilities2KHR()
        let result = unsafe VK.withOutput(&capabilities, &timing, &presentId2) {
            unsafe getCapabilities(device.physicalDevice, &surfaceInfo, $0.pointer)
        }
        return unsafe result == VK_SUCCESS && timing.presentTimingSupported != 0
            && timing.presentAtAbsoluteTimeSupported != 0 && presentId2.presentId2Supported != 0
    }

    // Android may leave alpha entirely to the native window. Never ask
    // for opaque composition unless the surface actually advertises it.
    static func compositeAlpha(_ supported: UInt32, hasAlpha: Bool) -> VkCompositeAlphaFlagBitsKHR?
    {
        let opaque = VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR
        let inherit = VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR
        let premultiplied = VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR
        let choices =
            hasAlpha ? [premultiplied, inherit, opaque] : [opaque, inherit, premultiplied]
        return choices.first { supported & VK.bits($0) != 0 }
    }

    /// The time domain `swapchain` takes present times in: `CLOCK_MONOTONIC`,
    /// the one frame targets are on, when it offers it, and otherwise its
    /// first-pixel-out stage's or its own clock, which a present calibrates
    /// against the monotonic clock. Nil when it offers none of them.
    private func presentTimeDomain(of swapchain: VkSwapchainKHR) -> PresentTimeDomain? {
        guard let timingCommands
        else { return nil }
        let pairs: [(domain: VkTimeDomainKHR, id: UInt64)]
        do {
            pairs = try unsafe presentTimeDomains {
                unsafe timingCommands.vkGetSwapchainTimeDomainPropertiesEXT(
                    device.handle, swapchain, $0, nil)
            }
        } catch {
            NucleusLogger(subsystem: "vulkan-swapchain").error("\(error)")
            return nil
        }
        if let direct = pairs.first(where: { $0.domain == VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR }) {
            return PresentTimeDomain(domain: direct.domain, id: direct.id)
        }
        // The swapchain may accept a clock that the physical device
        // cannot calibrate. In that case retain ordinary FIFO presentation.
        let command = VK.InstanceDispatch.Command.vkGetPhysicalDeviceCalibrateableTimeDomainsKHR
        let dispatch = unsafe VK.InstanceDispatch(
            device.instance.handle, commands: [command],
            loader: VK.loadBaseDispatch().vkGetInstanceProcAddr)
        guard let query = unsafe dispatch.vkGetPhysicalDeviceCalibrateableTimeDomainsKHR else {
            return nil
        }
        do {
            let domains: [VkTimeDomainKHR] = try unsafe VkEnumerate.array(command.rawValue) {
                unsafe query(device.physicalDevice, $0, $1)
            }
            guard
                let local = Self.calibratedDomain(offered: pairs.map(\.domain), available: domains),
                let pair = pairs.first(where: { $0.domain == local })
            else { return nil }
            return PresentTimeDomain(domain: local, id: pair.id)
        } catch {
            NucleusLogger(subsystem: "vulkan-swapchain").error("\(error)")
            return nil
        }
    }

    static func calibratedDomain(offered: [VkTimeDomainKHR], available: [VkTimeDomainKHR])
        -> VkTimeDomainKHR?
    {
        guard available.contains(VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR) else { return nil }
        return [VK_TIME_DOMAIN_PRESENT_STAGE_LOCAL_EXT, VK_TIME_DOMAIN_SWAPCHAIN_LOCAL_EXT]
            .first { offered.contains($0) && available.contains($0) }
    }

    package func presentableOutputIDs() -> [UInt64] {
        activeGeneration != nil ? [outputID] : []
    }

    package func isReadyToPresent(_ outputID: UInt64) -> Bool {
        guard outputID == self.outputID, acquired == nil, activeGeneration != nil,
            !frameSlots.isEmpty
        else { return false }
        let slot = frameSlots[nextFrameSlot]
        switch slot.state {
        case .available: return true
        case .failed: return false
        case .submitted:
            if audit?.withheld(slot.submission) == true { return false }
            return unsafe commands.vkGetFenceStatus(device.handle, slot.completionFence)
                == VK_SUCCESS
        }
    }

    /// The swapchain presents sRGB whatever its content's range.
    package func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {}

    /// The format of the swapchain's images.
    package var imageFormat: VkFormat { surfaceFormat.format }
    /// The color space the swapchain's images present in.
    package var imageColorSpace: VkColorSpaceKHR { surfaceFormat.colorSpace }

    package func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? {
        acquisitionDeferred = false
        guard outputID == self.outputID, acquired == nil,
            let generation = activeGeneration,
            isReadyToPresent(outputID)
        else { return nil }
        collectRetiredGenerations()

        let slotIndex = nextFrameSlot
        let slot = frameSlots[slotIndex]
        // isReadyToPresent observed the previous submission fence.
        slot.submission?.finish(.submission)
        slot.submission = nil
        slot.state = .available
        var completionFence: VkFence? = unsafe slot.completionFence
        guard
            withUnsafePointer(
                to: &completionFence,
                {
                    unsafe commands.vkResetFences(device.handle, 1, $0) == VK_SUCCESS
                })
        else {
            lastStatus = .acquireFailed
            return nil
        }

        var imageIndex: UInt32 = 0
        let result = unsafe commands.vkAcquireNextImageKHR(
            device.handle, generation.swapchain, 0, slot.acquire.semaphore.handle.raw, nil,
            &imageIndex)
        switch SwapchainAcquisition(result) {
        case .retry:
            acquisitionDeferred = true
            lastStatus = .none
            return nil
        case .recreate:
            _ = createSwapchain(width: lastExtentWidth, height: lastExtentHeight)
            lastStatus = .recreated
            return nil
        case .failed(let raw):
            NucleusLogger(subsystem: "vulkan-swapchain").error(
                "vkAcquireNextImageKHR failed: \(raw)")
            lastStatus = .acquireFailed
            return nil
        case .acquired: break
        }
        guard Int(imageIndex) < generation.images.count else {
            lastStatus = .acquireFailed
            return nil
        }

        acquired = Acquired(
            use: audit?.acquire(),
            generation: generation, imageIndex: imageIndex,
            slotIndex: slotIndex, rendererSubmitted: false, completionEnqueued: false)
        nextFrameSlot = (slotIndex + 1) % frameSlots.count

        let image = generation.images[Int(imageIndex)]
        var target = VulkanFrameTarget(
            image: image.shared.image, width: image.shared.width, height: image.shared.height,
            format: image.shared.format, tiling: VK_IMAGE_TILING_OPTIMAL,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: Self.requiredImageUsage,
            queueFamily: device.graphicsQueueFamily,
            hasAlpha: hasAlpha, kind: .swapchainColor, measureGPU: true,
            waitSemaphore: slot.acquire.semaphore, signalSemaphore: image.ready.borrowed)
        target.backing = FrameTargetBacking(image.shared, keeping: [slot.acquire, image])
        return target
    }

    package func didSubmitTarget(_ frame: RecordedFrame) -> Bool {
        guard frame.outputID == outputID, var acquired
        else { return false }
        let slot = frameSlots[acquired.slotIndex]
        acquired.rendererSubmitted = true
        self.acquired = acquired
        guard
            unsafe commands.encoding.queueSubmit2(
                device.graphicsQueue, fence: slot.completionHandle) == VK_SUCCESS
        else {
            lastStatus = .renderFailed
            return false
        }
        slot.submitted(acquired.use)
        acquired.completionEnqueued = true
        self.acquired = acquired
        return true
    }

    /// The fence and optional timing arrays describe the same single swapchain.
    private func queuePresent(
        generation: Generation, target: UInt64?, info: inout VkPresentInfoKHR,
        fence: inout VkSwapchainPresentFenceInfoKHR
    ) -> VkResult {
        guard let domain = generation.presentTimeDomain, let target,
            let targetTime = unsafe time(of: target, in: domain, swapchain: generation.swapchain)
        else {
            return unsafe VK.withInput(&info, &fence) {
                unsafe commands.vkQueuePresentKHR(device.graphicsQueue.raw, $0.pointer)
            }
        }
        nextPresentID &+= 1
        var presentID = nextPresentID
        var timingInfo = unsafe VkPresentTimingInfoEXT()
        unsafe timingInfo.sType = VK_STRUCTURE_TYPE_PRESENT_TIMING_INFO_EXT
        unsafe timingInfo.flags =
            VK.bits(VK_PRESENT_TIMING_INFO_PRESENT_AT_NEAREST_REFRESH_CYCLE_BIT_EXT)
        unsafe timingInfo.targetTime = targetTime
        unsafe timingInfo.timeDomainId = domain.id
        unsafe timingInfo.targetTimeDomainPresentStage =
            VK.bits(VK_PRESENT_STAGE_IMAGE_FIRST_PIXEL_OUT_BIT_EXT)
        return withUnsafePointer(to: &presentID) { idPointer in
            var ids = unsafe VkPresentId2KHR()
            unsafe ids.swapchainCount = info.swapchainCount
            unsafe ids.pPresentIds = idPointer
            return withUnsafePointer(to: &timingInfo) { timingPointer in
                var timings = unsafe VkPresentTimingsInfoEXT()
                unsafe timings.swapchainCount = info.swapchainCount
                unsafe timings.pTimingInfos = timingPointer
                return unsafe VK.withInput(&info, &timings, &ids, &fence) {
                    unsafe commands.vkQueuePresentKHR(device.graphicsQueue.raw, $0.pointer)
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
        guard let timingCommands else {
            return nil
        }
        var stage = unsafe VkSwapchainCalibratedTimestampInfoEXT()
        unsafe stage.swapchain = swapchain
        unsafe stage.presentStage = VK.bits(VK_PRESENT_STAGE_IMAGE_FIRST_PIXEL_OUT_BIT_EXT)
        unsafe stage.timeDomainId = domain.id
        var timestamps: [UInt64] = [0, 0]
        var deviation: UInt64 = 0
        var local = unsafe VkCalibratedTimestampInfoKHR()
        unsafe local.timeDomain = domain.domain
        var monotonic = unsafe VkCalibratedTimestampInfoKHR()
        unsafe monotonic.sType = VK_STRUCTURE_TYPE_CALIBRATED_TIMESTAMP_INFO_KHR
        unsafe monotonic.timeDomain = VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR
        let result = unsafe VK.withInput(&local, &stage) { first in
            let infos = unsafe [first.pointer.pointee, monotonic]
            return unsafe timingCommands.vkGetCalibratedTimestampsKHR(
                device.handle, 2, infos, &timestamps, &deviation)
        }
        guard result == VK_SUCCESS else { return nil }
        return monotonicNanoseconds &+ timestamps[0] &- timestamps[1]
    }

    package func present(_ frame: RecordedFrame) -> PresentationAnswer {
        guard frame.outputID == outputID, let acquired, acquired.completionEnqueued
        else {
            lastStatus = .presentFailed
            return .refused
        }
        self.acquired = nil
        let target = targetPresentationNanoseconds
        targetPresentationNanoseconds = nil

        let generation = acquired.generation
        let index = Int(acquired.imageIndex)
        let presentFence = unsafe generation.images[index].completion.handle.raw
        if generation.images[index].armed {
            // Reacquiring this image guarantees its preceding presentation will
            // complete, but the acquire semaphore may be signaled after the host
            // acquire call returns. Wait here, after CPU recording overlapped that
            // completion, before resetting the presentation-owned fence.
            unsafe waitForFence(presentFence, on: device, commands: commands)
            generation.images[index].retirePresentation()
        }
        var presentFenceOptional: VkFence? = unsafe presentFence
        guard
            withUnsafePointer(
                to: &presentFenceOptional,
                {
                    unsafe commands.vkResetFences(device.handle, 1, $0) == VK_SUCCESS
                })
        else {
            unsafe waitForFence(
                frameSlots[acquired.slotIndex].completionFence, on: device, commands: commands)
            releaseImage(acquired)
            lastStatus = .presentFailed
            return .refused
        }

        var fenceInfo = unsafe VkSwapchainPresentFenceInfoKHR()
        unsafe fenceInfo.swapchainCount = 1
        var waitSemaphore: VkSemaphore? = unsafe generation.images[index].ready.handle.raw
        var swapchain: VkSwapchainKHR? = unsafe generation.swapchain
        var imageIndex = acquired.imageIndex
        let result = withUnsafePointer(to: &presentFenceOptional) { fencePointer in
            unsafe fenceInfo.pFences = fencePointer
            return withUnsafePointer(to: &waitSemaphore) { waitPointer in
                withUnsafePointer(to: &swapchain) { swapchainPointer in
                    withUnsafePointer(to: &imageIndex) { indexPointer in
                        var info = unsafe VkPresentInfoKHR()
                        unsafe info.waitSemaphoreCount = 1
                        unsafe info.pWaitSemaphores = waitPointer
                        unsafe info.swapchainCount = fenceInfo.swapchainCount
                        unsafe info.pSwapchains = swapchainPointer
                        unsafe info.pImageIndices = indexPointer
                        return unsafe queuePresent(
                            generation: generation, target: target, info: &info, fence: &fenceInfo)
                    }
                }
            }
        }

        switch SwapchainPresentation(result) {
        case .posted:
            generation.images[index].arm(acquired.use)
        case .suboptimal:
            generation.images[index].arm(acquired.use)
            // The presentation engine rotates our window-space images.
            // Rebuilding with the same transform stays suboptimal forever.
            // Resize and out-of-date notifications still replace the generation.
            if !generation.presentationRotates {
                _ = createSwapchain(width: lastExtentWidth, height: lastExtentHeight)
                lastStatus = .recreated
                return .accepted
            }
        case .outOfDate:
            unsafe waitForFence(
                frameSlots[acquired.slotIndex].completionFence, on: device, commands: commands)
            releaseImage(acquired)
            _ = createSwapchain(width: lastExtentWidth, height: lastExtentHeight)
            lastStatus = .recreated
            return .refused
        case .failed(let raw):
            NucleusLogger(subsystem: "vulkan-swapchain").error("vkQueuePresentKHR failed: \(raw)")
            unsafe waitForFence(
                frameSlots[acquired.slotIndex].completionFence, on: device, commands: commands)
            releaseImage(acquired)
            lastStatus = .presentFailed
            return .refused
        }
        lastStatus = .posted
        return .accepted
    }

    package func discardAcquiredTarget(_ outputID: UInt64) {
        guard outputID == self.outputID, let acquired else { return }
        self.acquired = nil
        let slot = frameSlots[acquired.slotIndex]

        if acquired.rendererSubmitted && !acquired.completionEnqueued {
            // The renderer already queued a wait on the acquire semaphore, so it
            // must not be waited a second time. This is an exceptional recovery
            // path for failure to enqueue the fence-only completion marker.
            let result = unsafe commands.vkQueueWaitIdle(device.graphicsQueue.raw)
            precondition(result == VK_SUCCESS || result == VK_ERROR_DEVICE_LOST)
            if result == VK_ERROR_DEVICE_LOST { slot.state = .failed }
        } else if !acquired.completionEnqueued {
            let waits: [1 of VkSemaphoreSubmitInfo] = unsafe [
                VkSemaphoreSubmitInfo(
                    semaphore: slot.acquire.semaphore.handle, value: 0, stageMask: .allCommandsBit,
                    deviceIndex: 0)
            ]
            let submitted =
                unsafe commands.encoding.queueSubmit2(
                    device.graphicsQueue, waitSemaphoreInfos: waits.span,
                    fence: slot.completionHandle) == VK_SUCCESS
            guard submitted else {
                slot.state = .failed
                releaseImage(acquired)
                lastStatus = .renderFailed
                return
            }
            slot.submitted(acquired.use)
        }
        if slot.state == .submitted {
            unsafe waitForFence(slot.completionFence, on: device, commands: commands)
        }
        releaseImage(acquired)
    }

    package func didPresentFrame() { collectRetiredGenerations() }

    private func releaseImage(_ acquired: Acquired) {
        let generation = acquired.generation
        var index = acquired.imageIndex
        withUnsafePointer(to: &index) { pointer in
            var info = unsafe VkReleaseSwapchainImagesInfoKHR()
            unsafe info.sType = VK_STRUCTURE_TYPE_RELEASE_SWAPCHAIN_IMAGES_INFO_KHR
            unsafe info.swapchain = generation.swapchain
            unsafe info.imageIndexCount = 1
            unsafe info.pImageIndices = pointer
            if unsafe commands.vkReleaseSwapchainImagesKHR(device.handle, &info) != VK_SUCCESS {
                lastStatus = .renderFailed
            } else {
                acquired.use?.finish(.image)
            }
        }
    }

    private func collectRetiredGenerations() {
        retiredGenerations.removeAll { $0.presentationsComplete }
    }
}

/// Blocks until `fence` signals.
private func waitForFence(
    _ fence: VkFence, on device: VulkanDeviceLifetime, commands: SwapchainCommands
) {
    var optional: VkFence? = unsafe fence
    withUnsafePointer(to: &optional) {
        let result = unsafe commands.vkWaitForFences(device.handle, 1, $0, 1, UInt64.max)
        precondition(result == VK_SUCCESS || result == VK_ERROR_DEVICE_LOST)
    }
}

private func clampU32(_ value: UInt32, _ minimum: UInt32, _ maximum: UInt32) -> UInt32 {
    min(max(value, minimum), maximum)
}
#endif
