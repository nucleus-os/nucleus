// The Vulkan render GPU: the device and its graphics queue, the Graphite context
// over them, and every Vulkan resource the render core's client
// surfaces need — imported DMA-BUF images and the acquire semaphores imported
// from their producers' sync_files. Linux (DRM/KMS, Wayland clients) and Android
// render through it.

#if os(Linux) || os(Android)
import NucleusDiagnostics
package import NucleusRenderer
import NucleusSkiaGraphiteBridge
package import Vulkan
import VulkanC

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
/// Main-actor isolation serializes every raw handle and C++ RAII value. Every
/// resource it owns retains the device, and Graphite's context retains it too,
/// so releasing them in any order never reaches a destroyed device.
@MainActor
@safe package final class VulkanRenderGPU: RenderGPU {
    package typealias FrameTarget = VulkanFrameTarget
    package typealias ClientImage = VulkanClientImage

    /// The device, its graphics queue, and the instance it was created on. A
    /// presentation backend that shares this device (the WSI swapchain
    /// presenter, DRM scanout) creates its resources on it and submits and
    /// presents on its queue.
    package let device: VulkanDeviceLifetime
    /// The selected device and its driver, recorded as qualification evidence.
    package let deviceIdentity: VulkanDeviceIdentity
    /// Whether the device presents a swapchain's images at an absolute time
    /// (`VK_EXT_present_timing`), so a frame can wait for the presentation
    /// it was rendered for.
    package let presentsAtAbsoluteTime: Bool
    private let vulkanContract: VkRequirements.Contract
    package private(set) var graphiteContext: nucleus.skia.GraphiteContext
    /// The DMA-BUF formats and modifiers the device imports as sampled client
    /// content.
    package let sampledDmaBufFormats: [DmaBufFormatModifier]
    /// The DMA-BUF formats and modifiers the device imports as render targets:
    /// scanout slots and capture targets.
    package let renderTargetDmaBufFormats: [DmaBufFormatModifier]
    /// The DMA-BUF formats and modifiers this device can copy a frame into,
    /// for a display on another device whose layouts it cannot render in.
    package let copyDestinationDmaBufFormats: [DmaBufFormatModifier]

    // Imported client-surface DMA-BUF images, keyed by client surface id. The texture
    // registry wraps these as sampleable Graphite images but does NOT own the
    // backing `VkImage` — the box keeps it alive while the registry entry lives,
    // released on content swap, surface destroy, or release of the GPU.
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
    #if os(Linux)
    /// The transfers of staged client images into their textures, made with
    /// the first upload.
    private var clientTransfers: ClientTransfers?
    #endif

    /// Where the Graphite context's pipeline cache is kept between runs; nil
    /// keeps none.
    private let pipelineCache: VulkanPipelineCache?

    private init(
        device: VulkanDeviceLifetime, deviceIdentity: VulkanDeviceIdentity,
        presentsAtAbsoluteTime: Bool, pipelineCache: VulkanPipelineCache?,
        context: nucleus.skia.GraphiteContext, vulkanContract: VkRequirements.Contract
    ) {
        self.device = device
        self.deviceIdentity = deviceIdentity
        self.pipelineCache = pipelineCache
        self.presentsAtAbsoluteTime = presentsAtAbsoluteTime
        self.vulkanContract = vulkanContract
        unsafe self.graphiteContext = unsafe context
        self.sampledDmaBufFormats = unsafe queryDmaBufFormats(
            physicalDevice: device.physicalDevice, instanceDispatch: device.instance.dispatch,
            use: .sampled)
        self.renderTargetDmaBufFormats = unsafe queryDmaBufFormats(
            physicalDevice: device.physicalDevice, instanceDispatch: device.instance.dispatch,
            use: .renderTarget)
        self.copyDestinationDmaBufFormats = unsafe queryDmaBufFormats(
            physicalDevice: device.physicalDevice, instanceDispatch: device.instance.dispatch,
            use: .copyDestination)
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
        let instance = bootstrap.instance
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
            guard surface.instance === instance else { return nil }
            unsafe requiredSurface = surface.handle
            unsafe probe = nil
        }
        guard
            let selection = unsafe VulkanDeviceLifetime.selectPhysicalDevice(
                instance: instance, contract: contract,
                requiredPresentationSurface: requiredSurface,
                queueFamilyPresentationSupport: probe
            )
        else { return nil }
        guard
            let device = unsafe VulkanDeviceLifetime.create(
                selection: selection, instance: instance, contract: contract)
        else { return nil }
        let pipelineCachePath = bootstrap.pipelineCache?.path(for: selection.identity)
        let pipelineCacheSource = bootstrap.pipelineCache?.source(for: selection.identity)
        let context = unsafe device.makeGraphiteContext(
            contract: contract, pipelineCachePath: pipelineCachePath,
            pipelineCacheSource: pipelineCacheSource)
        guard unsafe context.isValid() else { return nil }
        NucleusLogger(subsystem: "vulkan-device").info(
            "selected \(selection.identity); pipeline cache "
                + (pipelineCachePath.map { path in
                    "\(path), \(unsafe context.loadedPipelineCacheBytes()) bytes loaded"
                        + (pipelineCacheSource.flatMap { $0 == path ? nil : " from \($0)" } ?? "")
                } ?? "none"))
        return unsafe VulkanRenderGPU(
            device: device, deviceIdentity: selection.identity,
            presentsAtAbsoluteTime: !selection.presentTimingExtensions.isEmpty,
            pipelineCache: bootstrap.pipelineCache,
            context: context, vulkanContract: contract)
    }

    package func recreateGraphiteContext() -> Bool {
        unsafe graphiteContext = unsafe device.makeGraphiteContext(
            contract: vulkanContract, pipelineCachePath: pipelineCache?.path(for: deviceIdentity),
            pipelineCacheSource: pipelineCache?.source(for: deviceIdentity))
        return unsafe graphiteContext.isValid()
    }

    /// Create a platform `VkSurfaceKHR` on this device's instance, over the
    /// native surface `nativeOwner` owns; the surface retains it.
    package func createSurface(
        over nativeOwner: AnyObject, _ factory: VulkanSurfaceFactory
    ) -> VulkanSurface? {
        guard let token = unsafe factory(VulkanInstanceHandle(device.instance.handle))
        else { return nil }
        return unsafe VulkanSurface(
            instance: device.instance, handle: token.vkSurface, nativeOwner: nativeOwner)
    }

    // MARK: - Frame targets and submission

    package func makeSurface(
        for target: VulkanFrameTarget,
        recorder: nucleus.skia.Recorder
    ) -> nucleus.skia.Surface? {
        // A DRM target without its required exportable signal semaphore is
        // invalid; it must never degrade into an ordinary submit.
        if target.kind == .drmScanout || target.kind == .drmScanoutCopySource,
            unsafe target.signalSemaphore == nil
        {
            return nil
        }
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
    /// and the PRESENT_SRC transition). DRM signals an exportable semaphore that
    /// KMS waits on via IN_FENCE_FD; a copy source ends ready for its copy and
    /// signals the semaphore the copy waits on; a client backing store signals the one its
    /// presenter attaches as the buffer's acquire point, when it carries one.
    /// An offscreen target signals nothing.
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
            result = unsafe graphiteContext.submitTransitioningTarget(
                surface, recording, waits.span, signal,
                VK_IMAGE_LAYOUT_PRESENT_SRC_KHR.rawValue, target.queueFamily,
                submissionSerial, true)
        case .drmScanoutCopySource:
            guard let signalSemaphore = unsafe target.signalSemaphore else {
                return nucleus.skia.SubmissionResult()
            }
            let signal = unsafe UInt(bitPattern: UnsafeMutableRawPointer(signalSemaphore))
            result = unsafe graphiteContext.submitTransitioningTarget(
                surface, recording, waits.span, signal,
                VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL.rawValue, target.queueFamily,
                submissionSerial, true)
        case .drmScanout:
            guard let signalSemaphore = unsafe target.signalSemaphore else {
                return nucleus.skia.SubmissionResult()
            }
            let signal = unsafe UInt(bitPattern: UnsafeMutableRawPointer(signalSemaphore))
            result = unsafe graphiteContext.submitWithSemaphores(
                recording, waits.span, signal, submissionSerial, true)
        case .clientBackingStore:
            let signal =
                unsafe target.signalSemaphore.map {
                    unsafe UInt(bitPattern: UnsafeMutableRawPointer($0))
                } ?? 0
            result = unsafe graphiteContext.submitWithSemaphores(
                recording, waits.span, signal, submissionSerial, false)
        case .offscreen:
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
        ClientAcquireSemaphore(device: device, consumingSyncFd: fd)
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
            let imported = unsafe importDmaBufImage(device: device, descriptor: descriptor)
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
            usageFlags: DmaBufImageUse.sampled.usage, queueFamilyIndex: device.graphicsQueueFamily,
            hasAlpha: DrmFourcc.hasAlpha(image.drmFormat))
        var sampling = unsafe ScanoutSurface.descriptor(params)
        // A format without alpha leaves those bits to the client, so the
        // image samples as opaque whatever they hold.
        unsafe sampling.alphaUndefined = !DrmFourcc.hasAlpha(image.drmFormat)
        let wrapped = unsafe recorder.wrapBackendImage(sampling)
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
        #if os(Linux)
        // The surface displays its import now, not a texture uploads filled.
        clientTransfers?.release(clientSurface: clientSurfaceID, at: previousRetirementSerial)
        #endif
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
        return unsafe importDmaBufImage(device: device, descriptor: descriptor) != nil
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
            let imported = unsafe importDmaBufImage(device: device, descriptor: descriptor)
        else { return nil }
        let target = unsafe VulkanFrameTarget(
            image: imported.handle,
            width: Int32(width),
            height: Int32(height),
            format: vulkanFormatForDrm(drmFormat),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: device.graphicsQueueFamily,
            hasAlpha: false,
            kind: .clientBackingStore)
        return unsafe (target, VkOwnedImageBox(consuming: imported))
    }

    /// Drop an acquire semaphore that was never submitted to Vulkan.
    package func discardPendingAcquire(forClientSurface clientSurfaceID: UInt64) {
        pendingClientAcquireSemaphores[clientSurfaceID] = nil
    }

    package func makeClientStaging(byteCount: Int) -> (any ClientStaging)? {
        #if os(Linux)
        ClientStagingBuffer.allocate(device: device, byteCount: byteCount)
        #else
        nil
        #endif
    }

    package func stageClientUpload(
        _ upload: ClientUpload,
        forClientSurface clientSurfaceID: UInt64,
        recorder: nucleus.skia.Recorder,
        retiringPreviousAt previousRetirementSerial: UInt64
    ) -> nucleus.skia.Image? {
        #if os(Linux)
        if clientTransfers == nil { clientTransfers = ClientTransfers(device: device) }
        return unsafe clientTransfers?.stage(
            upload, forClientSurface: clientSurfaceID, recorder: recorder,
            retiringPreviousAt: previousRetirementSerial)
        #else
        return nil
        #endif
    }

    package func submitClientUploads() -> Bool {
        #if os(Linux)
        clientTransfers?.submit() ?? true
        #else
        true
        #endif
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
        #if os(Linux)
        clientTransfers?.release(clientSurface: clientSurfaceID, at: submissionSerial)
        #endif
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
        #if os(Linux)
        clientTransfers?.release(completedThrough: completedSerial)
        #endif
        return releasedIDs.reversed()
    }

    package func releaseAllClientResources() -> [UInt64] {
        #if os(Linux)
        clientTransfers?.releaseAll()
        #endif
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
        _ = unsafe device.dispatch.vkQueueWaitIdle?(device.graphicsQueue)
    }

    /// Waits for the queue before its stored properties release: client
    /// images and acquire semaphores may still be in use by submitted work.
    /// Each of them, and the Graphite context, retains the device, which is
    /// destroyed after the last of them.
    isolated deinit {
        waitForIdle()
    }
}

