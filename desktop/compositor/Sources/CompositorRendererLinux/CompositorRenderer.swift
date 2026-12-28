package import DmaBufLayout
package import NucleusGraphics
// The compositor's render device: the agnostic `RenderCore` over the Vulkan
// device a DRM node selects, the client buffers it samples once their fences
// signal, snapshots, and captures. Where a frame goes is a presenter's
// concern: `DRMScanoutPresenter` scans out to KMS connectors and
// `OffscreenPresenter` renders virtual outputs into offscreen targets, both
// over this renderer's core.
//
// Whoever creates a renderer owns it and alone calls it: the session's
// `RenderOwner` on a thread of its own, the virtual outputs' backend on the
// main actor.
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
internal import NucleusSynchronization
internal import PaintingVulkan
package import Renderer
package import RendererVulkan
import Tracy
internal import Vulkan
internal import VulkanC

/// What the renderer asks of the presenter that puts its frames on outputs.
protocol RendererPresenter: AnyObject {
    /// Retain this explicitly synchronized attachment for potential
    /// scanout.
    func clientBufferImported(
        _ buffer: ImportedClientBuffer, attachment: ClientAttachment, acquireFence: SyncFile)
    /// `clientSurfaceID`'s current buffer is replaced or the surface is gone.
    func clientBufferReleased(_ clientSurfaceID: UInt64)
    /// The client destroyed the buffer `identity` and nothing reads it: drop
    /// what was kept to scan it out.
    func clientBufferDestroyed(_ identity: AnyObject)
    /// A device replaced the lost one: draw through it from the next frame.
    /// Returns false when the outputs cannot be drawn through it.
    func deviceReplaced() -> Bool
}

/// One commit's release authority. Each independent reader holds this
/// object from admission through retirement. Losing a surface or cancelling
/// delivery cannot manufacture a completion. The renderer and a display can
/// each be the last reader, so `retired` runs on either's thread.
package final class ClientAttachment: Sendable {
    private let refused: @Sendable () -> Void
    private let retired: @Sendable () -> Void
    private let isRefused = Lock(false)

    /// `refused` runs once when a renderer cannot show the commit's buffer:
    /// it could not import it, or could not import it again on a device that
    /// replaced a lost one. It runs on that renderer's thread, before
    /// `retired`. Every GPU that shows the surface shares the attachment, so
    /// `retired` runs once the last of them let go.
    package init(
        refused: @escaping @Sendable () -> Void = {}, retired: @escaping @Sendable () -> Void
    ) {
        self.refused = refused
        self.retired = retired
    }

    /// Report that the renderer cannot show the buffer.
    func refuse() {
        let isFirst = isRefused.withLock { isRefused in
            defer { isRefused = true }
            return !isRefused
        }
        if isFirst { refused() }
    }

    deinit { retired() }
}

/// A client dma-buf as the renderer imported it.
package struct ImportedClientBuffer {
    /// The protocol owner's object for the buffer, which keeps its import
    /// between attachments while it lives.
    let identity: AnyObject
    /// The client charged for the buffer's imports.
    let client: UInt64
    package var clientSurfaceID: UInt64
    package var fd: Int32
    package var width: UInt32
    package var height: UInt32
    package var drmFormat: UInt32
    package var modifier: UInt64
    package var planes: [DmaBufPlane]
    /// The client surface's own generation of this content.
    package var content: UInt64
    /// How a YCbCr buffer encodes its colors.
    package var encoding: YCbCrEncoding

    package init(
        identity: AnyObject, client: UInt64,
        clientSurfaceID: UInt64, fd: Int32, width: UInt32, height: UInt32,
        drmFormat: UInt32, modifier: UInt64, planes: [DmaBufPlane], content: UInt64,
        encoding: YCbCrEncoding = .undeclared
    ) {
        self.identity = identity
        self.client = client
        self.clientSurfaceID = clientSurfaceID
        self.fd = fd
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
        self.content = content
        self.encoding = encoding
    }
}

/// A client surface's image that a GPU sampling its buffer copied into
/// linear host memory every GPU imports, for the GPUs that do not sample the
/// buffer's layout. It is the surface's content there until the client
/// commits a buffer they sample.
package final class CarriedClientImage: Sendable {
    package let clientSurfaceID: UInt64
    /// The surface's generation of the buffer it was copied from.
    package let content: UInt64
    let image: ExportedDmaBufImage
    /// Signals once the copy completed.
    let ready: SyncFile

    init(clientSurfaceID: UInt64, content: UInt64, image: ExportedDmaBufImage, ready: SyncFile) {
        self.clientSurfaceID = clientSurfaceID
        self.content = content
        self.image = image
        self.ready = ready
    }
}

