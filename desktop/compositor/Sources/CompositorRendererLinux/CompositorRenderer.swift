package import DmaBufLayout
package import NucleusGraphics
// The compositor's render device: the agnostic `RenderCore` over the Vulkan
// device a DRM node selects, the client buffers it samples once their fences
// signal, snapshots, and captures. Where a frame goes is a presenter's
// concern: `DRMScanoutPresenter` scans out to KMS connectors and
// `OffscreenPresenter` renders virtual outputs into offscreen targets, both
// over this renderer's core.
//
// LIFETIME: every GPU object retains the Vulkan device it was created on, and
// every DRM object the DRM device, so each device ends after the last of them
// whatever order they release in. The last reader of each client attachment
// returns its release authority to the protocol owner.

import Drm
import Glibc
import CompositorDrmC
package import RenderModel
package import NucleusRendering
package import Renderer
package import RendererVulkan
import Tracy
internal import Vulkan
internal import VulkanC

/// What the renderer asks of the presenter that puts its frames on outputs.
@MainActor
package protocol RendererPresenter: AnyObject {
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
    let identity: AnyObject
    package var clientSurfaceID: UInt64
    package var fd: Int32
    package var width: UInt32
    package var height: UInt32
    package var drmFormat: UInt32
    package var modifier: UInt64
    package var planes: [DmaBufPlane]
    /// The client surface's own generation of this content.
    package var content: UInt64

    package init(
        identity: AnyObject,
        clientSurfaceID: UInt64, fd: Int32, width: UInt32, height: UInt32,
        drmFormat: UInt32, modifier: UInt64, planes: [DmaBufPlane], content: UInt64
    ) {
        self.identity = identity
        self.clientSurfaceID = clientSurfaceID
        self.fd = fd
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
        self.content = content
    }
}

