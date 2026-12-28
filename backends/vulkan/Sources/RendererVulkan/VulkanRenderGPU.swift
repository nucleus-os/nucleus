// The Vulkan render GPU: the device and its graphics queue, the Graphite context
// over them, and every Vulkan resource the render core's client
// surfaces need — imported DMA-BUF images and the acquire semaphores imported
// from their producers' sync_files. Linux (DRM/KMS, Wayland clients) and Android
// render through it.

#if os(Linux) || os(Android) || os(Windows)
import NucleusDiagnostics
#if os(Linux)
package import NucleusRendering
#else
internal import NucleusRendering
#endif
package import Renderer
import SkiaGraphiteBridge
package import Vulkan
import VulkanC

#if os(Linux)
package import DmaBufLayout
import Glibc
import NucleusGraphics

extension VkRequirements.PresentationMode {
    func discoverFormats(_ query: (DmaBufImageUse) -> [DmaBufFormatModifier]) -> (
        sampled: [DmaBufFormatModifier], renderTarget: [DmaBufFormatModifier],
        copyDestination: [DmaBufFormatModifier], copySource: [DmaBufFormatModifier]
    ) {
        guard self == .dmaBuf else { return ([], [], [], []) }
        return (query(.sampled), query(.renderTarget), query(.copyDestination), query(.copySource))
    }
}

/// A client DMA-BUF committed to a surface. The fds are borrowed from the
/// caller, which keeps them open across the import; the acquire semaphore was
/// imported from the producer's sync_file and is consumed by the first
/// submission that samples the image.
@safe package struct VulkanClientImage {
    let allocation: DmaBufImageDescriptor
    var acquire: ClientAcquireSemaphore?
    var owner: AnyObject?
    /// The protocol owner's object for the buffer, whose import the device
    /// keeps between attachments while it lives.
    var identity: AnyObject?
    /// The client the device charges for the import.
    var client: UInt64 = 0
    /// How a YCbCr allocation encodes its colors.
    var encoding = YCbCrEncoding.undeclared
}

/// What the device did to show client DMA-BUFs since it started, each a
/// running total.
package struct ClientImportCounts: Equatable, Sendable {
    /// Allocations imported to show them: an image bound to imported memory.
    package var imports: UInt64 = 0
    /// Attachments that took an import of their allocation instead: the one
    /// an earlier attachment still holds or the one kept idle.
    package var reuses: UInt64 = 0
    /// Allocations imported when created, to learn that they import. The
    /// import stays for the first attachment.
    package var probes: UInt64 = 0
    /// Imports wrapped for the recorder, each once, by its first attachment.
    package var wraps: UInt64 = 0
    /// Allocations imported as capture destinations.
    package var captureImports: UInt64 = 0
    /// Captures that took an idle import of their destination instead.
    package var captureReuses: UInt64 = 0
    /// Descriptors duplicated for imports.
    package var duplicates: UInt64 = 0
    /// Idle imports dropped to keep the idle set bounded.
    package var evictions: UInt64 = 0
}

/// The client imports a device holds now.
package struct ClientImportResidency: Equatable, Sendable {
    /// Imports of attachments shown now or still retiring.
    package var held = 0
    /// Imports idle for a later attachment of their allocation.
    package var idle = 0
}

// Every integration draws on a device and shows images applications drew.
// Only Linux stages uploads and hands an image to scanout.
package typealias VulkanDeviceCapabilities =
    RenderDevice & GraphiteDrawing & GraphiteImageExchange & ClientUploadQueue
    & ScanoutImageExchange
#else
package typealias VulkanDeviceCapabilities =
    RenderDevice & GraphiteDrawing & GraphiteImageExchange
#endif