extension VulkanDeviceLifetime {
    /// Build a Graphite context over the device, which the context retains for
    /// as long as any of its objects lives, with its pipeline cache synced
    /// to `pipelineCachePath` when one is given, after loading
    /// `pipelineCacheSource`. The device-extension pointer and the paths are
    /// needed only for the make call, so the context is created inside
    /// their scopes and its value copied out.
    package func makeGraphiteContext(
        contract: VkRequirements.Contract, pipelineCachePath: String?,
        pipelineCacheSource: String? = nil
    ) -> nucleus.skia.GraphiteContext {
        unsafe withCStringArray(contract.deviceExtensions) { extPtr, extCount in
            var descriptor = unsafe nucleus.skia.VulkanContextDescriptor()
            unsafe descriptor.deviceOwner = Unmanaged.passRetained(self).toOpaque()
            unsafe descriptor.releaseDeviceOwner = { owner in
                guard let owner = unsafe owner else { return }
                unsafe Unmanaged<VulkanDeviceLifetime>.fromOpaque(owner).release()
            }
            unsafe descriptor.instance = UnsafeMutableRawPointer(instance.handle)
            unsafe descriptor.physicalDevice = UnsafeMutableRawPointer(physicalDevice)
            unsafe descriptor.device = UnsafeMutableRawPointer(handle)
            unsafe descriptor.queue = UnsafeMutableRawPointer(graphicsQueue)
            unsafe descriptor.graphicsQueueIndex = graphicsQueueFamily
            unsafe descriptor.maxApiVersion = contract.minimumApiVersion.raw
            unsafe descriptor.deviceExtensions = extPtr
            unsafe descriptor.deviceExtensionCount = extCount
            guard let pipelineCachePath else {
                return unsafe nucleus.skia.makeGraphiteVulkanContext(descriptor)
            }
            return pipelineCachePath.withCString { path in
                unsafe descriptor.pipelineCachePath = path
                guard let pipelineCacheSource else {
                    return unsafe nucleus.skia.makeGraphiteVulkanContext(descriptor)
                }
                return pipelineCacheSource.withCString { source in
                    unsafe descriptor.pipelineCacheSourcePath = source
                    return unsafe nucleus.skia.makeGraphiteVulkanContext(descriptor)
                }
            }
        }
    }
}
#endif
