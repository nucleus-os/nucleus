// The Vulkan render GPU: the instance and device owners, the graphics queue, the
// Graphite context over them, and every Vulkan resource the render core's client
// surfaces need — imported DMA-BUF images and the acquire semaphores imported
// from their producers' sync_files. Linux (DRM/KMS, Wayland clients) and Android
// render through it.

#if os(Linux) || os(Android)
import NucleusDiagnostics
internal import NucleusRenderer
import NucleusSkiaGraphiteBridge
package import Vulkan
package import VulkanC

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#endif

/// A client DMA-BUF committed to a surface. The fds are borrowed from the
/// caller, which keeps them open across the import; the acquire semaphore was
/// imported from the producer's sync_file and is consumed by the first
/// submission that samples the image.
@safe package struct VulkanClientImage {
    var fd: Int32
    var width: UInt32
    var height: UInt32
    var drmFormat: UInt32
    var modifier: UInt64
    var planes: [DmaBufPlane]
    var acquire: ClientAcquireSemaphore?
}

/// The Vulkan device every Linux and Android renderer records on.
///
/// Main-actor isolation serializes every raw handle and C++ RAII value.
/// `teardown()` releases Graphite before the device and instance owners.
@MainActor
@safe package final class VulkanRenderGPU: RenderGPU {
    package typealias FrameTarget = VulkanFrameTarget
    package typealias ClientImage = VulkanClientImage

    // Boxed noncopyable owners stay alive here; their Copyable handles and
    // dispatch tables are copied out for per-frame use.
    private var instanceLifetime: VulkanInstanceLifetime?
    private var deviceBox: DeviceOwner?
    package let instanceHandle: VkInstance
    package let physicalDevice: VkPhysicalDevice
    package let instanceDispatch: VK.InstanceDispatch
    package let deviceHandle: VkDevice
    package let deviceDispatch: VK.DeviceDispatch
    package let graphicsFamily: UInt32
    /// The selected device and its driver, recorded as qualification evidence.
    package let deviceIdentity: VulkanDeviceIdentity
    /// Whether the device presents a swapchain's images at an absolute time
    /// (`VK_EXT_present_timing`), so a frame can wait for the presentation
    /// it was rendered for.
    package let presentsAtAbsoluteTime: Bool
    /// The graphics+present queue (borrowed from the device). A presentation
    /// backend that shares this device (the WSI swapchain presenter) submits and
    /// presents on it.
    package let graphicsQueue: VkQueue
    private let vulkanContract: VkRequirements.Contract
    package private(set) var graphiteContext: nucleus.skia.GraphiteContext
    /// The DMA-BUF formats and modifiers the device imports as sampled client
    /// content.
    package let sampledDmaBufFormats: [DmaBufFormatModifier]
    /// The DMA-BUF formats and modifiers the device imports as render targets:
    /// scanout slots and capture targets.
    package let renderTargetDmaBufFormats: [DmaBufFormatModifier]

    // Imported client-surface DMA-BUF images, keyed by IOSurface id. The texture
    // registry wraps these as sampleable Graphite images but does NOT own the
    // backing `VkImage` — the box keeps it alive while the registry entry lives,
    // released on content swap / surface destroy / shutdown (before the Graphite
    // context, per the GPU-lifetime invariant).
    private var importedSurfaceImages: [UInt64: VkOwnedImageBox] = [:]

    /// One client-surface image whose replacement was recorded but whose GPU work
    /// may still be in flight. The entry owns the `VkOwned<VkImage>` outright, so
    /// the image is destroyed exactly once — when the entry is consumed — instead
    /// of relying on a shared box being released exactly once by convention.
    @safe private struct RetiredSurfaceImage: ~Copyable {
        var serial: UInt64
        var image: VkOwned<VkImage>
        var releaseID: UInt64
    }
    private var retiredSurfaceImages = UniqueArray<RetiredSurfaceImage>()
    private var pendingClientAcquireSemaphores: [UInt64: ClientAcquireSemaphore] = [:]
    private var retiredClientAcquireSemaphores:
        [(serial: UInt64, semaphore: ClientAcquireSemaphore)] = []

    private init(
        instanceLifetime: VulkanInstanceLifetime, device: consuming DeviceOwner,
        queue: VkQueue, physicalDevice: VkPhysicalDevice, graphicsFamily: UInt32,
        deviceIdentity: VulkanDeviceIdentity, presentsAtAbsoluteTime: Bool,
        context: nucleus.skia.GraphiteContext, vulkanContract: VkRequirements.Contract
    ) {
        // Copy the Copyable handles/dispatch out (borrow) before boxing the owners.
        guard let ownedInstanceHandle = unsafe instanceLifetime.owner?.handle,
            let ownedInstanceDispatch = instanceLifetime.owner?.dispatch
        else {
            preconditionFailure("finalized Vulkan bootstrap lost its instance")
        }
        unsafe self.instanceHandle = unsafe ownedInstanceHandle
        unsafe self.physicalDevice = unsafe physicalDevice
        self.instanceDispatch = ownedInstanceDispatch
        unsafe self.deviceHandle = unsafe device.handle
        self.deviceDispatch = device.dispatch
        self.graphicsFamily = graphicsFamily
        self.deviceIdentity = deviceIdentity
        self.presentsAtAbsoluteTime = presentsAtAbsoluteTime
        unsafe self.graphicsQueue = unsafe queue
        self.vulkanContract = vulkanContract
        unsafe self.graphiteContext = unsafe context
        self.sampledDmaBufFormats = unsafe queryDmaBufFormats(
            physicalDevice: physicalDevice, instanceDispatch: ownedInstanceDispatch,
            use: .sampled)
        self.renderTargetDmaBufFormats = unsafe queryDmaBufFormats(
            physicalDevice: physicalDevice, instanceDispatch: ownedInstanceDispatch,
            use: .renderTarget)
        self.instanceLifetime = instanceLifetime
        self.deviceBox = consume device
    }

    /// Select the physical device `bootstrap`'s contract and `qualification`
    /// admit, create its device, and build the Graphite context over it.
    /// Returns nil when the GPU stack is unavailable. The caller finalizes the
    /// bootstrap once the render core accepts the device.
    static func create(
        bootstrap: VulkanBootstrap,
        qualification: VulkanPresentationQualification
    ) -> VulkanRenderGPU? {
        guard !bootstrap.finalized else { return nil }
        let contract = bootstrap.contract
        guard let instanceHandle = unsafe bootstrap.instanceLifetime.owner?.handle,
            let instanceDispatch = bootstrap.instanceLifetime.owner?.dispatch
        else { return nil }
        let requiredSurface: VkSurfaceKHR?
        let probe: ((VkInstance, VkPhysicalDevice, UInt32) -> Bool)?
        switch qualification {
        case .none:
            unsafe requiredSurface = nil
            unsafe probe = nil
        case .platformProbe(let body):
            unsafe requiredSurface = nil
            unsafe probe = { instance, device, family in
                unsafe body(
                    VulkanInstanceHandle(instance), VulkanPhysicalDeviceHandle(device), family)
            }
        case .surface(let surface):
            guard unsafe surface.instance == instanceHandle else { return nil }
            unsafe requiredSurface = surface.handle
            unsafe probe = nil
        }
        guard
            let selection = unsafe DeviceOwner.selectPhysicalDevice(
                instance: instanceHandle, dispatch: instanceDispatch, contract: contract,
                requiredPresentationSurface: requiredSurface,
                queueFamilyPresentationSupport: probe
            )
        else { return nil }
        guard
            let device = unsafe DeviceOwner.create(
                selection: selection, instanceDispatch: instanceDispatch,
                contract: contract
            )
        else { return nil }
        guard let queue = unsafe device.queue(family: selection.graphicsQueueFamily) else {
            return nil
        }
        let context = unsafe makeGraphiteContext(
            instance: instanceHandle, physicalDevice: selection.physicalDevice,
            device: device.handle, queue: queue,
            graphicsFamily: selection.graphicsQueueFamily, contract: contract)
        guard unsafe context.isValid() else { return nil }
        NucleusLogger(subsystem: "vulkan-device").info(
            "selected \(selection.identity)")
        return unsafe VulkanRenderGPU(
            instanceLifetime: bootstrap.instanceLifetime, device: consume device, queue: queue,
            physicalDevice: selection.physicalDevice,
            graphicsFamily: selection.graphicsQueueFamily,
            deviceIdentity: selection.identity,
            presentsAtAbsoluteTime: !selection.presentTimingExtensions.isEmpty,
            context: context, vulkanContract: contract)
    }

    /// Build a Graphite context over borrowed device handles. The
    /// device-extension pointer is needed only for the make call, so the context
    /// is created inside the C-string scope and its value copied out.
    private static func makeGraphiteContext(
        instance: VkInstance, physicalDevice: VkPhysicalDevice, device: VkDevice,
        queue: VkQueue, graphicsFamily: UInt32, contract: VkRequirements.Contract
    ) -> nucleus.skia.GraphiteContext {
        unsafe withCStringArray(contract.deviceExtensions) { extPtr, extCount in
            var descriptor = unsafe nucleus.skia.VulkanContextDescriptor()
            unsafe descriptor.instance = UnsafeMutableRawPointer(instance)
            unsafe descriptor.physicalDevice = UnsafeMutableRawPointer(physicalDevice)
            unsafe descriptor.device = UnsafeMutableRawPointer(device)
            unsafe descriptor.queue = UnsafeMutableRawPointer(queue)
            unsafe descriptor.graphicsQueueIndex = graphicsFamily
            unsafe descriptor.maxApiVersion = contract.minimumApiVersion.raw
            unsafe descriptor.deviceExtensions = extPtr
            unsafe descriptor.deviceExtensionCount = extCount
            return unsafe nucleus.skia.makeGraphiteVulkanContext(descriptor)
        }
    }

    package func recreateGraphiteContext() -> Bool {
        unsafe graphiteContext.reset()
        var replacement = unsafe Self.makeGraphiteContext(
            instance: instanceHandle, physicalDevice: physicalDevice, device: deviceHandle,
            queue: graphicsQueue, graphicsFamily: graphicsFamily, contract: vulkanContract)
        guard unsafe replacement.isValid() else {
            unsafe replacement.reset()
            return false
        }
        unsafe graphiteContext = replacement
        return true
    }

    /// Create a platform `VkSurfaceKHR` on this device's instance.
    package func createSurface(_ factory: VulkanSurfaceFactory) -> VulkanSurface? {
        guard let instanceLifetime,
            let token = unsafe factory(VulkanInstanceHandle(instanceHandle))
        else { return nil }
        return unsafe VulkanSurface(
            lifetime: instanceLifetime, instance: instanceHandle, dispatch: instanceDispatch,
            handle: token.vkSurface)
    }

    // MARK: - Frame targets and submission

    package func makeSurface(
        for target: VulkanFrameTarget,
        recorder: nucleus.skia.Recorder
    ) -> nucleus.skia.Surface? {
        // A DRM target without its required exportable signal semaphore is
        // invalid; it must never degrade into an ordinary submit.
        if target.kind == .drmScanout, unsafe target.signalSemaphore == nil { return nil }
        let params = unsafe ScanoutImageParams(
            image: target.image, memory: nil, allocSize: 0,
            width: target.width, height: target.height, format: target.format,
            tiling: target.tiling, initialLayout: target.initialLayout,
            usageFlags: target.usageFlags, queueFamilyIndex: target.queueFamily,
            hasAlpha: target.hasAlpha)
        let surface = unsafe ScanoutSurface.wrap(recorder: recorder, params: params)
        return unsafe surface.isValid() ? surface : nil
    }

    /// The swapchain path submits for presentation (acquire/present semaphores
    /// and the PRESENT_SRC transition); DRM signals an exportable semaphore that
    /// KMS waits on via IN_FENCE_FD; a client backing store and an offscreen
    /// target signal nothing.
    package func submit(
        _ recording: nucleus.skia.Recording,
        into target: VulkanFrameTarget,
        surface: nucleus.skia.Surface,
        waitingOnClientSurfaces clientSurfaceIDs: [UInt64],
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult {
        var waits = clientAcquireWaits(clientSurfaceIDs)
        let result: nucleus.skia.SubmissionResult
        switch target.kind {
        case .swapchainColor:
            if let wait = unsafe target.waitSemaphore {
                unsafe waits.append(UInt(bitPattern: UnsafeMutableRawPointer(wait)))
            }
            let signal =
                unsafe target.signalSemaphore.map {
                    unsafe UInt(bitPattern: UnsafeMutableRawPointer($0))
                } ?? 0
            result = unsafe graphiteContext.submitForPresent(
                surface, recording, waits.span,
                signal, target.queueFamily, submissionSerial, true)
        case .drmScanout:
            guard let signalSemaphore = unsafe target.signalSemaphore else {
                return nucleus.skia.SubmissionResult()
            }
            let signal = unsafe UInt(bitPattern: UnsafeMutableRawPointer(signalSemaphore))
            result = unsafe graphiteContext.submitWithSemaphores(
                recording, waits.span, signal, submissionSerial, true)
        case .clientBackingStore, .offscreen:
            result = unsafe graphiteContext.submitWithSemaphores(
                recording, waits.span, 0, submissionSerial, false)
        }
        if result.isOk() {
            retireClientAcquires(clientSurfaceIDs, at: submissionSerial)
        }
        return result
    }

    package func submitOffscreen(
        _ recording: nucleus.skia.Recording,
        waitingOnClientSurfaces clientSurfaceIDs: [UInt64],
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult {
        let waits = clientAcquireWaits(clientSurfaceIDs)
        let result = unsafe graphiteContext.submitWithSemaphores(
            recording, waits.span, 0, submissionSerial, false)
        if result.isOk() {
            retireClientAcquires(clientSurfaceIDs, at: submissionSerial)
        }
        return result
    }

    /// The opaque bit patterns of the pending acquire semaphores of
    /// `clientSurfaceIDs`, borrowed for one submission.
    private func clientAcquireWaits(_ clientSurfaceIDs: [UInt64]) -> [UInt] {
        clientSurfaceIDs.compactMap { id in
            guard let acquire = pendingClientAcquireSemaphores[id] else { return nil }
            return unsafe UInt(bitPattern: UnsafeMutableRawPointer(acquire.semaphore))
        }
    }

    /// A submission consumed these acquires; their semaphores stay alive until
    /// it completes.
    private func retireClientAcquires(_ clientSurfaceIDs: [UInt64], at serial: UInt64) {
        for id in clientSurfaceIDs {
            if let semaphore = pendingClientAcquireSemaphores.removeValue(forKey: id) {
                retiredClientAcquireSemaphores.append((serial, semaphore))
            }
        }
    }

    // MARK: - Client surfaces

    package func hasPendingAcquire(forClientSurface clientSurfaceID: UInt64) -> Bool {
        pendingClientAcquireSemaphores[clientSurfaceID] != nil
    }

    /// Import the producer's sync_file as a binary semaphore. The fd is consumed
    /// on every path.
    func importClientAcquire(consumingSyncFd fd: Int32) -> ClientAcquireSemaphore? {
        unsafe ClientAcquireSemaphore(
            device: deviceHandle, dispatch: deviceDispatch, consumingSyncFd: fd)
    }

    package func importClientImage(
        _ image: VulkanClientImage,
        forClientSurface clientSurfaceID: UInt64,
        recorder: nucleus.skia.Recorder,
        retiringPreviousAt previousRetirementSerial: UInt64
    ) -> nucleus.skia.Image? {
        func logFailure(_ stage: String) {
            NucleusLogger(subsystem: "surface-texture").error(
                "failed stage=\(stage) id=\(clientSurfaceID) size=\(image.width)x\(image.height) "
                    + "format=\(image.drmFormat) modifier=\(image.modifier) "
                    + "planes=\(image.planes.count)")
        }
        guard !image.planes.isEmpty else {
            logFailure("missing-planes")
            return nil
        }
        guard
            let descriptor = Self.duplicatedImportDescriptor(
                fd: image.fd, width: image.width, height: image.height,
                drmFormat: image.drmFormat, modifier: image.modifier, planes: image.planes)
        else {
            logFailure("dup-fd")
            return nil
        }
        guard
            let imported = unsafe importDmaBufImage(
                device: deviceHandle, dispatch: deviceDispatch, descriptor: descriptor
            )
        else {
            logFailure("vulkan-import")
            return nil
        }

        let params = unsafe ScanoutImageParams(
            image: imported.handle, memory: nil, allocSize: 0,
            width: Int32(image.width), height: Int32(image.height),
            format: vulkanFormatForDrm(image.drmFormat),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.sampled.usage, queueFamilyIndex: graphicsFamily,
            hasAlpha: true)
        let wrapped = unsafe recorder.wrapBackendImage(ScanoutSurface.descriptor(params))
        // The imported VkImage drops here (VkOwned deinit) when the wrap failed.
        guard unsafe wrapped.isValid() else {
            logFailure("graphite-wrap")
            return nil
        }

        if let old = importedSurfaceImages[clientSurfaceID], let oldImage = unsafe old.take() {
            unsafe retiredSurfaceImages.append(
                RetiredSurfaceImage(
                    serial: previousRetirementSerial,
                    image: oldImage,
                    releaseID: clientSurfaceID))
        }
        importedSurfaceImages[clientSurfaceID] = unsafe VkOwnedImageBox(consuming: imported)
        pendingClientAcquireSemaphores[clientSurfaceID] = image.acquire
        return unsafe wrapped
    }

    /// Probe the complete Vulkan external-memory path without registering client
    /// content. The caller retains its fds; duplicates are consumed by the probe.
    func canImport(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane]
    ) -> Bool {
        guard width > 0, height > 0, !planes.isEmpty,
            sampledDmaBufFormats.contains(
                DmaBufFormatModifier(format: drmFormat, modifier: modifier)),
            let descriptor = Self.duplicatedImportDescriptor(
                fd: fd, width: width, height: height, drmFormat: drmFormat,
                modifier: modifier, planes: planes)
        else { return false }
        return unsafe importDmaBufImage(
            device: deviceHandle,
            dispatch: deviceDispatch,
            descriptor: descriptor) != nil
    }

    /// A sampled-image import descriptor over duplicates of the caller's fds,
    /// one duplicate per distinct source fd. The import consumes the duplicates;
    /// nil means duplication failed and every duplicate made so far is closed.
    private static func duplicatedImportDescriptor(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane], use: DmaBufImageUse = .sampled
    ) -> DmaBufImageDescriptor? {
        var importedFdBySource: [Int32: Int32] = [:]
        var importPlanes: [DmaBufPlane] = []
        importPlanes.reserveCapacity(planes.count)
        for plane in planes {
            let sourceFd = plane.fd >= 0 ? plane.fd : fd
            if importedFdBySource[sourceFd] == nil {
                let imported = dup(sourceFd)
                guard imported >= 0 else {
                    for duplicate in importedFdBySource.values { close(duplicate) }
                    return nil
                }
                importedFdBySource[sourceFd] = imported
            }
            importPlanes.append(
                DmaBufPlane(
                    fd: importedFdBySource[sourceFd] ?? -1,
                    offset: plane.offset,
                    rowPitch: plane.rowPitch))
        }
        guard let importFd = importPlanes.first?.fd, importFd >= 0 else {
            for duplicate in importedFdBySource.values { close(duplicate) }
            return nil
        }
        return DmaBufImageDescriptor(
            fd: importFd, width: width, height: height, drmFormat: drmFormat,
            modifier: modifier, planes: importPlanes, use: use)
    }

    /// Import a client DMA-BUF as a render target for a capture blit, or nil
    /// when its format and modifier are outside the render-target table. The
    /// caller keeps its fds: the client's `wl_buffer` still owns them, so the
    /// import consumes duplicates.
    func importCaptureTarget(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane]
    ) -> (target: VulkanFrameTarget, backing: VkOwnedImageBox)? {
        guard
            renderTargetDmaBufFormats.contains(
                DmaBufFormatModifier(format: drmFormat, modifier: modifier))
        else {
            NucleusLogger(subsystem: "dmabuf-import").error(
                "capture target refused: format=\(drmFormat) modifier=\(modifier) "
                    + "is not a render-target layout on this device")
            return nil
        }
        guard
            let descriptor = Self.duplicatedImportDescriptor(
                fd: fd, width: width, height: height, drmFormat: drmFormat,
                modifier: modifier, planes: planes, use: .renderTarget)
        else { return nil }
        guard
            let imported = unsafe importDmaBufImage(
                device: deviceHandle, dispatch: deviceDispatch, descriptor: descriptor
            )
        else { return nil }
        let target = unsafe VulkanFrameTarget(
            image: imported.handle,
            width: Int32(width),
            height: Int32(height),
            format: vulkanFormatForDrm(drmFormat),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: graphicsFamily,
            hasAlpha: false,
            kind: .clientBackingStore)
        return unsafe (target, VkOwnedImageBox(consuming: imported))
    }

    /// Drop an acquire semaphore that was never submitted to Vulkan.
    func discardPendingAcquire(forClientSurface clientSurfaceID: UInt64) {
        pendingClientAcquireSemaphores[clientSurfaceID] = nil
    }

    package func retireClientImage(
        forClientSurface clientSurfaceID: UInt64,
        at submissionSerial: UInt64
    ) {
        if let old = importedSurfaceImages[clientSurfaceID], let image = unsafe old.take() {
            unsafe retiredSurfaceImages.append(
                RetiredSurfaceImage(
                    serial: submissionSerial,
                    image: image,
                    releaseID: clientSurfaceID))
        }
        importedSurfaceImages[clientSurfaceID] = nil
    }

    package func releaseClientSurface(_ clientSurfaceID: UInt64, at submissionSerial: UInt64) {
        pendingClientAcquireSemaphores[clientSurfaceID] = nil
        retireClientImage(forClientSurface: clientSurfaceID, at: submissionSerial)
    }

    package func releaseResources(completedThrough completedSerial: UInt64) -> [UInt64] {
        // A noncopyable element cannot be filtered in place, so drain from the back
        // — consuming a completed entry runs `VkOwned.deinit` and destroys the image
        // exactly once — then restore the original ascending-serial order for the
        // entries that carry forward. The caller fires release notifications after
        // the drain, in that same ascending order, so a callback can no longer
        // re-enter this list while it is being partitioned.
        var carried = UniqueArray<RetiredSurfaceImage>()
        carried.reserveCapacity(retiredSurfaceImages.count)
        var releasedIDs: [UInt64] = []
        while !retiredSurfaceImages.isEmpty {
            let retired = retiredSurfaceImages.removeLast()
            if ClientResourceRetirement(
                submissionSerial: retired.serial
            ).isComplete(completedSubmissionSerial: completedSerial) {
                releasedIDs.append(retired.releaseID)
                _ = consume retired
            } else {
                carried.append(retired)
            }
        }
        while !carried.isEmpty {
            retiredSurfaceImages.append(carried.removeLast())
        }
        retiredClientAcquireSemaphores.removeAll {
            ClientResourceRetirement(
                submissionSerial: $0.serial
            ).isComplete(completedSubmissionSerial: completedSerial)
        }
        return releasedIDs.reversed()
    }

    package func releaseAllClientResources() -> [UInt64] {
        pendingClientAcquireSemaphores.removeAll()
        retiredClientAcquireSemaphores.removeAll()
        for box in importedSurfaceImages.values { box.release() }
        importedSurfaceImages.removeAll()
        var releasedIDs: [UInt64] = []
        for index in retiredSurfaceImages.indices {
            releasedIDs.append(retiredSurfaceImages[index].releaseID)
        }
        retiredSurfaceImages.removeAll()
        return releasedIDs
    }

    package func waitForIdle() {
        _ = unsafe deviceDispatch.vkQueueWaitIdle?(graphicsQueue)
    }

    /// A GPU released without `teardown()` still releases in dependency
    /// order: client images and semaphores, then Graphite, then the device and
    /// instance its stored properties would otherwise release first.
    isolated deinit {
        _ = releaseAllClientResources()
        teardown()
    }

    /// Drop Graphite first, then the device and instance. Graphite borrows the
    /// Vulkan handles and must never survive `vkDestroyDevice`.
    package func teardown() {
        unsafe graphiteContext.reset()
        deviceBox = nil
        instanceLifetime = nil
    }
}
#endif
