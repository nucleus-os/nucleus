// The compositor's render device: the agnostic `RenderCore` over the Vulkan
// device a DRM node selects, the client buffers it samples with their explicit
// acquire and release points, snapshots, and captures. Where a frame goes is a
// presenter's concern: `DRMScanoutPresenter` scans out to KMS connectors and
// `OffscreenPresenter` renders virtual outputs into offscreen targets, both
// over this renderer's core.
//
// LIFETIME: every GPU object retains the Vulkan device it was created on, and
// every DRM object the DRM device, so each device ends after the last of them
// whatever order they release in. Releasing the renderer signals the release
// point of every client buffer it still holds; each point retains its
// timeline.

import NucleusDrm
import Glibc
import NucleusCompositorDrmC
package import NucleusRenderModel
package import NucleusAppHostProtocols
package import NucleusRenderer
package import NucleusRendererVulkan
internal import Vulkan
internal import VulkanC

/// What the renderer asks of the presenter that puts its frames on outputs.
@MainActor
package protocol RendererPresenter: AnyObject {
    /// The `dev_t` of the device `outputID` scans out from and the client
    /// layouts its planes scan out that the renderer also samples; nil when
    /// the output cannot scan out a client buffer.
    func scanoutFormats(outputID: UInt64) -> (device: UInt64, formats: [DmaBufFormatModifier])?
    /// The clock presentation timestamps are on.
    var presentationClockID: UInt32 { get }
    /// The entries of `outputID`'s gamma ramp; 0 when it has none.
    func gammaRampSize(outputID: UInt64) -> UInt32
    /// Stage a gamma ramp on `outputID`; false when the output has none.
    func applyGamma(outputID: UInt64, red: [UInt16], green: [UInt16], blue: [UInt16]) -> Bool
    /// Drop `outputID`'s gamma ramp.
    func clearGamma(outputID: UInt64)
    /// Present `outputID` on the next frame even with nothing new to draw.
    func forcePresent(outputID: UInt64)
    /// A client dma-buf became `clientSurfaceID`'s current buffer. The presenter
    /// may keep its own reference to scan it out; it owns `acquireFenceFD`
    /// (-1 for none) and closes it.
    func clientBufferImported(_ buffer: ImportedClientBuffer, acquireFenceFD: Int32)
    /// If a plane holds `clientSurfaceID`'s current buffer, take over `release`
    /// and run it when the plane lets go of the buffer, returning true.
    func takeOverRelease(
        of clientSurfaceID: UInt64, _ release: @escaping @MainActor () -> Void
    ) -> Bool
    /// `clientSurfaceID`'s current buffer is replaced or the surface is gone.
    func clientBufferReleased(_ clientSurfaceID: UInt64)
}

/// A client dma-buf as the renderer imported it.
package struct ImportedClientBuffer {
    package var clientSurfaceID: UInt64
    package var fd: Int32
    package var width: UInt32
    package var height: UInt32
    package var drmFormat: UInt32
    package var modifier: UInt64
    package var planes: [DmaBufPlane]

    package init(
        clientSurfaceID: UInt64, fd: Int32, width: UInt32, height: UInt32,
        drmFormat: UInt32, modifier: UInt64, planes: [DmaBufPlane]
    ) {
        self.clientSurfaceID = clientSurfaceID
        self.fd = fd
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
    }
}

