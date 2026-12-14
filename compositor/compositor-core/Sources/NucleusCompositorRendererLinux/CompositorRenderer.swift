package import NucleusDmaBufLayout
package import NucleusGraphics
// The compositor's render device: the agnostic `RenderCore` over the Vulkan
// device a DRM node selects, the client buffers it samples with their explicit
// acquire and release points, snapshots, and captures. Where a frame goes is a
// presenter's concern: `DRMScanoutPresenter` scans out to KMS connectors and
// `OffscreenPresenter` renders virtual outputs into offscreen targets, both
// over this renderer's core.
//
// LIFETIME: every GPU object retains the Vulkan device it was created on, and
// every DRM object the DRM device, so each device ends after the last of them
// whatever order they release in. The last reader of each client attachment
// returns its release authority to the protocol owner.

import NucleusDrm
import Glibc
import NucleusCompositorDrmC
package import NucleusRenderModel
package import NucleusRendering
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
    /// Retain this explicitly synchronized attachment for potential
    /// scanout. The presenter takes ownership of the acquire descriptor.
    func clientBufferImported(
        _ buffer: ImportedClientBuffer, attachment: ClientAttachment, acquireFenceFD: Int32)
    /// `clientSurfaceID`'s current buffer is replaced or the surface is gone.
    func clientBufferReleased(_ clientSurfaceID: UInt64)
}

/// One commit's release authority. Each independent reader holds this
/// object from admission through retirement. Losing a surface or cancelling
/// delivery cannot manufacture a completion.
@MainActor
package final class ClientAttachment {
    private let retired: @MainActor () -> Void

    package init(retired: @escaping @MainActor () -> Void) {
        self.retired = retired
    }

    isolated deinit { retired() }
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
    /// Render-node `dev_t` advertised through linux-dmabuf feedback.
    package var dmabufMainDevice: UInt64 = 0

    /// Diagnostic duplicates of the acquire sync_files installed in the core.
    private var pendingClientAcquireFenceDiagnostics: [UInt64: DiagnosticSyncFile] = [:]

    /// The authoritative retained tree.
    package var store: RetainedTreeStore { core.store }
    /// The render device and its driver, as session evidence.
    package var deviceDescription: String { String(describing: core.gpu.deviceIdentity) }
    package var clientUploadStats: RenderCoreClientUploadStats { core.clientUploadStats }

    private init(core: RenderCore<VulkanRenderGPU>, device: DrmDeviceLifetime) {
        self.core = core
        self.device = device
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
                presentation: .dmaBuf,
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
        _ buffer: ImportedClientBuffer, attachment: ClientAttachment, acquire: DrmSyncPoint?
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
        let presenterFence = acquireFenceFD >= 0 ? dup(acquireFenceFD) : -1
        guard
            core.registerSurfaceTexture(
                clientSurfaceID: id, fd: buffer.fd, width: buffer.width, height: buffer.height,
                drmFormat: buffer.drmFormat, modifier: buffer.modifier, planes: buffer.planes,
                contentGeneration: core.freshContentGeneration(), acquireFenceFd: acquireFenceFD,
                retaining: attachment)
        else {
            if presenterFence >= 0 { close(presenterFence) }
            return false
        }
        pendingClientAcquireFenceDiagnostics[id] = diagnostic
        if let presenter, presenterFence >= 0 {
            presenter.clientBufferImported(
                buffer, attachment: attachment, acquireFenceFD: presenterFence)
        } else {
            // An implicit attachment or an unavailable acquire duplicate
            // can only be composed. Discard the previous plane candidate.
            if presenterFence >= 0 { close(presenterFence) }
            presenter?.clientBufferReleased(id)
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
            presenter?.clientBufferReleased(clientSurfaceID)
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
        presenter?.clientBufferReleased(clientSurfaceID)
        core.releaseSurfaceTexture(clientSurfaceID: clientSurfaceID)
    }

    /// The display uses its own acquire. A future GPU reader can still
    /// require the import's wait after scanout.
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
    package func releaseWaitingFrameCopy(_ id: UInt64, cursor: OutputCursor?) -> Bool {
        core.releaseWaitingFrameCopy(id, cursor: cursor)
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

    /// Direct-to-direct flips, disconnects and late copies can retire
    /// imports without another composed frame to drive completion.
    package var gpuWorkPollDelay: UInt64? {
        core.capturePollDelay ?? (core.gpu.hasRetiringClientImages ? 16_000_000 : nil)
    }
    package var captureWorkStalled: Bool { core.captureWorkStalled }
    package func pollGpuWork() {
        core.pollCaptureWork()
        if core.gpu.hasRetiringClientImages { core.releaseRetiredGpuResources() }
    }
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

    // MARK: GPU

    /// Wait for the device to finish every submission.
    package func waitForGpuIdle() { core.waitForGpuIdle() }
}