/// The Vulkan device every Linux and Android renderer records on.
///
/// It belongs to its core's owner, which serializes every raw handle and C++
/// RAII value. Every resource it owns retains the device, and Graphite's
/// context retains it too, so releasing them in any order never reaches a
/// destroyed device.
@safe
package final class VulkanRenderGPU: VulkanDeviceCapabilities {
    package typealias ClientImage = VulkanClientImage
    package typealias FrameTarget = VulkanFrameTarget

    /// The device, its graphics queue, and the instance it was created on. A
    /// presentation backend that shares this device (the WSI swapchain
    /// presenter, DRM scanout) creates its resources on it and submits and
    /// presents on its queue.
    private let waitQueue: PFN_vkQueueWaitIdle
    package let device: VulkanDeviceLifetime
    /// The selected device and its driver, recorded as qualification evidence.
    package let deviceIdentity: VulkanDeviceIdentity
    /// Whether the device presents a swapchain's images at an absolute time
    /// (`VK_EXT_present_timing`), so a frame can wait for the presentation
    /// it was rendered for.
    package let presentsAtAbsoluteTime: Bool
    private let vulkanContract: VkRequirements.Contract
    package private(set) var graphiteContext: nucleus.skia.GraphiteContext
    #if !os(Linux)
    /// Whether the device imports the images applications draw.
    package var showsLentImages: Bool { vulkanContract.showsLentImages }
    let lentImages: LentClientImages
    #else
    /// The DMA-BUF formats and modifiers the device imports as sampled client
    /// content.
    package let sampledDmaBufFormats: [DmaBufFormatModifier]
    /// The DMA-BUF formats and modifiers the device imports as render targets:
    /// scanout slots and capture targets.
    package let renderTargetDmaBufFormats: [DmaBufFormatModifier]
    /// The DMA-BUF formats and modifiers this device can copy a frame into,
    /// for a display on another device whose layouts it cannot render in.
    package let copyDestinationDmaBufFormats: [DmaBufFormatModifier]
    /// The DMA-BUF formats and modifiers this device can copy a client image
    /// from, for a GPU that does not sample its layout.
    package let copySourceDmaBufFormats: [DmaBufFormatModifier]
    /// How the device samples each YCbCr layout in `sampledDmaBufFormats`.
    private let ycbcrSampling: [DmaBufFormatModifier: YCbCrSampling]

    /// A device-local import can outlive one use, but must never hold a
    /// client buffer, its release authority or a previous frame's wait.
    @safe private final class ClientStorage: ClientImport {
        let shared: SharedImage
        weak var buffer: AnyObject?
        let client: UInt64
        /// The buffer's layout, which never changes.
        let layout: DmaBufFormatModifier
        /// How `sampled` decodes a YCbCr buffer. Attachments that declare
        /// another encoding while one holds this import have their own.
        var encoding = YCbCrEncoding.undeclared
        /// The recorder's image of `shared`, wrapped for the first attachment
        /// in a context and sampled by every later one. Graphite tracks the
        /// image's layout and queue family in it, so attachments that share
        /// the import share it too: two would each acquire the image from the
        /// client in one submission. Each submission returns it to the client.
        var sampled: nucleus.skia.Image?

        init(
            _ image: consuming VkOwned<VK.Image>, buffer: AnyObject?, client: UInt64,
            width: UInt32, height: UInt32, layout: DmaBufFormatModifier
        ) {
            // A format without alpha leaves those bits to the client, so the
            // image samples as opaque whatever they hold.
            shared = SharedImage(
                VkOwnedImageBox(consuming: image), width: width, height: height,
                format: vulkanFormatForDrm(layout.format),
                ignoresAlpha: !DrmFourcc.hasAlpha(layout.format))
            self.buffer = buffer
            self.client = client
            self.layout = layout
        }

        /// Whether attachments that declare `encoding` read this import as
        /// the ones that hold it do.
        func shows(_ encoding: YCbCrEncoding) -> Bool {
            !DrmFourcc.isYCbCr(layout.format) || self.encoding == encoding
        }
    }

    /// Only completed imports and successful probes enter the cache.
    private var idleImports = ClientImportCache<ClientStorage>()
    package private(set) var clientImports = ClientImportCounts()

    /// A client allocation imported as a capture destination. It keeps no
    /// pixels of ours between captures: each one overwrites the whole image.
    @safe private final class CaptureStorage: ClientImport {
        /// The import, of a size that a capture must match.
        let shared: SharedImage
        weak var buffer: AnyObject?
        let client: UInt64
        /// The import's layout, which a capture must match too.
        let layout: DmaBufFormatModifier

        init(
            _ image: consuming VkOwned<VK.Image>, buffer: AnyObject, client: UInt64,
            layout: DmaBufFormatModifier, width: UInt32, height: UInt32
        ) {
            shared = SharedImage(
                VkOwnedImageBox(consuming: image), width: width, height: height,
                format: vulkanFormatForDrm(layout.format))
            self.buffer = buffer
            self.client = client
            self.layout = layout
        }
    }

    /// One capture's hold on its destination's import. The copy keeps it
    /// until the GPU finished writing, or until the capture failed without
    /// writing; then the import waits for the buffer's next capture. It is
    /// released on the device's thread, where the copy lets go of it.
    private final class CaptureLease {
        let storage: CaptureStorage
        weak var gpu: VulkanRenderGPU?

        init(_ storage: CaptureStorage, gpu: VulkanRenderGPU) {
            self.storage = storage
            self.gpu = gpu
        }

        deinit { gpu?.keepIdleCaptureTarget(storage) }
    }

    /// Capture destinations idle between captures, apart from sampling
    /// imports: a buffer a client both shows and captures into is imported
    /// once for each use.
    private var idleCaptureTargets = ClientImportCache<CaptureStorage>()

    /// The client imports the device holds now, counted on each call.
    package var clientImportResidency: ClientImportResidency {
        var residency = ClientImportResidency()
        // Attachments of one buffer share its import.
        var counted = Set<ObjectIdentifier>()
        let attached =
            importedSurfaceImages.values.map(\.storage) + retiredSurfaceImages.map(\.image.storage)
        let held = attached.filter { counted.insert(ObjectIdentifier($0)).inserted }
        residency.held = held.count
        residency.idle = idleImports.imports.count + idleCaptureTargets.imports.count
        return residency
    }

    /// One attachment, including the allocation borrowed by its Graphite
    /// image. A direct frame can admit new copies after the client has
    /// replaced the surface. Each such copy extends the retirement serial.
    @safe private final class ImportedImage {
        let storage: ClientStorage
        let owner: AnyObject?
        var acquire: ClientAcquireSemaphore?
        weak var source: ScanoutSource?
        var lastCopy: UInt64 = 0

        init(_ storage: ClientStorage, client: VulkanClientImage) {
            self.storage = storage
            owner = client.owner
            acquire = client.acquire
        }
    }

    private var importedSurfaceImages: [UInt64: ImportedImage] = [:]
    private struct RetiredSurfaceImage {
        var serial: UInt64
        var image: ImportedImage
        var releaseID: UInt64
    }
    private var retiredSurfaceImages: [RetiredSurfaceImage] = []
    // A compositor release and a Vulkan submission completion are distinct
    // lifetime boundaries. Retain only the device resources, not the window.
    private var submittedBackings: [(serial: UInt64, backing: FrameTargetBacking)] = []
    private var retiredClientAcquireSemaphores:
        [(serial: UInt64, semaphore: ClientAcquireSemaphore)] = []
    /// The transfers of staged client images into their textures, made with
    /// the first upload.
    private(set) var clientTransfers: ClientTransfers?
    /// Copies of client images into memory a GPU that does not sample their
    /// layouts reads, each until it completes. A copy keeps what it reads and
    /// writes, and `owner` keeps the client's buffer lent.
    private var carries:
        [(
            copy: DmaBufImageCopy, submission: DmaBufImageCopy.Submission,
            signal: RenderCompletionSemaphore, owner: AnyObject?
        )] = []
    #endif

    /// Where the pipelines of the Graphite context, and of a composer, are kept
    /// between runs; nil keeps none.
    package let pipelineCache: VulkanPipelineCache?

    private init(
        device: VulkanDeviceLifetime, waitQueue: @escaping PFN_vkQueueWaitIdle,
        deviceIdentity: VulkanDeviceIdentity,
        presentsAtAbsoluteTime: Bool, pipelineCache: VulkanPipelineCache?,
        context: nucleus.skia.GraphiteContext, vulkanContract: VkRequirements.Contract
    ) {
        unsafe self.waitQueue = waitQueue
        self.device = device
        self.deviceIdentity = deviceIdentity
        self.pipelineCache = pipelineCache
        self.presentsAtAbsoluteTime = presentsAtAbsoluteTime
        self.vulkanContract = vulkanContract
        unsafe self.graphiteContext = unsafe context
        #if !os(Linux)
        lentImages = LentClientImages(device: device)
        #else
        let formats = vulkanContract.presentation.discoverFormats { use in
            unsafe queryDmaBufFormats(
                physicalDevice: device.physicalDevice, instanceDispatch: device.instance.dispatch,
                use: use)
        }
        sampledDmaBufFormats = formats.sampled
        renderTargetDmaBufFormats = formats.renderTarget
        copyDestinationDmaBufFormats = formats.copyDestination
        copySourceDmaBufFormats = formats.copySource
        ycbcrSampling = unsafe queryYCbCrSampling(
            formats.sampled, physicalDevice: device.physicalDevice,
            instanceDispatch: device.instance.dispatch)
        #endif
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
        let probe: VulkanQueuePresentationProbe?
        switch qualification {
        case .none:
            unsafe requiredSurface = nil
            unsafe probe = nil
        case .platformProbe(let body):
            unsafe requiredSurface = nil
            unsafe probe = body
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
                selection: selection)
        else { return nil }
        let pipelineCachePath = bootstrap.pipelineCache?.path(for: selection.identity)
        let pipelineCacheSource = bootstrap.pipelineCache?.source(for: selection.identity)
        let context = unsafe device.makeGraphiteContext(
            contract: selection.contract, pipelineCachePath: pipelineCachePath,
            pipelineCacheSource: pipelineCacheSource)
        guard unsafe context.isValid() else {
            NucleusLogger(subsystem: "vulkan-device").error(
                "Graphite cannot record on \(selection.identity)")
            return nil
        }
        NucleusLogger(subsystem: "vulkan-device").info(
            "selected \(selection.identity); pipeline cache "
                + (pipelineCachePath.map { path in
                    "\(path), \(unsafe context.loadedPipelineCacheBytes()) bytes loaded"
                        + (pipelineCacheSource.flatMap { $0 == path ? nil : " from \($0)" } ?? "")
                } ?? "none"))
        guard let waitQueue = unsafe device.dispatch.vkQueueWaitIdle else { return nil }
        return unsafe VulkanRenderGPU(
            device: device, waitQueue: waitQueue, deviceIdentity: selection.identity,
            presentsAtAbsoluteTime: selection.contract.presentsAtAbsoluteTime,
            pipelineCache: bootstrap.pipelineCache,
            context: context, vulkanContract: selection.contract)
    }

    package func recreateGraphiteContext() -> Bool {
        #if os(Linux)
        forgetClientWraps()
        #else
        lentImages.forgetWraps()
        #endif
        unsafe graphiteContext = unsafe device.makeGraphiteContext(
            contract: vulkanContract, pipelineCachePath: pipelineCache?.path(for: deviceIdentity),
            pipelineCacheSource: pipelineCache?.source(for: deviceIdentity))
        return unsafe graphiteContext.isValid()
    }

    // MARK: - Frame targets and submission

    package func makeSurface(
        for target: VulkanFrameTarget,
        recorder: nucleus.skia.Recorder
    ) -> nucleus.skia.Surface? {
        guard target.belongs(to: device) else { return nil }
        // A DRM target without its required exportable signal semaphore is
        // invalid; it must never degrade into an ordinary submit.
        if target.kind == .drmScanout || target.kind == .copySource,
            target.signalSemaphore == nil
        {
            return nil
        }
        let params = unsafe ScanoutImageParams(
            image: target.image.handle.raw, memory: nil, allocSize: 0,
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
        guard target.belongs(to: device) else { return nucleus.skia.SubmissionResult() }
        #if os(Linux)
        var waits = clientAcquireWaits(clientSurfaceIDs)
        #else
        var waits = lentImages.waits(for: clientSurfaceIDs)
        #endif
        let result: nucleus.skia.SubmissionResult
        switch target.kind {
        case .swapchainColor:
            if let wait = target.waitSemaphore {
                unsafe waits.append(
                    UInt64(UInt(bitPattern: UnsafeMutableRawPointer(wait.handle.raw))))
            }
            let signal =
                target.signalSemaphore.map {
                    unsafe UInt64(UInt(bitPattern: UnsafeMutableRawPointer($0.handle.raw)))
                } ?? 0
            result = unsafe graphiteContext.submitTransitioningTarget(
                surface, recording, waits.span, signal,
                VK.bits(VK_IMAGE_LAYOUT_PRESENT_SRC_KHR), target.queueFamily,
                submissionSerial, target.measureGPU)
        case .copySource:
            guard let signalSemaphore = target.signalSemaphore else {
                return nucleus.skia.SubmissionResult()
            }
            let signal = unsafe UInt64(
                UInt(bitPattern: UnsafeMutableRawPointer(signalSemaphore.handle.raw)))
            result = unsafe graphiteContext.submitTransitioningTarget(
                surface, recording, waits.span, signal,
                VK.bits(VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL), target.queueFamily,
                submissionSerial, target.measureGPU)
        case .drmScanout:
            guard let signalSemaphore = target.signalSemaphore else {
                return nucleus.skia.SubmissionResult()
            }
            let signal = unsafe UInt64(
                UInt(bitPattern: UnsafeMutableRawPointer(signalSemaphore.handle.raw)))
            // The next reservation rewraps this image with the same layout.
            result = unsafe graphiteContext.submitTransitioningTarget(
                surface, recording, waits.span, signal,
                VK.bits(VK_IMAGE_LAYOUT_GENERAL), target.queueFamily, submissionSerial,
                target.measureGPU)
        case .clientBackingStore:
            let signal =
                target.signalSemaphore.map {
                    unsafe UInt64(UInt(bitPattern: UnsafeMutableRawPointer($0.handle.raw)))
                } ?? 0
            #if os(Linux)
            // The compositor can sample or scan out the exclusive DMA-BUF.
            // Release ownership before signaling the exported sync file.
            // A reuse that keeps the pixels acquires it back from there.
            if let backing = target.backing {
                result = unsafe graphiteContext.submitTransitioningTarget(
                    surface, recording, waits.span, signal,
                    VK.bits(VK_IMAGE_LAYOUT_GENERAL), VK_QUEUE_FAMILY_FOREIGN_EXT,
                    submissionSerial, target.measureGPU)
                if result.isOk() { submittedBackings.append((submissionSerial, backing)) }
                break
            }
            #endif
            result = unsafe graphiteContext.submitWithSemaphores(
                recording, waits.span, signal, submissionSerial, target.measureGPU)
        case .offscreen:
            result = unsafe graphiteContext.submitWithSemaphores(
                recording, waits.span, 0, submissionSerial, target.measureGPU)
        }
        if result.isOk() {
            #if os(Linux)
            retireClientAcquires(clientSurfaceIDs, at: submissionSerial)
            #else
            lentImages.didSubmit(clientSurfaceIDs, at: submissionSerial)
            #endif
        }
        return result
    }

    package func submitOffscreen(
        _ recording: nucleus.skia.Recording,
        waitingOnClientSurfaces clientSurfaceIDs: [UInt64],
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult {
        #if os(Linux)
        let waits = clientAcquireWaits(clientSurfaceIDs)
        #else
        let waits = lentImages.waits(for: clientSurfaceIDs)
        #endif
        let result = unsafe graphiteContext.submitWithSemaphores(
            recording, waits.span, 0, submissionSerial, false)
        if result.isOk() {
            #if os(Linux)
            retireClientAcquires(clientSurfaceIDs, at: submissionSerial)
            #else
            lentImages.didSubmit(clientSurfaceIDs, at: submissionSerial)
            #endif
        }
        return result
    }

    #if os(Linux)
    package static var handsOverCopies: Bool { true }
    #else
    package static var handsOverCopies: Bool { false }
    #endif

    /// The client reads the DMA-BUF on a queue, or a device, of its own. A
    /// capture that keeps the pixels acquires it back from there.
    package func handOver(
        _ copy: nucleus.skia.Surface, recording: nucleus.skia.Recording,
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult {
        unsafe graphiteContext.submitTransitioningTarget(
            copy, recording, [UInt64]().span, 0, VK.bits(VK_IMAGE_LAYOUT_GENERAL),
            VK_QUEUE_FAMILY_FOREIGN_EXT, submissionSerial, false)
    }

    #if os(Linux)
    /// The opaque bit patterns of the pending acquire semaphores of
    /// `clientSurfaceIDs`, borrowed for one submission.
    private func clientAcquireWaits(_ clientSurfaceIDs: [UInt64]) -> [UInt64] {
        clientSurfaceIDs.compactMap { id in
            guard let acquire = importedSurfaceImages[id]?.acquire else { return nil }
            return unsafe UInt64(UInt(bitPattern: UnsafeMutableRawPointer(acquire.semaphore.raw)))
        }
    }

    /// A submission consumed these acquires; their semaphores stay alive until
    /// it completes.
    private func retireClientAcquires(_ clientSurfaceIDs: [UInt64], at serial: UInt64) {
        for id in clientSurfaceIDs {
            if let backing = importedSurfaceImages[id], let semaphore = backing.acquire {
                backing.acquire = nil
                retiredClientAcquireSemaphores.append((serial, semaphore))
            }
        }
    }

    // MARK: - For a composer

    /// What `clientSurfaceID` shows, for a composer to sample; nil when it
    /// shows nothing.
    package func composerClient(_ clientSurfaceID: UInt64) -> ComposerClient? {
        guard let storage = importedSurfaceImages[clientSurfaceID]?.storage else {
            return clientTransfers?.image(of: clientSurfaceID).map { .filled($0) }
        }
        return .lent(storage.shared, conversion(of: storage))
    }

    /// The buffer behind `source`, which its surface may show no more, and the
    /// semaphore that the next submission to sample it waits for; nil when this
    /// device did not make `source`.
    package func composerClient(
        _ source: ScanoutSource
    ) -> (client: ComposerClient, acquire: (semaphore: VK.Semaphore, owner: AnyObject)?)? {
        guard let image = source.attachment as? ImportedImage else { return nil }
        return (
            .lent(image.storage.shared, conversion(of: image.storage)),
            image.acquire.map { ($0.semaphore, $0) }
        )
    }

    /// A composer's submission of `serial` sampled the buffer behind `source`,
    /// and waited for its semaphore.
    package func composerDidSample(_ source: ScanoutSource, at serial: UInt64) {
        guard let image = source.attachment as? ImportedImage else { return }
        didSample(image, at: serial)
    }

    private func didSample(_ image: ImportedImage, at serial: UInt64) {
        image.lastCopy = serial
        if let acquire = image.acquire {
            image.acquire = nil
            retiredClientAcquireSemaphores.append((serial, acquire))
        }
    }

    /// How `storage` makes RGB of luma and chroma; nil when it holds RGB.
    private func conversion(of storage: ClientStorage) -> VulkanYCbCrConversion? {
        ycbcrSampling[storage.layout]?.conversion(
            of: storage.shared.format, holding: storage.encoding)
    }

    /// The semaphore that the next submission to sample `clientSurfaceID` waits
    /// for, and what keeps it.
    package func composerAcquire(
        _ clientSurfaceID: UInt64
    ) -> (semaphore: VK.Semaphore, owner: AnyObject)? {
        importedSurfaceImages[clientSurfaceID]?.acquire.map { ($0.semaphore, $0) }
    }

    /// A composer's submission of `serial` waited for those semaphores of
    /// `clientSurfaceIDs`.
    package func composerDidAcquire(_ clientSurfaceIDs: [UInt64], at serial: UInt64) {
        retireClientAcquires(clientSurfaceIDs, at: serial)
    }

    // MARK: - Client surfaces

    package func hasPendingAcquire(forClientSurface clientSurfaceID: UInt64) -> Bool {
        importedSurfaceImages[clientSurfaceID]?.acquire != nil
    }

    /// Import the producer's sync_file as a binary semaphore. The fd is consumed
    /// on every path.
    func importClientAcquire(consumingSyncFd fd: Int32) -> ClientAcquireSemaphore? {
        ClientAcquireSemaphore(device: device, consumingSyncFd: fd)
    }

    /// The import for `commit`: the one an earlier attachment of its buffer
    /// still holds, the one kept idle for it, or a new one.
    private func storage(for commit: VulkanClientImage) -> ClientStorage? {
        if let identity = commit.identity,
            let kept = heldStorage(of: identity, in: commit.encoding)
                ?? idleImports.take(identity)
        {
            clientImports.reuses &+= 1
            decode(kept, as: commit.encoding)
            return kept
        }
        let image = commit.allocation
        clientImports.imports &+= 1
        let imported = importStorage(
            fd: image.fd, width: image.width, height: image.height, drmFormat: image.drmFormat,
            modifier: image.modifier, planes: image.planes, buffer: commit.identity,
            client: commit.client)
        if let imported { decode(imported, as: commit.encoding) }
        return imported
    }

    /// Have `storage` sample as `encoding` says. Nothing but attachments that
    /// already do holds it.
    private func decode(_ storage: ClientStorage, as encoding: YCbCrEncoding) {
        guard !storage.shows(encoding) else { return }
        storage.encoding = encoding
        unsafe storage.sampled = nil
    }

    /// Import a client allocation for sampling. The caller keeps its fds.
    private func importStorage(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane], buffer: AnyObject?, client: UInt64
    ) -> ClientStorage? {
        let layout = DmaBufFormatModifier(format: drmFormat, modifier: modifier)
        if DrmFourcc.isYCbCr(drmFormat), ycbcrSampling[layout]?.bindsPlanesSeparately != true,
            Set(planes.map { $0.fd >= 0 ? $0.fd : fd }).count > 1
        {
            NucleusLogger(subsystem: "dmabuf-import").error(
                "format=\(drmFormat) modifier=\(modifier) binds planes of one buffer only")
            return nil
        }
        guard
            let descriptor = duplicatedImportDescriptor(
                fd: fd, width: width, height: height, drmFormat: drmFormat,
                modifier: modifier, planes: planes)
        else { return nil }
        guard let imported = importDmaBufImage(device: device, descriptor: descriptor)
        else { return nil }
        return ClientStorage(
            imported, buffer: buffer, client: client, width: width, height: height,
            layout: layout)
    }

    /// The import an attachment shown or still retiring holds for `buffer`
    /// and samples as `encoding` says.
    private func heldStorage(of buffer: AnyObject, in encoding: YCbCrEncoding) -> ClientStorage? {
        func matches(_ storage: ClientStorage) -> Bool {
            storage.buffer === buffer && storage.shows(encoding)
        }
        return importedSurfaceImages.values.first { matches($0.storage) }?.storage
            ?? retiredSurfaceImages.first { matches($0.image.storage) }?.image.storage
    }

    /// Whether an attachment shown or still retiring holds `storage`.
    private func holds(_ storage: ClientStorage) -> Bool {
        importedSurfaceImages.values.contains { $0.storage === storage }
            || retiredSurfaceImages.contains { $0.image.storage === storage }
    }

    /// Keep `storage` for its buffer's next attachment.
    private func keepIdle(_ storage: ClientStorage) {
        clientImports.evictions &+= UInt64(idleImports.keep(storage))
    }

    /// Close the imports the device keeps for `buffer`, which its client
    /// destroyed. Attachments still reading it and captures still writing it
    /// keep theirs until they retire.
    package func releaseClientImports(of buffer: AnyObject) {
        idleImports.release(buffer)
        idleCaptureTargets.release(buffer)
    }

    package func importClientImage(
        _ commit: VulkanClientImage,
        forClientSurface clientSurfaceID: UInt64,
        recorder: nucleus.skia.Recorder,
        retiringPreviousAt previousRetirementSerial: UInt64
    ) -> nucleus.skia.Image? {
        let image = commit.allocation
        func logFailure(_ stage: String) {
            NucleusLogger(subsystem: "surface-texture").error(
                "failed stage=\(stage) id=\(clientSurfaceID) size=\(image.width)x\(image.height) "
                    + "format=\(image.drmFormat) modifier=\(image.modifier) "
                    + "planes=\(image.planes.count)")
        }
        guard let storage = storage(for: commit) else {
            logFailure("vulkan-import")
            return nil
        }
        guard let wrapped = unsafe sampledImage(of: storage, recorder: recorder) else {
            logFailure("graphite-wrap")
            return nil
        }

        retireClientImage(forClientSurface: clientSurfaceID, at: previousRetirementSerial)
        importedSurfaceImages[clientSurfaceID] = ImportedImage(storage, client: commit)
        // The surface displays its import now, not a texture uploads filled.
        clientTransfers?.release(clientSurface: clientSurfaceID, at: previousRetirementSerial)
        return unsafe wrapped
    }

    /// The recorder's image of `storage`, wrapped once per context by the
    /// first attachment that samples it: a buffer object's allocation never
    /// changes. The client lends its pixels for each submission that samples
    /// them: the recording acquires the image from the foreign queue family
    /// and its submission returns it in GENERAL, the layout the client's
    /// writer released it in, so the image keeps no layout of ours between
    /// attachments or contexts. Nil when the wrap failed.
    private func sampledImage(
        of storage: ClientStorage, recorder: nucleus.skia.Recorder
    ) -> nucleus.skia.Image? {
        if let sampled = unsafe storage.sampled { return unsafe sampled }
        let params = unsafe ScanoutImageParams(
            image: storage.shared.image.handle.raw, memory: nil, allocSize: 0,
            width: storage.shared.width, height: storage.shared.height,
            format: storage.shared.format,
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_GENERAL,
            usageFlags: DmaBufImageUse.sampled.usage, queueFamilyIndex: VK_QUEUE_FAMILY_FOREIGN_EXT,
            hasAlpha: DrmFourcc.hasAlpha(storage.layout.format))
        var sampling = unsafe ScanoutSurface.descriptor(params)
        if let conversion = conversion(of: storage),
            let features = ycbcrSampling[storage.layout]?.features
        {
            // The conversion yields an alpha of one.
            unsafe sampling.ycbcrModel = VK.bits(conversion.model)
            unsafe sampling.ycbcrRange = VK.bits(conversion.range)
            unsafe sampling.xChromaOffset = VK.bits(conversion.chromaX)
            unsafe sampling.yChromaOffset = VK.bits(conversion.chromaY)
            unsafe sampling.chromaFilter = VK.bits(conversion.chromaFilter)
            unsafe sampling.formatFeatures = features
        } else {
            unsafe sampling.alphaUndefined = storage.shared.ignoresAlpha
        }
        let wrapped = unsafe recorder.wrapBackendImage(sampling)
        clientImports.wraps &+= 1
        guard unsafe wrapped.isValid() else { return nil }
        unsafe storage.sampled = unsafe wrapped
        return unsafe wrapped
    }

    /// Probe the complete Vulkan external-memory path without registering client
    /// content. The caller retains its fds; duplicates are consumed by the probe.
    /// A successful import of `buffer` stays for its first attachment.
    func canImport(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane], buffer: AnyObject?, client: UInt64
    ) -> Bool {
        guard width > 0, height > 0, !planes.isEmpty,
            sampledDmaBufFormats.contains(
                DmaBufFormatModifier(format: drmFormat, modifier: modifier))
        else { return false }
        clientImports.probes &+= 1
        guard
            let storage = importStorage(
                fd: fd, width: width, height: height, drmFormat: drmFormat, modifier: modifier,
                planes: planes, buffer: buffer, client: client)
        else { return false }
        keepIdle(storage)
        return true
    }

    /// A sampled-image import descriptor over duplicates of the caller's fds,
    /// one duplicate per distinct source fd. The import consumes the duplicates;
    /// nil means duplication failed and every duplicate made so far is closed.
    private func duplicatedImportDescriptor(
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
                clientImports.duplicates &+= 1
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

    /// Copy a single-plane client buffer's image into linear host memory every
    /// device imports, for a GPU that does not sample the buffer's layout,
    /// once `acquireFence` signals; -1 when the client synchronizes
    /// implicitly. The copy consumes the fence on every path and keeps
    /// `owner` until it completes. Returns the memory and a sync_file that
    /// signals once the copy completed, which the caller owns, or nil when the
    /// device cannot copy from the buffer's layout or into linear memory of
    /// its format. The caller keeps its fds.
    package func carryClientImage(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane], acquireFence: Int32, retaining owner: AnyObject?
    ) -> (image: ExportedDmaBufImage, ready: Int32)? {
        guard planes.count == 1,
            copySourceDmaBufFormats.contains(
                DmaBufFormatModifier(format: drmFormat, modifier: modifier)),
            let descriptor = duplicatedImportDescriptor(
                fd: fd, width: width, height: height, drmFormat: drmFormat, modifier: modifier,
                planes: planes, use: .copySource),
            let source = importDmaBufImage(device: device, descriptor: descriptor),
            let destination = ExportedDmaBufImage.allocate(
                device: device, width: width, height: height, drmFormat: drmFormat,
                modifiers: [0]),
            let copy = DmaBufImageCopy(device: device),
            let signal = RenderCompletionSemaphore(device: device)
        else {
            if acquireFence >= 0 { close(acquireFence) }
            return nil
        }
        guard
            let submission = copy.submit(
                .client(VkOwnedImageBox(consuming: source), acquireFence: acquireFence),
                into: destination.image, width: width, height: height, signal: signal)
        else { return nil }
        carries.append((copy, submission, signal, owner))
        guard let ready = signal.exportSyncFile() else { return nil }
        return (destination.exported, ready)
    }

    /// Import a client DMA-BUF as a render target for a capture blit, or nil
    /// when its format and modifier are outside the render-target table. The
    /// caller keeps its fds: the client's `wl_buffer` still owns them, so the
    /// import consumes duplicates. The import of `buffer`, charged to
    /// `client`, stays for the buffer's next capture once `backing`, which
    /// the copy holds, is released.
    func importCaptureTarget(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane], buffer: AnyObject, client: UInt64, holdingFrame: Bool
    ) -> (target: VulkanFrameTarget, backing: AnyObject)? {
        let layout = DmaBufFormatModifier(format: drmFormat, modifier: modifier)
        guard renderTargetDmaBufFormats.contains(layout) else {
            NucleusLogger(subsystem: "dmabuf-import").error(
                "capture target refused: format=\(drmFormat) modifier=\(modifier) "
                    + "is not a render-target layout on this device")
            return nil
        }
        let storage: CaptureStorage
        if let kept = idleCaptureTargets.take(buffer), kept.layout == layout,
            kept.shared.width == Int32(width), kept.shared.height == Int32(height)
        {
            clientImports.captureReuses &+= 1
            storage = kept
        } else {
            guard
                let descriptor = duplicatedImportDescriptor(
                    fd: fd, width: width, height: height, drmFormat: drmFormat,
                    modifier: modifier, planes: planes, use: .renderTarget)
            else { return nil }
            guard
                let imported = importDmaBufImage(device: device, descriptor: descriptor)
            else { return nil }
            clientImports.captureImports &+= 1
            storage = CaptureStorage(
                imported, buffer: buffer, client: client, layout: layout,
                width: width, height: height)
        }
        // A capture that overwrites the whole image starts from UNDEFINED and
        // needs nothing back from the client's last read.
        var target = VulkanFrameTarget(
            image: storage.shared.image,
            width: Int32(width),
            height: Int32(height),
            format: storage.shared.format,
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: holdingFrame ? VK_IMAGE_LAYOUT_GENERAL : VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: holdingFrame ? VK_QUEUE_FAMILY_FOREIGN_EXT : device.graphicsQueueFamily,
            hasAlpha: false,
            kind: .clientBackingStore)
        target.backing = FrameTargetBacking(storage.shared, keeping: [])
        return (target, CaptureLease(storage, gpu: self))
    }

    /// Keep a capture destination's import for its buffer's next capture.
    private func keepIdleCaptureTarget(_ storage: CaptureStorage) {
        clientImports.evictions &+= UInt64(idleCaptureTargets.keep(storage))
    }

    /// A context reset may have discarded the texture while a KMS
    /// reference still exists. Only offer a buffer with a live copy path.
    package func hasImport(forClientSurface clientSurfaceID: UInt64, retaining owner: AnyObject)
        -> Bool
    {
        importedSurfaceImages[clientSurfaceID]?.owner === owner
    }

    package func scanoutSource(forClientSurface clientSurfaceID: UInt64) -> ScanoutSource? {
        guard let backing = importedSurfaceImages[clientSurfaceID] else { return nil }
        if let source = backing.source { return source }
        // The import keeps its source, so the source must not keep the GPU:
        // a lost GPU keeps its imports, and would never go.
        let source = unsafe ScanoutSource(of: backing) { [weak self, backing] recording, serial in
            guard let self else { return nucleus.skia.SubmissionResult() }
            var waits: [UInt64] = []
            if let acquire = backing.acquire {
                waits.append(
                    unsafe UInt64(UInt(bitPattern: UnsafeMutableRawPointer(acquire.semaphore.raw))))
            }
            let result = unsafe graphiteContext.submitWithSemaphores(
                recording, waits.span, 0, serial, false)
            if result.isOk() { didSample(backing, at: serial) }
            return result
        }
        backing.source = source
        return source
    }

    package func makeClientStaging(byteCount: Int) -> (any ClientStaging)? {
        if clientTransfers == nil { clientTransfers = ClientTransfers(device: device) }
        return clientTransfers?.makeStaging(byteCount: byteCount)
    }

    package func stageClientUpload(
        _ upload: ClientUpload,
        forClientSurface clientSurfaceID: UInt64,
        recorder: nucleus.skia.Recorder,
        retiringPreviousAt previousRetirementSerial: UInt64
    ) -> nucleus.skia.Image? {
        if clientTransfers == nil { clientTransfers = ClientTransfers(device: device) }
        return unsafe clientTransfers?.stage(
            upload, forClientSurface: clientSurfaceID, recorder: recorder,
            retiringPreviousAt: previousRetirementSerial)
    }

    package func submitClientUploads(measure: ((UInt64?) -> Void)?) -> Bool {
        clientTransfers?.submit(measure: measure) ?? true
    }

    package func retireClientImage(
        forClientSurface clientSurfaceID: UInt64,
        at submissionSerial: UInt64
    ) {
        if let image = importedSurfaceImages.removeValue(forKey: clientSurfaceID) {
            retiredSurfaceImages.append(
                RetiredSurfaceImage(
                    serial: submissionSerial,
                    image: image,
                    releaseID: clientSurfaceID))
        }
    }

    package func releaseClientSurface(_ clientSurfaceID: UInt64, at submissionSerial: UInt64) {
        retireClientImage(forClientSurface: clientSurfaceID, at: submissionSerial)
        clientTransfers?.release(clientSurface: clientSurfaceID, at: submissionSerial)
    }

    /// A direct frame may still admit copies. Only its replacement or
    /// removal can make that import eligible, so it needs no idle polling.
    package var hasRetiringClientImages: Bool {
        retiredSurfaceImages.contains { $0.image.source == nil } || !carries.isEmpty
    }

    package func releaseResources(completedThrough completedSerial: UInt64) -> [UInt64] {
        // Release outside the mutation. Dropping the attachment can
        // synchronously return storage to a client.
        var completed: [RetiredSurfaceImage] = []
        retiredSurfaceImages.removeAll { retired in
            guard retired.image.source == nil,
                ClientResourceRetirement(
                    submissionSerial: max(retired.serial, retired.image.lastCopy)
                )
                .isComplete(completedSubmissionSerial: completedSerial)
            else { return false }
            completed.append(retired)
            return true
        }
        idleImports.dropReleased()
        idleCaptureTargets.dropReleased()
        // An import goes idle once no attachment of its buffer holds it.
        for retired in completed where !holds(retired.image.storage) {
            keepIdle(retired.image.storage)
        }
        let releasedIDs = completed.map(\.releaseID)
        submittedBackings.removeAll { $0.serial <= completedSerial }
        retiredClientAcquireSemaphores.removeAll {
            ClientResourceRetirement(
                submissionSerial: $0.serial
            ).isComplete(completedSubmissionSerial: completedSerial)
        }
        clientTransfers?.release(completedThrough: completedSerial)
        carries.removeAll { $0.copy.hasCompleted($0.submission) }
        return releasedIDs
    }

    package func releaseAllClientResources() -> [UInt64] {
        clientTransfers?.releaseAll()
        carries.removeAll()
        submittedBackings.removeAll()
        retiredClientAcquireSemaphores.removeAll()
        importedSurfaceImages.removeAll()
        idleImports.removeAll()
        idleCaptureTargets.removeAll()
        var releasedIDs: [UInt64] = []
        for index in retiredSurfaceImages.indices {
            releasedIDs.append(retiredSurfaceImages[index].releaseID)
        }
        retiredSurfaceImages.removeAll()
        return releasedIDs
    }

    /// Let go of Graphite's images of client content, which belong to the
    /// context being replaced. The imports and textures and their pixels stay
    /// for the replacement's wraps.
    private func forgetClientWraps() {
        for shown in importedSurfaceImages.values { unsafe shown.storage.sampled = nil }
        for retired in retiredSurfaceImages { unsafe retired.image.storage.sampled = nil }
        for storage in idleImports.imports { unsafe storage.sampled = nil }
        clientTransfers?.forgetWraps()
    }

    package func wrapClientSurfaces(for recorder: nucleus.skia.Recorder) -> [ClientSurfaceWrap] {
        var wraps = unsafe clientTransfers?.wrapTextures(for: recorder) ?? []
        for (id, shown) in importedSurfaceImages {
            let storage = shown.storage
            guard let image = unsafe sampledImage(of: storage, recorder: recorder) else { continue }
            unsafe wraps.append(
                ClientSurfaceWrap(
                    clientSurfaceID: id, image: image, width: storage.shared.width,
                    height: storage.shared.height))
        }
        return wraps
    }

    #endif

    package func waitForIdle() {
        let result = unsafe waitQueue(device.graphicsQueue.raw)
        precondition(result == VK_SUCCESS || result == VK_ERROR_DEVICE_LOST)
        if result == VK_ERROR_DEVICE_LOST { device.markLost() }
    }

    package var memoryBytes: UInt64 { device.localMemoryBytes }

    /// Vulkan promises 4096, and exceeding what the driver says is undefined.
    package var memoryAllocations: UInt32 {
        device.properties?.limits.maxMemoryAllocationCount ?? 4096
    }

    package var sharesSystemMemory: Bool { device.sharesSystemMemory }

    /// Whether Skia, or any of this device's own submissions, transfers,
    /// copies and waits, found the device lost.
    package var isDeviceLost: Bool {
        unsafe device.isLost || graphiteContext.isDeviceLost()
    }

    /// Waits for the queue before its stored properties release: client
    /// images and acquire semaphores may still be in use by submitted work.
    /// Each of them, and the Graphite context, retains the device, which is
    /// destroyed after the last of them.
    deinit {
        waitForIdle()
        #if !os(Linux)
        _ = lentImages.releaseAll()
        #endif
    }
}