/// What the desktop tells clients of a render device, fixed while the
/// renderer lives.
package struct RenderDeviceIdentity: Sendable {
    /// The render node's `dev_t`, which names it to clients.
    package let nodeID: UInt64
    /// The client buffer layouts the renderer samples.
    package let sampledFormats: [DmaBufFormatModifier]
    /// The device and its driver, as session evidence.
    package let description: String
}

@safe package final class CompositorRenderer {
    let core: RenderCore<VulkanRenderGPU>
    /// The render node of the renderer's GPU.
    let device: DrmDeviceLifetime
    package let identity: RenderDeviceIdentity
    /// Whether the device validates every call, as its replacements do.
    private let enableValidation: Bool
    /// Hears once that the GPU stopped finishing work and reported no loss.
    /// The renderer failed every copy and read and refuses new ones from then
    /// on. Nothing that work uses can be released, and a wait for the device
    /// may never return, so only the end of the process gives it up.
    package var onStall: (() -> Void)?
    /// Hears once that the GPU device is lost and is not replaced: the device
    /// was lost too often, or its replacement failed. The renderer stopped
    /// using it, failed every copy and admits no frame from then on.
    package var onDeviceLost: (() -> Void)?
    weak var presenter: (any RendererPresenter)?

    /// A device lost this many times within `replacementWindow` is not
    /// replaced again.
    static let maximumReplacements = 3
    static let replacementWindow: Duration = .seconds(60)
    /// When the recent replacements of a lost device began, oldest first.
    private var replacements: [ContinuousClock.Instant] = []
    /// Whether a lost device was left unreplaced.
    private var stopped = false

    /// What a client surface shows: a buffer with the attachment that keeps
    /// its release authority and the fence its client signals when done
    /// drawing, the newest upload, whose staging holds the whole image, or
    /// the image another GPU carried of a buffer this one does not sample.
    /// The core holds it only while an output of this renderer shows the
    /// surface, and a device replacing a lost one holds it again.
    private enum ShownContent {
        case buffer(ImportedClientBuffer, ClientAttachment, acquire: SyncFile?)
        case upload(ClientUpload, content: UInt64)
        case carried(CarriedClientImage)

        /// The surface's generation of the content.
        var content: UInt64 {
            switch self {
            case .buffer(let buffer, _, _): buffer.content
            case .upload(_, let content): content
            case .carried(let image): image.content
            }
        }
    }
    /// By client surface.
    private var shownContents: [UInt64: ShownContent] = [:]
    /// The client surfaces whose newest content the core holds.
    private var heldSurfaces: Set<UInt64> = []
    /// The client surfaces each output's latest frame drew, by the output.
    private var drawnSurfaces: [UInt64: Set<UInt64>] = [:]

    /// What clients did to their surfaces while a frame was prepared, in the
    /// order they did it.
    ///
    /// A frame shows its clients as they were when it was asked for, which is
    /// what the desktop answers them for. So a change waits until every frame
    /// asked for before it is drawn, unless a frame asked for after it or
    /// another reader needs its surface first.
    private var clientChanges: [ClientChange] = []
    private var clientChangeCount: UInt64 = 0
    /// How many changes had come when each output's frame in preparation was
    /// asked for.
    private var claimedChanges: [UInt64: UInt64] = [:]

    private struct ClientChange {
        let clientSurfaceID: UInt64
        let order: UInt64
        let apply: (CompositorRenderer) -> Void
    }

    /// Adjust the colors `outputID` shows, from its next frame.
    package func setColorAdjustment(_ adjustment: OutputColorAdjustment, outputID: UInt64) {
        core.setColorAdjustment(outputID: outputID, adjustment)
    }

    /// The acquire fences of the buffers the core shows next, for traces.
    private var pendingClientAcquires: [UInt64: SyncFile] = [:]

    /// Whether the renderer samples linear client buffers alone; see
    /// `DisplayGPU.samplesLinearOnly`.
    private let samplesLinearOnly: Bool

    private init(
        core: RenderCore<VulkanRenderGPU>, device: DrmDeviceLifetime, nodeID: UInt64,
        enableValidation: Bool, samplesLinearOnly: Bool
    ) {
        self.core = core
        self.device = device
        self.enableValidation = enableValidation
        self.samplesLinearOnly = samplesLinearOnly
        identity = RenderDeviceIdentity(
            nodeID: nodeID,
            sampledFormats: Self.sampledFormats(of: core, linearOnly: samplesLinearOnly),
            description: String(describing: core.gpu.deviceIdentity))
        core.clientContentSource = self
    }

    /// The client buffer layouts `core`'s device samples, or the linear ones
    /// among them.
    private static func sampledFormats(
        of core: RenderCore<VulkanRenderGPU>, linearOnly: Bool
    ) -> [DmaBufFormatModifier] {
        let sampled = core.dmabufSupportedFormats()
        return linearOnly ? sampled.filter { $0.modifier == drmFormatModLinear } : sampled
    }

    /// Bring up the render device of the DRM render node at `path`, which the
    /// renderer opens and closes. What `makeComposer` makes draws its frames;
    /// see `RenderCore.create`.
    package static func create(
        renderNode path: String,
        enableValidation: Bool,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink,
        makeComposer: @escaping RenderCore<VulkanRenderGPU>.ComposerMaker = {
            VulkanFrameComposer($0, $1)
        }
    ) -> CompositorRenderer? {
        create(
            renderNode: path, enableValidation: enableValidation, samplesLinearOnly: false,
            resourceHost: resourceHost, asyncRenderWakeSink: asyncRenderWakeSink,
            makeComposer: makeComposer)
    }

    /// Bring up the render device of the DRM render node at `path`, sampling
    /// linear client buffers alone where `samplesLinearOnly` says so.
    static func create(
        renderNode path: String,
        enableValidation: Bool,
        samplesLinearOnly: Bool,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink,
        makeComposer: @escaping RenderCore<VulkanRenderGPU>.ComposerMaker = {
            VulkanFrameComposer($0, $1)
        }
    ) -> CompositorRenderer? {
        guard let device = DrmDeviceLifetime(openingNode: path) else { return nil }
        return create(
            device: device, enableValidation: enableValidation,
            samplesLinearOnly: samplesLinearOnly,
            resourceHost: resourceHost, asyncRenderWakeSink: asyncRenderWakeSink,
            makeComposer: makeComposer)
    }

    private static func create(
        device: DrmDeviceLifetime,
        enableValidation: Bool,
        samplesLinearOnly: Bool,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink,
        makeComposer: @escaping RenderCore<VulkanRenderGPU>.ComposerMaker
    ) -> CompositorRenderer? {
        var deviceStat = stat()
        guard unsafe fstat(device.fileDescriptor, &deviceStat) == 0
        else { return nil }
        let deviceID = UInt64(deviceStat.st_rdev)
        let node = majorMinor(deviceID)
        rendererDrmLog.info(
            "selecting Vulkan device matching DRM node \(node.major):\(node.minor) "
                + "validation=\(enableValidation)")
        guard let bootstrap = bootstrap(enableValidation: enableValidation) else { return nil }
        guard
            let core = RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap, qualification: qualification(matching: deviceID),
                resourceHost: resourceHost, asyncRenderWakeSink: asyncRenderWakeSink,
                makeComposer: makeComposer)
        else {
            rendererDrmLog.error("no Vulkan device matched the selected DRM node")
            return nil
        }
        return CompositorRenderer(
            core: core, device: device, nodeID: deviceID, enableValidation: enableValidation,
            samplesLinearOnly: samplesLinearOnly)
    }

    /// The node `deviceID` as its major and minor numbers.
    private static func majorMinor(_ deviceID: UInt64) -> (major: Int64, minor: Int64) {
        (
            Int64(((deviceID >> 8) & 0xfff) | ((deviceID >> 32) & ~0xfff)),
            Int64((deviceID & 0xff) | ((deviceID >> 12) & ~0xff))
        )
    }

    private static func bootstrap(enableValidation: Bool) -> VulkanBootstrap? {
        guard
            let bootstrap = VulkanBootstrap.create(
                applicationName: "Nucleus Compositor", pipelineCache: .user(),
                presentation: .dmaBuf,
                enableValidation: enableValidation)
        else {
            rendererDrmLog.error("Vulkan instance bootstrap failed validation=\(enableValidation)")
            return nil
        }
        return bootstrap
    }

    /// Admits the Vulkan device of the DRM node `deviceID`.
    private static func qualification(
        matching deviceID: UInt64
    ) -> VulkanPresentationQualification {
        let target = majorMinor(deviceID)
        return unsafe .platformProbe { getProperties, physicalDevice, _ in
            let drm = unsafe vulkanDRMProperties(physicalDevice, query: getProperties)
            let hasPrimary = unsafe drm.hasPrimary != 0
            let hasRender = unsafe drm.hasRender != 0
            let primary = unsafe (drm.primaryMajor, drm.primaryMinor)
            let render = unsafe (drm.renderMajor, drm.renderMinor)
            let matches =
                (hasPrimary && primary == (target.major, target.minor))
                || (hasRender && render == (target.major, target.minor))
            rendererDrmLog.debug(
                "Vulkan candidate primary="
                    + "\(hasPrimary ? "\(primary.0):\(primary.1)" : "none") "
                    + "render=\(hasRender ? "\(render.0):\(render.1)" : "none") "
                    + "match=\(matches)")
            return matches
        }
    }

    // MARK: Device loss

    /// Replace the device if it was lost. A new device on the same node
    /// takes its place, every client surface shows its content again and the
    /// presenter draws through the new device: no client commits again, and
    /// every attachment keeps its release authority. A device lost more than
    /// `maximumReplacements` times within `replacementWindow`, or one whose
    /// replacement fails, stays lost, and `onDeviceLost` hears of it. The
    /// memory clients are staged in and displays read outlives the lost
    /// device, which goes once its own imports of that memory do.
    package func recoverIfLost() {
        guard !stopped, core.checkForDeviceLoss() else { return }
        core.gpu.device.markLost()
        let now = ContinuousClock.now
        replacements.removeAll { $0.duration(to: now) > Self.replacementWindow }
        guard replacements.count < Self.maximumReplacements else {
            return stop("render device lost \(replacements.count + 1) times within a minute")
        }
        replacements.append(now)
        guard replaceDevice() else { return stop("render device could not be replaced") }
    }

    private func replaceDevice() -> Bool {
        let zone = Trace.beginZone("renderer.device_replacement")
        defer { zone.end() }
        guard let bootstrap = Self.bootstrap(enableValidation: enableValidation),
            core.replaceLostDevice(
                bootstrap: bootstrap, qualification: Self.qualification(matching: identity.nodeID))
        else { return false }
        // Clients chose their buffers' layouts from what the lost device
        // sampled.
        let sampled = Self.sampledFormats(of: core, linearOnly: samplesLinearOnly)
        guard sampled.count == identity.sampledFormats.count,
            sampled.allSatisfy(identity.sampledFormats.contains)
        else {
            rendererDrmLog.error("the replacement device samples other client layouts")
            return false
        }
        let held = heldSurfaces
        heldSurfaces = []
        for clientSurfaceID in held {
            hold(clientSurfaceID)
        }
        settleClientChanges()
        return presenter?.deviceReplaced() ?? true
    }

    /// Have the core hold `clientSurfaceID`'s newest content in full.
    /// Content that cannot be shown leaves its surface empty until its
    /// client commits again.
    private func hold(_ clientSurfaceID: UInt64) {
        switch shownContents[clientSurfaceID] {
        case nil:
            return
        case .buffer(let buffer, let attachment, let acquire):
            // A fence that signaled an error leaves the buffer half drawn.
            guard acquire?.signaledError != true,
                importSurfaceDmabuf(
                    buffer, attachment: attachment, acquireFence: acquire?.fileDescriptor)
            else {
                rendererDrmLog.error(
                    "surface \(clientSurfaceID): its buffer could not be shown")
                attachment.refuse()
                forgetContent(of: clientSurfaceID)
                return
            }
        case .upload(let upload, let content):
            pendingClientAcquires[clientSurfaceID] = nil
            presenter?.clientBufferReleased(clientSurfaceID)
            core.registerClientUpload(
                clientSurfaceID: clientSurfaceID, upload: upload.everyRow, content: content)
        case .carried(let carried):
            // The frame that first samples it waits for the copy.
            let ready = fcntl(carried.ready.fileDescriptor, F_DUPFD_CLOEXEC, 0)
            let image = carried.image
            guard ready >= 0,
                core.registerSurfaceTexture(
                    clientSurfaceID: clientSurfaceID, fd: image.fileDescriptor,
                    width: image.width, height: image.height, drmFormat: image.drmFormat,
                    modifier: image.modifier, planes: image.planes,
                    contentGeneration: core.freshContentGeneration(), acquireFenceFd: ready,
                    retaining: carried, content: carried.content)
            else {
                rendererDrmLog.error(
                    "surface \(clientSurfaceID): its carried image could not be shown")
                forgetContent(of: clientSurfaceID)
                return
            }
            pendingClientAcquires[clientSurfaceID] = nil
            // Only composition shows it.
            presenter?.clientBufferReleased(clientSurfaceID)
        }
        heldSurfaces.insert(clientSurfaceID)
    }

    /// Have the core let go of what it holds of `clientSurfaceID`, which no
    /// output of this renderer shows, and keep only its newest content.
    private func letGo(_ clientSurfaceID: UInt64) {
        guard heldSurfaces.remove(clientSurfaceID) != nil else { return }
        pendingClientAcquires[clientSurfaceID] = nil
        presenter?.clientBufferReleased(clientSurfaceID)
        core.evictClientSurfaceContent(clientSurfaceID: clientSurfaceID)
    }

    /// Whether an output's latest frame drew `clientSurfaceID`.
    private func isDrawn(_ clientSurfaceID: UInt64) -> Bool {
        drawnSurfaces.values.contains { $0.contains(clientSurfaceID) }
    }

    /// `outputID` is gone: its frames draw nothing any more.
    func forgetDrawnSurfaces(of outputID: UInt64) {
        drawnSurfaces[outputID] = nil
        settleClientChanges()
    }

    // MARK: Changes during preparation

    /// Do `change` to `clientSurfaceID`, once no frame in preparation still
    /// shows the surface without it.
    private func change(
        _ clientSurfaceID: UInt64, _ change: @escaping (CompositorRenderer) -> Void
    ) {
        settleClientChanges()
        guard core.preparesFrame else { return change(self) }
        clientChangeCount += 1
        clientChanges.append(
            ClientChange(
                clientSurfaceID: clientSurfaceID, order: clientChangeCount, apply: change))
    }

    /// `outputID`'s frame is being prepared, and shows what clients did up to
    /// now.
    func noteClaim(outputID: UInt64) { claimedChanges[outputID] = clientChangeCount }

    /// Do the changes no frame in preparation is older than.
    func settleClientChanges() {
        guard !clientChanges.isEmpty else { return }
        claimedChanges = claimedChanges.filter { core.preparesFrame(outputID: $0.key) }
        let oldest = claimedChanges.values.min() ?? .max
        applyClientChanges { $0.order <= oldest }
    }

    private func applyClientChanges(where isDue: (ClientChange) -> Bool) {
        let due = clientChanges.filter(isDue)
        guard !due.isEmpty else { return }
        clientChanges.removeAll(where: isDue)
        for change in due { change.apply(self) }
    }

    private func stop(_ reason: String) {
        stopped = true
        rendererDrmLog.error("\(reason); stopping")
        onDeviceLost.take()?()
    }

    // MARK: Client buffers

    /// Show `buffer` from the next frame, once `acquireFence` signals when its
    /// client synchronizes explicitly. The caller keeps the fence. The
    /// renderer imports the buffer once a frame of its own outputs draws the
    /// surface: at once when the last one did. A buffer in a layout the
    /// renderer does not sample leaves the surface showing the image another
    /// GPU carried here, or without content until one is. One the renderer
    /// cannot import, now or when a frame first draws it, the attachment
    /// refuses, and the surface is left without content.
    package func registerSurfaceDmabuf(
        _ buffer: ImportedClientBuffer, attachment: ClientAttachment, acquireFence: Int32?
    ) {
        settleClientChanges()
        guard core.preparesFrame else {
            return showDmabuf(buffer, attachment: attachment, acquireFence: acquireFence)
        }
        var acquire: SyncFile?
        if let acquireFence {
            acquire = SyncFile(duplicating: acquireFence)
            // Read without its fence, the buffer could show half drawn.
            guard acquire != nil else {
                attachment.refuse()
                return releaseSurfaceTexture(clientSurfaceID: buffer.clientSurfaceID)
            }
        }
        change(buffer.clientSurfaceID) { [acquire] renderer in
            renderer.showDmabuf(
                buffer, attachment: attachment, acquireFence: acquire?.fileDescriptor)
        }
    }

    private func showDmabuf(
        _ buffer: ImportedClientBuffer, attachment: ClientAttachment, acquireFence: Int32?
    ) {
        let id = buffer.clientSurfaceID
        guard samples(buffer.drmFormat, buffer.modifier) else {
            if case .carried = shownContents[id] { return }
            letGo(id)
            shownContents[id] = nil
            return
        }
        guard isDrawn(id) else {
            letGo(id)
            var acquire: SyncFile?
            if let acquireFence {
                acquire = SyncFile(duplicating: acquireFence)
                // Read without its fence, the buffer could show half drawn.
                guard acquire != nil else {
                    attachment.refuse()
                    return forgetContent(of: id)
                }
            }
            shownContents[id] = .buffer(buffer, attachment, acquire: acquire)
            return
        }
        let imported = importSurfaceDmabuf(
            buffer, attachment: attachment, acquireFence: acquireFence)
        if Trace.enabled { Trace.plot("frame.imported", UInt64(imported ? 1 : 0)) }
        if imported {
            heldSurfaces.insert(id)
        } else {
            attachment.refuse()
            forgetContent(of: id)
        }
    }

    /// Whether the renderer samples client buffers of `drmFormat` laid out
    /// as `modifier` says.
    private func samples(_ drmFormat: UInt32, _ modifier: UInt64) -> Bool {
        identity.sampledFormats.contains { $0.format == drmFormat && $0.modifier == modifier }
    }

    private func importSurfaceDmabuf(
        _ buffer: ImportedClientBuffer, attachment: ClientAttachment, acquireFence: Int32?
    ) -> Bool {
        let id = buffer.clientSurfaceID
        var acquire: SyncFile?
        // The core consumes the descriptor it waits on.
        var consumed: Int32 = -1
        if let acquireFence {
            acquire = SyncFile(duplicating: acquireFence)
            consumed = fcntl(acquireFence, F_DUPFD_CLOEXEC, 0)
            // Read without its fence, the buffer could show half drawn.
            guard acquire != nil, consumed >= 0 else {
                if consumed >= 0 { close(consumed) }
                return false
            }
        }
        guard
            core.registerSurfaceTexture(
                clientSurfaceID: id, fd: buffer.fd, width: buffer.width, height: buffer.height,
                drmFormat: buffer.drmFormat, modifier: buffer.modifier, planes: buffer.planes,
                contentGeneration: core.freshContentGeneration(), acquireFenceFd: consumed,
                retaining: attachment, bufferIdentity: buffer.identity, client: buffer.client,
                content: buffer.content, encoding: buffer.encoding)
        else {
            // The device that replaces a lost one shows it.
            guard core.isDeviceLost, !stopped else { return false }
            shownContents[id] = .buffer(buffer, attachment, acquire: acquire)
            return true
        }
        pendingClientAcquires[id] = acquire
        shownContents[id] = .buffer(buffer, attachment, acquire: acquire)
        if let acquire {
            presenter?.clientBufferImported(
                buffer, attachment: attachment, acquireFence: acquire)
        } else {
            // An implicit attachment can only be composed. Discard the
            // previous plane candidate.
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
    /// the next frame. The renderer transfers it once an output of its own
    /// shows the surface.
    package func registerClientUpload(
        clientSurfaceID: UInt64, upload: ClientUpload, content: UInt64
    ) {
        change(clientSurfaceID) {
            $0.showUpload(upload, of: clientSurfaceID, content: content)
        }
    }

    private func showUpload(_ upload: ClientUpload, of clientSurfaceID: UInt64, content: UInt64) {
        shownContents[clientSurfaceID] = .upload(upload, content: content)
        guard isDrawn(clientSurfaceID) else { return letGo(clientSurfaceID) }
        guard heldSurfaces.contains(clientSurfaceID) else { return hold(clientSurfaceID) }
        pendingClientAcquires[clientSurfaceID] = nil
        presenter?.clientBufferReleased(clientSurfaceID)
        // The texture holds every image uploaded before, which the rows
        // update.
        core.registerClientUpload(
            clientSurfaceID: clientSurfaceID, upload: upload, content: content)
    }

    /// Read `clientSurfaceID`'s buffers in `space`; nil reads them as sRGB.
    /// One the renderer cannot convert from reads as sRGB, and a fullscreen
    /// buffer then scans out only on an output that shows its space as it is.
    package func setClientSurfaceColor(clientSurfaceID: UInt64, _ color: SurfaceColor?) {
        change(clientSurfaceID) {
            $0.core.setClientSurfaceColor(clientSurfaceID: clientSurfaceID, color)
        }
    }

    /// Decode the YCbCr buffer `clientSurfaceID` shows as `encoding`.
    package func setClientSurfaceEncoding(clientSurfaceID: UInt64, _ encoding: YCbCrEncoding) {
        change(clientSurfaceID) { $0.showBuffer(of: clientSurfaceID, as: encoding) }
    }

    private func showBuffer(of clientSurfaceID: UInt64, as encoding: YCbCrEncoding) {
        guard
            case .buffer(var buffer, let attachment, let acquire) = shownContents[clientSurfaceID],
            buffer.encoding != encoding
        else { return }
        buffer.encoding = encoding
        shownContents[clientSurfaceID] = .buffer(buffer, attachment, acquire: acquire)
        if heldSurfaces.contains(clientSurfaceID) { hold(clientSurfaceID) }
    }

    /// How a YCbCr buffer `clientSurfaceID` shows encodes its colors.
    func clientSurfaceEncoding(_ clientSurfaceID: UInt64) -> YCbCrEncoding {
        guard case .buffer(let buffer, _, _) = shownContents[clientSurfaceID] else {
            return .undeclared
        }
        return buffer.encoding
    }

    /// `clientSurfaceID` shows nothing any more.
    package func releaseSurfaceTexture(clientSurfaceID: UInt64) {
        change(clientSurfaceID) { $0.forgetContent(of: clientSurfaceID) }
    }

    private func forgetContent(of clientSurfaceID: UInt64) {
        pendingClientAcquires[clientSurfaceID] = nil
        shownContents[clientSurfaceID] = nil
        heldSurfaces.remove(clientSurfaceID)
        presenter?.clientBufferReleased(clientSurfaceID)
        core.releaseSurfaceTexture(clientSurfaceID: clientSurfaceID)
    }

    /// The display uses its own acquire. A future GPU reader can still
    /// require the import's wait after scanout.
    func noteScannedOutDirectly(_ clientSurfaceID: UInt64) {
        pendingClientAcquires[clientSurfaceID] = nil
    }

    /// The acquire fences of the surfaces the last frame waited on.
    func takeClientAcquires(for surfaceIDs: [UInt64]) -> [SyncFile] {
        surfaceIDs.compactMap { pendingClientAcquires.removeValue(forKey: $0) }
    }

    /// Whether the device can show the buffer `identity`: a buffer in a
    /// layout it samples that it imports. It keeps a successful import,
    /// charged to `client`, for the first attachment.
    package func canImportSurfaceDmabuf(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane], identity: AnyObject, client: UInt64
    ) -> Bool {
        guard samples(drmFormat, modifier) else { return false }
        return core.canImportSurfaceDmaBuf(
            fd: fd, width: width, height: height, drmFormat: drmFormat,
            modifier: modifier, planes: planes, buffer: identity, client: client)
    }

    /// Close what the device imported for the buffer `identity`, which its
    /// client destroyed and nothing reads.
    package func releaseClientImports(of identity: AnyObject) {
        core.gpu.releaseClientImports(of: identity)
        presenter?.clientBufferDestroyed(identity)
    }

    // MARK: Carried images

    /// Copy `clientSurfaceID`'s newest buffer, of generation `content`, into
    /// memory a GPU that does not sample its layout reads, once its client
    /// finished drawing it. The copy keeps the buffer's attachment until it
    /// completes. Nil when the surface's newest content here is no such
    /// buffer, or the device cannot copy it.
    package func carryClientContent(
        clientSurfaceID: UInt64, content: UInt64
    ) -> CarriedClientImage? {
        applyClientChanges { $0.clientSurfaceID == clientSurfaceID }
        guard !stopped, !core.isDeviceLost,
            case .buffer(let buffer, let attachment, let acquire) = shownContents[clientSurfaceID],
            buffer.content == content
        else { return nil }
        // The copy consumes its own descriptor of the fence.
        var fence: Int32 = -1
        if let acquire {
            fence = fcntl(acquire.fileDescriptor, F_DUPFD_CLOEXEC, 0)
            guard fence >= 0 else { return nil }
        }
        let zone = Trace.beginZone("renderer.carry")
        defer { zone.end() }
        // The shown content keeps the buffer's descriptors open.
        guard
            let carried = core.gpu.carryClientImage(
                fd: buffer.fd, width: buffer.width, height: buffer.height,
                drmFormat: buffer.drmFormat, modifier: buffer.modifier, planes: buffer.planes,
                acquireFence: fence, retaining: attachment)
        else {
            rendererDrmLog.error(
                "surface \(clientSurfaceID): its buffer could not be carried to another GPU")
            return nil
        }
        return CarriedClientImage(
            clientSurfaceID: clientSurfaceID, content: content, image: carried.image,
            ready: SyncFile(adopting: carried.ready))
    }

    /// Show `image` as its surface's content until the client commits a
    /// buffer this renderer samples. An image no newer than the content the
    /// surface shows here is dropped.
    package func showCarriedImage(_ image: CarriedClientImage) {
        change(image.clientSurfaceID) { $0.show(image) }
    }

    private func show(_ image: CarriedClientImage) {
        let id = image.clientSurfaceID
        if let shown = shownContents[id], shown.content >= image.content { return }
        shownContents[id] = .carried(image)
        guard isDrawn(id) else { return letGo(id) }
        hold(id)
    }

    // MARK: Captures and snapshots

    /// Copy `request.outputID`'s next frame; see `RenderCore.requestFrameCopy`.
    package func requestFrameCopy(
        _ id: UInt64, _ request: FrameCopyRequest<VulkanFrameTarget>,
        completion: @escaping (FrameCopyOutcome) -> Void
    ) -> Bool {
        core.requestFrameCopy(id, request, completion: completion)
    }

    /// Drop the completion of the copy `id`; see `RenderCore.cancelFrameCopy`.
    package func cancelFrameCopy(_ id: UInt64) { core.cancelFrameCopy(id) }

    /// Draw layers of the adopted `publication` into a copy; see
    /// `RenderCore.copyLayers`.
    package func copyLayers(
        _ id: UInt64, _ request: LayerCopyRequest<VulkanFrameTarget>,
        adopted publication: ScenePublication,
        completion: @escaping (FrameCopyOutcome) -> Void
    ) -> Bool {
        core.copyLayers(id, request, adopted: publication, completion: completion)
    }

    /// Make a copy waiting for a change take its output's next frame; see
    /// `RenderCore.releaseWaitingFrameCopy`.
    package func releaseWaitingFrameCopy(_ id: UInt64, cursor: OutputCursor?) {
        core.releaseWaitingFrameCopy(id, cursor: cursor)
    }

    /// Copy what `request.outputID` shows now; see `RenderCore.copyShownFrame`.
    package func copyShownFrame(
        _ id: UInt64, _ request: FrameCopyRequest<VulkanFrameTarget>,
        completion: @escaping (FrameCopyOutcome) -> Void
    ) -> Bool {
        core.copyShownFrame(id, request, completion: completion)
    }

    /// Import a client DMA-BUF as a frame copy's destination; nil when it
    /// cannot be a render target. The import of `identity`, charged to
    /// `client`, stays for the buffer's next capture.
    package func frameCopyTarget(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane], identity: AnyObject, client: UInt64, holdingFrame: Bool = false
    ) -> FrameCopyDestination<VulkanFrameTarget>? {
        core.frameCopyTarget(
            fd: fd, width: width, height: height, drmFormat: drmFormat, modifier: modifier,
            planes: planes, buffer: identity, client: client, holdingFrame: holdingFrame)
    }

    /// Read back what `clientSurfaceID` shows; see
    /// `RenderCore.beginReadSurfaceTextureBGRA`.
    package func beginReadSurfaceTextureBGRA(
        _ id: UInt64, clientSurfaceID: UInt32,
        completion: @escaping (RenderCorePixelCapture?) -> Void
    ) -> Bool {
        core.beginReadSurfaceTextureBGRA(
            id, clientSurfaceID: UInt64(clientSurfaceID), completion: completion)
    }

    /// Drop the completion of the read `id`.
    package func cancelReadSurface(_ id: UInt64) { core.cancelCapture(id) }

    /// Fill `snapshot` with what `clientSurfaceID` shows now; see
    /// `RenderCore.captureSurfaceSnapshot`.
    package func captureSurfaceSnapshot(
        _ snapshot: SnapshotHandle, of clientSurfaceID: UInt32
    ) -> Bool {
        core.captureSurfaceSnapshot(snapshot, of: UInt64(clientSurfaceID))
    }

    // MARK: Frames

    /// Take `publication` as what frames show from now on; see
    /// `RenderCore.adopt`.
    package func adopt(_ publication: ScenePublication) { core.adopt(publication) }

    /// The store had no room for a publication; see
    /// `RenderCore.releaseSceneBaseline`.
    package func releaseSceneBaseline() { core.releaseSceneBaseline() }

    // MARK: GPU

    /// How long until `pollGpuWork` next has something to look for; nil while
    /// nothing waits on the GPU or to be released. Direct-to-direct flips,
    /// disconnects and late copies can retire imports without another composed
    /// frame to notice that the GPU is done with them, and the last layer to
    /// show a snapshot can go without one either. Work the GPU never finishes
    /// stalls the device by its deadline, with no frame to notice.
    package var gpuWorkPollDelay: UInt64? {
        if core.hasRetiredSnapshots { return 0 }
        let delays = [
            core.workPollDelay, core.gpu.hasRetiringClientImages ? 16_000_000 : nil,
            core.stallCheckDelay,
        ]
        return delays.compactMap(\.self).min()
    }

    /// Complete the copies and reads the GPU finished, and release the client
    /// images it no longer reads and the snapshots nothing shows. Work left
    /// unfinished too long stalls the device, which `onStall` hears.
    package func pollGpuWork() {
        core.releaseRetiredSnapshots()
        core.pollWork()
        if core.gpu.hasRetiringClientImages {
            core.releaseRetiredGpuResources()
        }
        core.detectStall()
        if core.isStalled { onStall.take()?() }
        recoverIfLost()
    }

    // MARK: Client imports

    /// What the device did to show client DMA-BUFs, as running totals.
    package var clientImports: ClientImportCounts { core.gpu.clientImports }

    /// Plot, inside a request's span, the import work it did since `before`.
    package func traceClientImports(since before: ClientImportCounts) {
        guard Trace.enabled else { return }
        let after = core.gpu.clientImports
        Trace.plot(
            "frame.created",
            (after.imports &- before.imports) &+ (after.probes &- before.probes)
                &+ (after.captureImports &- before.captureImports))
        Trace.plot(
            "frame.reused",
            (after.reuses &- before.reuses) &+ (after.captureReuses &- before.captureReuses))
        Trace.plot("frame.wrapped", after.wraps &- before.wraps)
        Trace.plot("frame.duplicates", after.duplicates &- before.duplicates)
    }

    /// The machine is short of memory: let go of every image that can be drawn
    /// again and that the GPU no longer reads.
    package func relieveMemory() { core.relieveMemory() }

    /// Wait for the device to finish every submission.
    package func waitForGpuIdle() { core.waitForGpuIdle() }
}

extension CompositorRenderer: ClientContentSource {
    /// An output's frame, or a read of one surface or window, reads these
    /// surfaces: the core takes the newest content of each it does not hold.
    /// A surface an output's frame draws stays held, and takes each later
    /// commit as it comes, until a frame of none of the renderer's outputs
    /// draws it.
    package func provideClientContent(_ clientSurfaceIDs: [UInt64], forOutput outputID: UInt64?) {
        // A frame in preparation takes what came before it was asked for, and
        // every other reader all there is.
        let limit =
            outputID.flatMap { core.preparesFrame(outputID: $0) ? claimedChanges[$0] : nil } ?? .max
        applyClientChanges {
            $0.order <= limit && clientSurfaceIDs.contains($0.clientSurfaceID)
        }
        if let outputID { drawnSurfaces[outputID] = Set(clientSurfaceIDs) }
        for clientSurfaceID in clientSurfaceIDs where !heldSurfaces.contains(clientSurfaceID) {
            hold(clientSurfaceID)
        }
    }
}
