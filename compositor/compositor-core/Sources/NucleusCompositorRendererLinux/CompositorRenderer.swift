// The compositor's render device: the agnostic `RenderCore` over the Vulkan
// device a DRM node selects, the client buffers it samples with their explicit
// acquire and release points, snapshots, and captures. Where a frame goes is a
// presenter's concern: `DRMScanoutPresenter` scans out to KMS connectors and
// `OffscreenPresenter` renders virtual outputs into offscreen targets, both
// over this renderer's core.
//
// LIFETIME: the renderer outlives its presenter. A presenter releases its own
// GPU images first; `shutdownRenderResources()` then drops the core's render
// resources, and `teardownDevice()` ends the Graphite context and the device.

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
    /// The cursor as a capture of `outputID` should draw it, if one is shown.
    func captureOverlay(outputID: UInt64) -> CaptureOverlay?
    /// A client dma-buf became `iosurfaceID`'s current buffer. The presenter
    /// may keep its own reference to scan it out; it owns `acquireFenceFD`
    /// (-1 for none) and closes it.
    func clientBufferImported(_ buffer: ImportedClientBuffer, acquireFenceFD: Int32)
    /// If a plane holds `iosurfaceID`'s current buffer, take over `release`
    /// and run it when the plane lets go of the buffer, returning true.
    func takeOverRelease(
        of iosurfaceID: UInt64, _ release: @escaping @MainActor () -> Void
    ) -> Bool
    /// `iosurfaceID`'s current buffer is replaced or the surface is gone.
    func clientBufferReleased(_ iosurfaceID: UInt64)
}