@MainActor
@safe package final class CompositorRenderer {
    let core: RenderCore<VulkanRenderGPU>
    /// The render node of the renderer's GPU. Its syncobj timelines carry the
    /// clients' acquire and release points.
    let device: DrmDeviceLifetime
    package weak var presenter: (any RendererPresenter)?

    /// Shift every output's white to `kelvin`, or stop for nil; whether
    /// anything changed.
    package func setNightLight(kelvin: Double?) -> Bool {
        core.setNightLight(kelvin: kelvin)
    }
    /// Called once a client buffer the renderer held is no longer referenced.
    package var onSurfaceBufferRetired: (@MainActor (UInt64) -> Void)?
    /// Render-node `dev_t` advertised through linux-dmabuf feedback.
    package var dmabufMainDevice: UInt64 = 0

    /// Each surface's current buffer's release point: signaled once nothing
    /// references the buffer any more.
    private var pendingSurfaceReleaseSync: [UInt64: DrmSyncPoint] = [:]
    /// Diagnostic duplicates of the acquire sync_files installed in the core,
    /// consumed with the composite frame that waits on them.
    private var pendingClientAcquireFenceDiagnostics: [UInt64: DiagnosticSyncFile] = [:]
    /// Release points of replaced composited buffers, in order per surface.
    /// The core calls back only after the retired Vulkan image is GPU-safe.
    private var retiredCompositeReleaseSync: [UInt64: [DrmSyncPoint]] = [:]
    /// Release points of replaced buffers a presenter still scans out.
    private var scanoutHeldReleases: [DrmSyncPoint] = []
    /// Core retirements whose buffer release the presenter took over: they
    /// signal nothing and notify nothing.
    private var suppressedCompositeRetireNotifications: [UInt64: Int] = [:]

    /// The authoritative retained tree.
    package var store: RetainedTreeStore { core.store }
    /// The render device and its driver, as session evidence.
    package var deviceDescription: String { String(describing: core.gpu.deviceIdentity) }
    package var clientUploadStats: RenderCoreClientUploadStats { core.clientUploadStats }

    private init(core: RenderCore<VulkanRenderGPU>, device: DrmDeviceLifetime) {
        self.core = core
        self.device = device
        core.onSurfaceReleaseSync = { [weak self] id in
            self?.retiredCompositeBacking(clientSurfaceID: id)
        }
    }

    /// Clients may reuse every buffer the renderer still holds once it is
    /// released.
    isolated deinit {
        for release in pendingSurfaceReleaseSync.values { release.signal() }
        for releases in retiredCompositeReleaseSync.values {
            for release in releases { release.signal() }
        }
    }

    /// Bring up the render device of the DRM render node at `path`, which the
    /// renderer opens and closes.
    package static func create(
        renderNode path: String,
        enableValidation: Bool,
        store: RetainedTreeStore,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) -> CompositorRenderer? {
        guard let device = DrmDeviceLifetime(openingNode: path) else { return nil }
        return create(
            device: device, enableValidation: enableValidation, store: store,
            resourceHost: resourceHost, asyncRenderWakeSink: asyncRenderWakeSink)
    }

    private static func create(
        device: DrmDeviceLifetime,
        enableValidation: Bool,
        store: RetainedTreeStore,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) -> CompositorRenderer? {
        var deviceStat = stat()
        guard unsafe fstat(device.fileDescriptor, &deviceStat) == 0
        else { return nil }
        let deviceID = UInt64(deviceStat.st_rdev)
        let targetMajor = Int64(((deviceID >> 8) & 0xfff) | ((deviceID >> 32) & ~0xfff))
        let targetMinor = Int64((deviceID & 0xff) | ((deviceID >> 12) & ~0xff))
        rendererDrmLog.info(
            "selecting Vulkan device matching DRM node \(targetMajor):\(targetMinor) "
                + "validation=\(enableValidation)")
        guard
            let bootstrap = VulkanBootstrap.create(
                applicationName: "Nucleus Compositor", pipelineCache: .user(),
                enableValidation: enableValidation)
        else {
            rendererDrmLog.error("Vulkan instance bootstrap failed validation=\(enableValidation)")
            return nil
        }
        guard
            let core = RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap,
                qualification: .platformProbe { instance, physicalDevice, _ in
                    guard
                        let raw = unsafe vkGetInstanceProcAddr(
                            instance.vkInstance, "vkGetPhysicalDeviceProperties2")
                    else { return false }
                    let getProperties = unsafe unsafeBitCast(
                        raw, to: PFN_vkGetPhysicalDeviceProperties2.self)
                    var drm = unsafe VkPhysicalDeviceDrmPropertiesEXT()
                    unsafe drm.sType =
                        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRM_PROPERTIES_EXT
                    var properties = unsafe VkPhysicalDeviceProperties2()
                    unsafe properties.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2
                    withUnsafeMutablePointer(to: &drm) { drmPointer in
                        unsafe properties.pNext = UnsafeMutableRawPointer(drmPointer)
                        unsafe getProperties(physicalDevice.vkPhysicalDevice, &properties)
                    }
                    let hasPrimary = unsafe drm.hasPrimary != 0
                    let hasRender = unsafe drm.hasRender != 0
                    let primary = unsafe (drm.primaryMajor, drm.primaryMinor)
                    let render = unsafe (drm.renderMajor, drm.renderMinor)
                    let matches =
                        (hasPrimary && primary == (targetMajor, targetMinor))
                        || (hasRender && render == (targetMajor, targetMinor))
                    rendererDrmLog.debug(
                        "Vulkan candidate primary="
                            + "\(hasPrimary ? "\(primary.0):\(primary.1)" : "none") "
                            + "render=\(hasRender ? "\(render.0):\(render.1)" : "none") "
                            + "match=\(matches)")
                    return matches
                },
                store: store,
                resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink)
        else {
            rendererDrmLog.error("no Vulkan device matched the selected DRM node")
            return nil
        }
        return CompositorRenderer(core: core, device: device)
    }

    /// Allocate a fresh non-zero client surface id for a new client surface.
    package func allocSurfaceId() -> UInt32 { core.allocSurfaceId() }

    // MARK: Client buffers

    @discardableResult
    package func registerSurfaceDmabuf(
        _ buffer: ImportedClientBuffer,
        acquire: DrmSyncPoint? = nil,
        release: DrmSyncPoint? = nil
    ) -> Bool {
        let id = buffer.clientSurfaceID
        let acquireFenceFD: Int32
        if let acquire {
            guard let exported = acquire.exportSyncFile() else { return false }
            acquireFenceFD = exported
        } else {
            acquireFenceFD = -1
        }
        let diagnostic = DiagnosticSyncFile(duplicating: acquireFenceFD)
        let presenterAcquireFenceFD = acquireFenceFD >= 0 ? dup(acquireFenceFD) : -1
        let previousRelease = pendingSurfaceReleaseSync[id]
        let imported = core.registerSurfaceTexture(
            clientSurfaceID: id,
            fd: buffer.fd,
            width: buffer.width,
            height: buffer.height,
            drmFormat: buffer.drmFormat,
            modifier: buffer.modifier,
            planes: buffer.planes,
            contentGeneration: core.freshContentGeneration(),
            acquireFenceFd: acquireFenceFD)
        guard imported else {
            if presenterAcquireFenceFD >= 0 { close(presenterAcquireFenceFD) }
            release?.signal()
            return false
        }
        pendingClientAcquireFenceDiagnostics[id] = diagnostic
        if let previousRelease {
            pendingSurfaceReleaseSync[id] = nil
            retire(id, release: previousRelease)
        }
        if let release {
            pendingSurfaceReleaseSync[id] = release
        }
        if let presenter {
            presenter.clientBufferImported(buffer, acquireFenceFD: presenterAcquireFenceFD)
        } else if presenterAcquireFenceFD >= 0 {
            close(presenterAcquireFenceFD)
        }
        return true
    }

    /// Memory of `byteCount` bytes a writer outside the renderer fills with
    /// a client image for `registerClientUpload`, or nil when none can be
    /// made.
    package func makeClientStaging(byteCount: Int) -> (any ClientStaging)? {
        core.makeClientStaging(byteCount: byteCount)
    }

    /// Show `upload` as the content of `clientSurfaceID` from the next frame.
    @discardableResult
    package func registerClientUpload(clientSurfaceID: UInt64, upload: ClientUpload) -> Bool {
        let registered = core.registerClientUpload(clientSurfaceID: clientSurfaceID, upload: upload)
        if registered {
            pendingClientAcquireFenceDiagnostics[clientSurfaceID] = nil
        }
        return registered
    }

    /// Read `clientSurfaceID`'s buffers in `space`; nil reads them as sRGB.
    /// Returns false, reading them as sRGB, when the renderer cannot convert
    /// from `space`. A fullscreen buffer then scans out only on an output that
    /// shows its space as it is.
    @discardableResult
    package func setClientSurfaceColorSpace(clientSurfaceID: UInt64, _ space: SurfaceColorSpace?)
        -> Bool
    {
        core.setClientSurfaceColorSpace(clientSurfaceID: clientSurfaceID, space)
    }

    package func releaseSurfaceTexture(clientSurfaceID: UInt64) {
        pendingClientAcquireFenceDiagnostics[clientSurfaceID] = nil
        if let deferred = pendingSurfaceReleaseSync.removeValue(forKey: clientSurfaceID) {
            retire(clientSurfaceID, release: deferred)
        }
        presenter?.clientBufferReleased(clientSurfaceID)
        core.releaseSurfaceTexture(clientSurfaceID: clientSurfaceID)
    }

    /// Release a replaced buffer of `clientSurfaceID` once nothing references it:
    /// when its plane lets go, if a presenter scans it out, else when the core
    /// retires its image.
    private func retire(_ clientSurfaceID: UInt64, release: DrmSyncPoint) {
        let tookOver =
            presenter?.takeOverRelease(of: clientSurfaceID) { [weak self] in
                release.signal()
                self?.scanoutHeldReleases.removeAll { $0.isSame(as: release) }
                self?.onSurfaceBufferRetired?(clientSurfaceID)
            } ?? false
        if tookOver {
            scanoutHeldReleases.append(release)
            suppressedCompositeRetireNotifications[clientSurfaceID, default: 0] += 1
        } else {
            retiredCompositeReleaseSync[clientSurfaceID, default: []].append(release)
        }
    }

    /// Whether the renderer still holds `release` unsignaled: its buffer is
    /// some surface's current content, a replaced buffer composition has not
    /// retired, or one a plane still scans out.
    package func holdsRelease(_ release: DrmSyncPoint) -> Bool {
        pendingSurfaceReleaseSync.values.contains { $0.isSame(as: release) }
            || retiredCompositeReleaseSync.values.contains {
                $0.contains { $0.isSame(as: release) }
            }
            || scanoutHeldReleases.contains { $0.isSame(as: release) }
    }

    /// Whether `clientSurfaceID`'s current buffer carries an explicit release
    /// point, which direct scanout needs to hold it past composition.
    package func hasExplicitRelease(_ clientSurfaceID: UInt64) -> Bool {
        pendingSurfaceReleaseSync[clientSurfaceID] != nil
    }

    /// A presenter put `clientSurfaceID`'s current buffer on a plane directly: no
    /// composition will wait on its acquire point. The core drops the acquire
    /// or spends it on the output's frame copies.
    func noteScannedOutDirectly(_ clientSurfaceID: UInt64) {
        pendingClientAcquireFenceDiagnostics[clientSurfaceID] = nil
    }

    /// The acquire diagnostics of the surfaces the last frame waited on.
    func takeAcquireFenceDiagnostics(
        for surfaceIDs: [UInt64]
    ) -> [DiagnosticSyncFile] {
        surfaceIDs.compactMap { pendingClientAcquireFenceDiagnostics.removeValue(forKey: $0) }
    }

    package func dmabufSupportedFormats() -> [DmaBufFormatModifier] {
        core.dmabufSupportedFormats()
    }

    package func canImportSurfaceDmabuf(
        fd: Int32,
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        modifier: UInt64,
        planes: [DmaBufPlane]
    ) -> Bool {
        core.canImportSurfaceDmaBuf(
            fd: fd, width: width, height: height, drmFormat: drmFormat,
            modifier: modifier, planes: planes)
    }

    // MARK: Captures and snapshots

    /// Copy `request.outputID`'s next frame; see `RenderCore.requestFrameCopy`.
    @discardableResult
    package func requestFrameCopy(
        _ request: FrameCopyRequest<VulkanFrameTarget>,
        onEvent: @escaping @MainActor (FrameCopyEvent) -> Void
    ) -> UInt64? {
        core.requestFrameCopy(request, onEvent: onEvent)
    }

    package func cancelFrameCopy(_ id: UInt64) { core.cancelFrameCopy(id) }

    /// Draw layers as they are now into a copy; see `RenderCore.copyLayers`.
    @discardableResult
    package func copyLayers(
        _ request: LayerCopyRequest<VulkanFrameTarget>,
        onEvent: @escaping @MainActor (FrameCopyEvent) -> Void
    ) -> UInt64? {
        core.copyLayers(request, onEvent: onEvent)
    }

    /// Make a copy waiting for a change take its output's next frame; see
    /// `RenderCore.releaseWaitingFrameCopy`.
    @discardableResult
    package func releaseWaitingFrameCopy(_ id: UInt64, overlay: CaptureOverlay?) -> Bool {
        core.releaseWaitingFrameCopy(id, overlay: overlay)
    }

    /// Copy what `request.outputID` shows now; see `RenderCore.copyShownFrame`.
    @discardableResult
    package func copyShownFrame(
        _ request: FrameCopyRequest<VulkanFrameTarget>,
        onEvent: @escaping @MainActor (FrameCopyEvent) -> Void
    ) -> UInt64? {
        core.copyShownFrame(request, onEvent: onEvent)
    }

    /// Import a client DMA-BUF as a frame copy's destination; nil when it
    /// cannot be a render target.
    package func frameCopyTarget(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane]
    ) -> FrameCopyDestination<VulkanFrameTarget>? {
        core.frameCopyTarget(
            fd: fd, width: width, height: height, drmFormat: drmFormat, modifier: modifier,
            planes: planes)
    }

    @discardableResult
    package func beginReadSurfaceTextureBGRA(
        clientSurfaceID: UInt32,
        completion: @escaping @MainActor (RenderCorePixelCapture?) -> Void
    ) -> UInt64? {
        core.beginReadSurfaceTextureBGRA(
            clientSurfaceID: UInt64(clientSurfaceID), completion: completion)
    }

    package var hasPendingCaptureWork: Bool { core.hasPendingCaptureWork }
    package var capturePollDelay: UInt64? { core.capturePollDelay }
    package var captureWorkStalled: Bool { core.captureWorkStalled }
    package func pollCaptureWork() { core.pollCaptureWork() }
    package func cancelCapture(_ requestID: UInt64) { core.cancelCapture(requestID) }

    @discardableResult
    package func registerSnapshot(textureHandle: UInt64, width: Float, height: Float) -> UInt64 {
        core.registerSnapshot(textureHandle: textureHandle, width: width, height: height)
    }

    package func captureSurfaceSnapshot(clientSurfaceID: UInt64) -> RenderCoreCapturedSnapshot? {
        core.captureSurfaceSnapshot(clientSurfaceID: clientSurfaceID)
    }

    package var liveSnapshotCount: Int { core.liveSnapshotCount }

    package func releaseSnapshot(_ snapshotHandle: UInt64) {
        core.releaseSnapshot(snapshotHandle)
    }

    // MARK: Frames

    package func setLockComposition(_ perOutput: [UInt64: Set<UInt32>]?) {
        core.setLockComposition(
            perOutput.map { dictionary in
                dictionary.mapValues { values in Set(values.map { ContextID(raw: $0) }) }
            })
    }

    package func takeFrameTelemetry() -> [RenderFrameTelemetry] {
        core.takeFrameTelemetry()
    }

    /// GPU pipelines compiled while recording the latest composed frame.
    package var lastFrameCompiledPipelines: UInt64 {
        core.lastFrameTelemetry.compiledPipelines
    }

    // MARK: Explicit synchronization

    /// Import a client's syncobj timeline on this renderer's device.
    package func syncobjTimeline(importing fd: Int32) -> DrmSyncobjTimeline? {
        DrmSyncobjTimeline(device: device, importing: fd)
    }

    private func retiredCompositeBacking(clientSurfaceID: UInt64) {
        if var releases = retiredCompositeReleaseSync[clientSurfaceID], !releases.isEmpty {
            let release = releases.removeFirst()
            retiredCompositeReleaseSync[clientSurfaceID] = releases.isEmpty ? nil : releases
            release.signal()
        }
        if let suppressed = suppressedCompositeRetireNotifications[clientSurfaceID],
            suppressed > 0
        {
            suppressedCompositeRetireNotifications[clientSurfaceID] =
                suppressed == 1 ? nil : suppressed - 1
            return
        }
        onSurfaceBufferRetired?(clientSurfaceID)
    }

    // MARK: GPU

    /// Wait for the device to finish every submission.
    package func waitForGpuIdle() { core.waitForGpuIdle() }
}