@MainActor
@safe package final class CompositorRenderer {
    let core: RenderCore<VulkanRenderGPU>
    /// The render node of the renderer's GPU.
    let device: DrmDeviceLifetime
    /// The render node's `dev_t`, which names it to clients.
    package let renderNodeID: UInt64
    package weak var presenter: (any RendererPresenter)?

    /// Shift every output's white to `kelvin`, or stop for nil.
    package func setNightLight(kelvin: Double?) { core.setNightLight(kelvin: kelvin) }

    /// Answers already known while their requests were being made, which the
    /// next `pollGpuWork` gives in order.
    private var answers: [(request: UInt64?, give: @MainActor () -> Void)] = []

    /// Answer a request once the call that made it has returned: the next
    /// `pollGpuWork` calls `give`, unless the request named `request` is
    /// cancelled before.
    package func answerLater(
        _ request: UInt64? = nil, _ give: @escaping @MainActor () -> Void
    ) {
        answers.append((request, give))
    }

    private func dropAnswer(to request: UInt64) {
        answers.removeAll { $0.request == request }
    }

    /// Diagnostic duplicates of the acquire sync_files installed in the core.
    private var pendingClientAcquireFenceDiagnostics: [UInt64: DiagnosticSyncFile] = [:]

    /// The render device and its driver, as session evidence.
    package var deviceDescription: String { String(describing: core.gpu.deviceIdentity) }
    package var clientUploadStats: RenderCoreClientUploadStats { core.clientUploadStats }

    private init(
        core: RenderCore<VulkanRenderGPU>, device: DrmDeviceLifetime, renderNodeID: UInt64
    ) {
        self.core = core
        self.device = device
        self.renderNodeID = renderNodeID
    }

    /// Bring up the render device of the DRM render node at `path`, which the
    /// renderer opens and closes.
    package static func create(
        renderNode path: String,
        enableValidation: Bool,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) -> CompositorRenderer? {
        guard let device = DrmDeviceLifetime(openingNode: path) else { return nil }
        return create(
            device: device, enableValidation: enableValidation,
            resourceHost: resourceHost, asyncRenderWakeSink: asyncRenderWakeSink)
    }

    private static func create(
        device: DrmDeviceLifetime,
        enableValidation: Bool,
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
            let core = unsafe RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap,
                qualification: .platformProbe { getProperties, physicalDevice, _ in
                    let drm = unsafe vulkanDRMProperties(physicalDevice, query: getProperties)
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
                resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink)
        else {
            rendererDrmLog.error("no Vulkan device matched the selected DRM node")
            return nil
        }
        core.prepareBackdropScratch()
        return CompositorRenderer(core: core, device: device, renderNodeID: deviceID)
    }

    // MARK: Client buffers

    /// Show `buffer` from the next frame, once `acquireFence` signals when its
    /// client synchronizes explicitly. The caller keeps the fence. A buffer
    /// the renderer cannot import leaves the surface without content, and the
    /// next `pollGpuWork` calls `refused`.
    package func registerSurfaceDmabuf(
        _ buffer: ImportedClientBuffer, attachment: ClientAttachment, acquireFence: Int32?,
        refused: @escaping @MainActor () -> Void
    ) {
        let imported = importSurfaceDmabuf(
            buffer, attachment: attachment, acquireFence: acquireFence)
        if Trace.enabled { Trace.plot("frame.imported", UInt64(imported ? 1 : 0)) }
        guard !imported else { return }
        releaseSurfaceTexture(clientSurfaceID: buffer.clientSurfaceID)
        answerLater(nil, refused)
    }

    private func importSurfaceDmabuf(
        _ buffer: ImportedClientBuffer, attachment: ClientAttachment, acquireFence: Int32?
    ) -> Bool {
        let id = buffer.clientSurfaceID
        let acquireFenceFD: Int32
        if let acquireFence {
            acquireFenceFD = fcntl(acquireFence, F_DUPFD_CLOEXEC, 0)
            // Read without its fence, the buffer could show half drawn.
            guard acquireFenceFD >= 0 else { return false }
        } else {
            acquireFenceFD = -1
        }
        let diagnostic = DiagnosticSyncFile(duplicating: acquireFenceFD)
        let presenterFence =
            acquireFenceFD >= 0 ? fcntl(acquireFenceFD, F_DUPFD_CLOEXEC, 0) : -1
        guard
            core.registerSurfaceTexture(
                clientSurfaceID: id, fd: buffer.fd, width: buffer.width, height: buffer.height,
                drmFormat: buffer.drmFormat, modifier: buffer.modifier, planes: buffer.planes,
                contentGeneration: core.freshContentGeneration(), acquireFenceFd: acquireFenceFD,
                retaining: attachment, bufferIdentity: buffer.identity, content: buffer.content)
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

    /// Show `upload`, generation `content` of `clientSurfaceID`'s content, from
    /// the next frame.
    package func registerClientUpload(
        clientSurfaceID: UInt64, upload: ClientUpload, content: UInt64
    ) {
        pendingClientAcquireFenceDiagnostics[clientSurfaceID] = nil
        presenter?.clientBufferReleased(clientSurfaceID)
        core.registerClientUpload(
            clientSurfaceID: clientSurfaceID, upload: upload, content: content)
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
    /// A refused copy reports `failed`.
    package func requestFrameCopy(
        _ id: UInt64, _ request: FrameCopyRequest<VulkanFrameTarget>,
        onEvent: @escaping @MainActor (FrameCopyEvent) -> Void
    ) {
        if !core.requestFrameCopy(id, request, onEvent: onEvent) {
            answerLater(id) { onEvent(.failed) }
        }
    }

    /// Stop the copy `id`'s events; see `RenderCore.cancelFrameCopy`.
    package func cancelFrameCopy(_ id: UInt64) {
        dropAnswer(to: id)
        core.cancelFrameCopy(id)
    }

    /// Draw layers of the adopted `publication` into a copy; see
    /// `RenderCore.copyLayers`. A copy that could not start reports `failed`.
    package func copyLayers(
        _ id: UInt64, _ request: LayerCopyRequest<VulkanFrameTarget>,
        adopted publication: ScenePublication,
        onEvent: @escaping @MainActor (FrameCopyEvent) -> Void
    ) {
        if !core.copyLayers(id, request, adopted: publication, onEvent: onEvent) {
            answerLater(id) { onEvent(.failed) }
        }
    }

    /// Make a copy waiting for a change take its output's next frame; see
    /// `RenderCore.releaseWaitingFrameCopy`.
    package func releaseWaitingFrameCopy(_ id: UInt64, cursor: OutputCursor?) {
        core.releaseWaitingFrameCopy(id, cursor: cursor)
    }

    /// Copy what `request.outputID` shows now; see `RenderCore.copyShownFrame`.
    package func copyShownFrame(
        _ id: UInt64, _ request: FrameCopyRequest<VulkanFrameTarget>,
        onEvent: @escaping @MainActor (FrameCopyEvent) -> Void
    ) -> Bool {
        core.copyShownFrame(id, request, onEvent: onEvent)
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

    /// Read back what `clientSurfaceID` shows; nil when the renderer cannot.
    package func beginReadSurfaceTextureBGRA(
        _ id: UInt64, clientSurfaceID: UInt32,
        completion: @escaping @MainActor (RenderCorePixelCapture?) -> Void
    ) {
        if !core.beginReadSurfaceTextureBGRA(
            id, clientSurfaceID: UInt64(clientSurfaceID), completion: completion)
        {
            answerLater(id) { completion(nil) }
        }
    }

    /// Drop the completion of the read `id`.
    package func cancelReadSurface(_ id: UInt64) {
        dropAnswer(to: id)
        core.cancelCapture(id)
    }

    /// Direct-to-direct flips, disconnects and late copies can retire
    /// imports without another composed frame to drive completion.
    package var gpuWorkPollDelay: UInt64? {
        guard answers.isEmpty else { return 0 }
        return core.capturePollDelay ?? (core.gpu.hasRetiringClientImages ? 16_000_000 : nil)
    }
    package var captureWorkStalled: Bool { core.captureWorkStalled }
    package func pollGpuWork() {
        // An answer can cancel a later one, or make a request whose answer
        // joins the list. One poll gives no more than it started with.
        for _ in 0..<answers.count {
            guard !answers.isEmpty else { break }
            answers.removeFirst().give()
        }
        core.pollCaptureWork()
        if core.gpu.hasRetiringClientImages { core.releaseRetiredGpuResources() }
    }

    /// Fill `snapshot` with what `clientSurfaceID` shows now; see
    /// `RenderCore.captureSurfaceSnapshot`.
    package func captureSurfaceSnapshot(
        _ snapshot: SnapshotHandle, of clientSurfaceID: UInt32,
        failed: @escaping @MainActor () -> Void
    ) {
        if !core.captureSurfaceSnapshot(snapshot, of: UInt64(clientSurfaceID)) {
            answerLater(nil, failed)
        }
    }

    // MARK: Frames

    /// Take `publication` as what frames show from now on; see
    /// `RenderCore.adopt`.
    package func adopt(_ publication: ScenePublication) { core.adopt(publication) }

    /// The store had no room for a publication; see
    /// `RenderCore.releaseSceneBaseline`.
    package func releaseSceneBaseline() { core.releaseSceneBaseline() }

    /// How many frames `outputID` has shown; see `RenderCore.shownFrame`.
    package func shownFrame(outputID: UInt64) -> UInt64 { core.shownFrame(outputID: outputID) }

    /// GPU pipelines compiled while recording the latest composed frame.
    package var lastFrameCompiledPipelines: UInt64 {
        core.lastFrameTelemetry.compiledPipelines
    }

    // MARK: GPU

    /// Wait for the device to finish every submission.
    package func waitForGpuIdle() { core.waitForGpuIdle() }
}