/// A client dma-buf as the renderer imported it.
package struct ImportedClientBuffer {
    package var iosurfaceID: UInt64
    package var fd: Int32
    package var width: UInt32
    package var height: UInt32
    package var drmFormat: UInt32
    package var modifier: UInt64
    package var planes: [DmaBufPlane]

    package init(
        iosurfaceID: UInt64, fd: Int32, width: UInt32, height: UInt32,
        drmFormat: UInt32, modifier: UInt64, planes: [DmaBufPlane]
    ) {
        self.iosurfaceID = iosurfaceID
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
    /// The DRM node that selected the device. Its syncobj timelines carry the
    /// clients' acquire and release points.
    let device: DrmDeviceLifetime
    /// A descriptor this renderer opened and closes at teardown; nil when the
    /// node is borrowed from the session.
    private var ownedDescriptor: Int32?
    package weak var presenter: (any RendererPresenter)?
    /// Called once a client buffer the renderer held is no longer referenced.
    package var onSurfaceBufferRetired: (@MainActor (UInt64) -> Void)?
    /// Render-node `dev_t` advertised through linux-dmabuf feedback.
    package var dmabufMainDevice: UInt64 = 0

    /// Each surface's current buffer's release point: signaled once nothing
    /// references the buffer any more.
    private var pendingSurfaceReleaseSync: [UInt64: DmaBufSyncPoint] = [:]
    /// Diagnostic duplicates of the acquire sync_files installed in the core,
    /// consumed with the composite frame that waits on them.
    private var pendingClientAcquireFenceDiagnostics: [UInt64: DiagnosticSyncFile] = [:]
    /// Release points of replaced composited buffers, in order per surface.
    /// The core calls back only after the retired Vulkan image is GPU-safe.
    private var retiredCompositeReleaseSync: [UInt64: [DmaBufSyncPoint]] = [:]
    /// Core retirements whose buffer release the presenter took over: they
    /// signal nothing and notify nothing.
    private var suppressedCompositeRetireNotifications: [UInt64: Int] = [:]

    /// The authoritative retained tree.
    package var store: RetainedTreeStore { core.store }
    /// The render device and its driver, as session evidence.
    package var deviceDescription: String { String(describing: core.gpu.deviceIdentity) }
    package var clientUploadStats: RenderCoreClientUploadStats { core.clientUploadStats }

    private init(
        core: RenderCore<VulkanRenderGPU>, device: DrmDeviceLifetime, ownedDescriptor: Int32?
    ) {
        self.core = core
        self.device = device
        self.ownedDescriptor = ownedDescriptor
        core.onSurfaceReleaseSync = { [weak self] id in
            self?.retiredCompositeBacking(iosurfaceID: id)
        }
    }

    /// Bring up the render device a session's primary DRM node selects. The
    /// session keeps the descriptor.
    package static func create(
        borrowingPrimaryNode drmDeviceFd: Int32,
        enableValidation: Bool,
        store: RetainedTreeStore,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) -> CompositorRenderer? {
        create(
            node: drmDeviceFd, owned: false, enableValidation: enableValidation,
            store: store, resourceHost: resourceHost,
            asyncRenderWakeSink: asyncRenderWakeSink)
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
        guard let node = DrmDeviceFd(openingNode: path) else { return nil }
        guard
            let renderer = create(
                node: node.fd, owned: true, enableValidation: enableValidation,
                store: store, resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink)
        else { return nil }
        _ = node.release()
        return renderer
    }

    private static func create(
        node descriptor: Int32,
        owned: Bool,
        enableValidation: Bool,
        store: RetainedTreeStore,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) -> CompositorRenderer? {
        var deviceStat = stat()
        guard descriptor >= 0, unsafe fstat(descriptor, &deviceStat) == 0
        else { return nil }
        let deviceID = UInt64(deviceStat.st_rdev)
        let targetMajor = Int64(((deviceID >> 8) & 0xfff) | ((deviceID >> 32) & ~0xfff))
        let targetMinor = Int64((deviceID & 0xff) | ((deviceID >> 12) & ~0xff))
        logRendererDrm(
            "selecting Vulkan device matching DRM node \(targetMajor):\(targetMinor) "
                + "validation=\(enableValidation)")
        guard
            let bootstrap = VulkanBootstrap.create(
                applicationName: "Nucleus Compositor",
                enableValidation: enableValidation)
        else {
            logRendererDrm("Vulkan instance bootstrap failed validation=\(enableValidation)")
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
                    logRendererDrm(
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
            logRendererDrm("no Vulkan device matched the selected DRM node")
            return nil
        }
        return CompositorRenderer(
            core: core, device: DrmDeviceLifetime(fileDescriptor: descriptor),
            ownedDescriptor: owned ? descriptor : nil)
    }

    /// Allocate a fresh non-zero IOSurface id for a new client surface.
    package func allocSurfaceId() -> UInt32 { core.allocSurfaceId() }

    // MARK: Client buffers

    @discardableResult
    package func registerSurfaceDmabuf(
        _ buffer: ImportedClientBuffer,
        acquire: DmaBufSyncPoint? = nil,
        release: DmaBufSyncPoint? = nil
    ) -> Bool {
        let id = buffer.iosurfaceID
        let acquireFenceFD: Int32
        if let acquire {
            guard let exported = exportSyncPoint(acquire) else { return false }
            acquireFenceFD = exported
        } else {
            acquireFenceFD = -1
        }
        let diagnostic = DiagnosticSyncFile(duplicating: acquireFenceFD)
        let presenterAcquireFenceFD = acquireFenceFD >= 0 ? dup(acquireFenceFD) : -1
        let previousRelease = pendingSurfaceReleaseSync[id]
        let imported = core.registerSurfaceTexture(
            iosurfaceID: id,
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
            if let release { signalSyncPoint(release) }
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

    @discardableResult
    package func registerSurfaceShm(
        iosurfaceID: UInt64,
        pixels: Span<UInt8>,
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        stride: UInt32
    ) -> Bool {
        let registered = core.registerSurfaceShm(
            iosurfaceID: iosurfaceID,
            pixels: pixels,
            width: width,
            height: height,
            drmFormat: drmFormat,
            stride: stride)
        if registered {
            pendingClientAcquireFenceDiagnostics[iosurfaceID] = nil
        }
        return registered
    }

    package func releaseSurfaceTexture(iosurfaceID: UInt64) {
        pendingClientAcquireFenceDiagnostics[iosurfaceID] = nil
        if let deferred = pendingSurfaceReleaseSync.removeValue(forKey: iosurfaceID) {
            retire(iosurfaceID, release: deferred)
        }
        presenter?.clientBufferReleased(iosurfaceID)
        core.releaseSurfaceTexture(iosurfaceID: iosurfaceID)
    }

    /// Release a replaced buffer of `iosurfaceID` once nothing references it:
    /// when its plane lets go, if a presenter scans it out, else when the core
    /// retires its image.
    private func retire(_ iosurfaceID: UInt64, release: DmaBufSyncPoint) {
        let tookOver =
            presenter?.takeOverRelease(of: iosurfaceID) { [weak self] in
                self?.signalSyncPoint(release)
                self?.onSurfaceBufferRetired?(iosurfaceID)
            } ?? false
        if tookOver {
            suppressedCompositeRetireNotifications[iosurfaceID, default: 0] += 1
        } else {
            retiredCompositeReleaseSync[iosurfaceID, default: []].append(release)
        }
    }

    /// Whether `iosurfaceID`'s current buffer carries an explicit release
    /// point, which direct scanout needs to hold it past composition.
    package func hasExplicitRelease(_ iosurfaceID: UInt64) -> Bool {
        pendingSurfaceReleaseSync[iosurfaceID] != nil
    }

    /// A presenter put `iosurfaceID`'s current buffer on a plane directly: no
    /// composition will wait on its acquire point.
    func noteScannedOutDirectly(_ iosurfaceID: UInt64) {
        pendingClientAcquireFenceDiagnostics[iosurfaceID] = nil
        core.discardPendingSurfaceAcquire(iosurfaceID: iosurfaceID)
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

    @discardableResult
    package func beginCaptureOutputBGRA(
        outputID: UInt64,
        sourceX: Int32 = 0,
        sourceY: Int32 = 0,
        sourceWidth: Int32 = 0,
        sourceHeight: Int32 = 0,
        completion: @escaping @MainActor (RenderCorePixelCapture?) -> Void
    ) -> UInt64? {
        core.beginCaptureOutputBGRA(
            outputID: outputID, sourceX: sourceX, sourceY: sourceY,
            sourceWidth: sourceWidth, sourceHeight: sourceHeight, completion: completion)
    }

    @discardableResult
    package func beginReadSurfaceTextureBGRA(
        iosurfaceID: UInt32,
        completion: @escaping @MainActor (RenderCorePixelCapture?) -> Void
    ) -> UInt64? {
        core.beginReadSurfaceTextureBGRA(
            iosurfaceID: UInt64(iosurfaceID), completion: completion)
    }

    @discardableResult
    package func beginCaptureOutputToDmabuf(
        outputID: UInt64,
        fd: Int32,
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        modifier: UInt64,
        planes: [DmaBufPlane],
        sourceX: Int32 = 0,
        sourceY: Int32 = 0,
        sourceWidth: Int32 = 0,
        sourceHeight: Int32 = 0,
        overlayCursor: Bool = false,
        completion: @escaping @MainActor (Bool) -> Void
    ) -> UInt64? {
        core.beginCaptureOutputToDmabuf(
            outputID: outputID, fd: fd, width: width, height: height,
            drmFormat: drmFormat, modifier: modifier, planes: planes,
            sourceX: sourceX, sourceY: sourceY,
            sourceWidth: sourceWidth, sourceHeight: sourceHeight,
            overlay: overlayCursor ? presenter?.captureOverlay(outputID: outputID) : nil,
            completion: completion)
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

    package func captureSurfaceSnapshot(iosurfaceID: UInt64) -> RenderCoreCapturedSnapshot? {
        core.captureSurfaceSnapshot(iosurfaceID: iosurfaceID)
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

    // MARK: Explicit synchronization

    package func importSyncobjTimeline(fd: Int32) -> UInt32? {
        guard let descriptor = device.availableFileDescriptor, fd >= 0 else { return nil }
        var handle: UInt32 = 0
        guard unsafe drmSyncobjFDToHandle(descriptor, fd, &handle) == 0, handle != 0
        else { return nil }
        return handle
    }

    package func destroySyncobjTimeline(handle: UInt32) {
        if let descriptor = device.availableFileDescriptor, handle != 0 {
            _ = drmSyncobjDestroy(descriptor, handle)
        }
    }

    private func exportSyncPoint(_ sync: DmaBufSyncPoint) -> Int32? {
        guard let descriptor = device.availableFileDescriptor, sync.handle != 0
        else { return nil }
        var temporary: UInt32 = 0
        guard unsafe drmSyncobjCreate(descriptor, 0, &temporary) == 0, temporary != 0
        else { return nil }
        defer { _ = drmSyncobjDestroy(descriptor, temporary) }
        guard drmSyncobjTransfer(descriptor, temporary, 0, sync.handle, sync.point, 0) == 0
        else { return nil }
        var fd: Int32 = -1
        guard unsafe drmSyncobjExportSyncFile(descriptor, temporary, &fd) == 0, fd >= 0
        else { return nil }
        return fd
    }

    func signalSyncPoint(_ sync: DmaBufSyncPoint) {
        guard let descriptor = device.availableFileDescriptor, sync.handle != 0 else { return }
        var handle = sync.handle
        var point = sync.point
        _ = unsafe drmSyncobjTimelineSignal(descriptor, &handle, &point, 1)
    }

    private func retiredCompositeBacking(iosurfaceID: UInt64) {
        if var releases = retiredCompositeReleaseSync[iosurfaceID], !releases.isEmpty {
            let release = releases.removeFirst()
            retiredCompositeReleaseSync[iosurfaceID] = releases.isEmpty ? nil : releases
            signalSyncPoint(release)
        }
        if let suppressed = suppressedCompositeRetireNotifications[iosurfaceID],
            suppressed > 0
        {
            suppressedCompositeRetireNotifications[iosurfaceID] =
                suppressed == 1 ? nil : suppressed - 1
            return
        }
        onSurfaceBufferRetired?(iosurfaceID)
    }

    // MARK: Teardown

    /// Wait for the device to finish every submission.
    package func waitForGpuIdle() { core.waitForGpuIdle() }

    /// Drop the core's render resources and release every client buffer the
    /// renderer still holds. The presenter has released its own images.
    package func shutdownRenderResources() {
        core.shutdownRenderResources()
        pendingClientAcquireFenceDiagnostics.removeAll()
        let pending = pendingSurfaceReleaseSync.values
        pendingSurfaceReleaseSync.removeAll()
        for release in pending { signalSyncPoint(release) }
        let retired = retiredCompositeReleaseSync.values.flatMap { $0 }
        retiredCompositeReleaseSync.removeAll()
        for release in retired { signalSyncPoint(release) }
    }

    /// End the Graphite context and the Vulkan device, then close a node the
    /// renderer opened.
    package func teardownDevice() {
        core.teardownDevice()
        if let descriptor = ownedDescriptor {
            device.revoke()
            close(descriptor)
            ownedDescriptor = nil
        }
    }
}