extension VulkanDeviceLifetime {
    /// The largest heap of the device's own memory, which is the system's where
    /// the GPU shares it; 0 when the driver does not say.
    fileprivate var localMemoryBytes: UInt64 {
        guard
            let getProperties = unsafe instance.dispatch.vkGetPhysicalDeviceMemoryProperties
        else { return 0 }
        var properties = VkPhysicalDeviceMemoryProperties()
        unsafe getProperties(physicalDevice, &properties)
        let count = Int(properties.memoryHeapCount)
        // Windows imports C enumerations as signed.
        let local = VkMemoryHeapFlags(VK_MEMORY_HEAP_DEVICE_LOCAL_BIT.rawValue)
        return withUnsafeBytes(of: properties.memoryHeaps) { bytes in
            unsafe bytes.bindMemory(to: VkMemoryHeap.self).prefix(count)
                .filter { $0.flags & local != 0 }
                .map(\.size).max() ?? 0
        }
    }

    fileprivate var properties: VkPhysicalDeviceProperties? {
        guard let getProperties = unsafe instance.dispatch.vkGetPhysicalDeviceProperties
        else { return nil }
        var properties = VkPhysicalDeviceProperties()
        unsafe getProperties(physicalDevice, &properties)
        return properties
    }

    /// An integrated GPU, and a software one, has no memory of its own.
    fileprivate var sharesSystemMemory: Bool {
        guard let type = properties?.deviceType else { return false }
        return type == VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU
            || type == VK_PHYSICAL_DEVICE_TYPE_CPU
    }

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
        unsafe withRequiredFeatureEnableChain(contract: contract) { features in
            unsafe makeGraphiteContext(
                contract: contract, features: features, pipelineCachePath: pipelineCachePath,
                pipelineCacheSource: pipelineCacheSource)
        }
    }

    private func makeGraphiteContext(
        contract: VkRequirements.Contract, features: UnsafePointer<VkPhysicalDeviceFeatures2>,
        pipelineCachePath: String?, pipelineCacheSource: String?
    ) -> nucleus.skia.GraphiteContext {
        unsafe withCStringArray(contract.deviceExtensions) { extPtr, extCount in
            var descriptor = unsafe nucleus.skia.VulkanContextDescriptor()
            unsafe descriptor.deviceFeatures = UnsafeRawPointer(features)
            unsafe descriptor.deviceOwner = Unmanaged.passRetained(self).toOpaque()
            unsafe descriptor.releaseDeviceOwner = { owner in
                guard let owner = unsafe owner else { return }
                unsafe Unmanaged<VulkanDeviceLifetime>.fromOpaque(owner).release()
            }
            unsafe descriptor.instance = UnsafeMutableRawPointer(instance.handle)
            unsafe descriptor.physicalDevice = UnsafeMutableRawPointer(physicalDevice)
            unsafe descriptor.device = UnsafeMutableRawPointer(handle)
            unsafe descriptor.queue = UnsafeMutableRawPointer(graphicsQueue.raw)
            unsafe descriptor.graphicsQueueIndex = graphicsQueueFamily
            unsafe descriptor.maxApiVersion = contract.apiVersion.raw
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
