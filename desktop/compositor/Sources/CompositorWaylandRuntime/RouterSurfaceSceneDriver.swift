internal import NucleusRendering
internal import DmaBufLayout
// The surface-import / scene-publish half of the router's window driving, split out
// of RouterWindowDriver (which keeps the xdg-shell configure / window-model adapter).
//
// A commit imports the retained SHM snapshot or DMA-BUF planes through
// the server's typed render service. State-only commits republish the retained content without
// touching client memory. A subsurface/popup composites within its parent's scene,
// a window/root surface publishes to its own backing layer, and a zwlr layer
// surface is authored as its own output-anchored model window from the map commit.
// This concern is nearly state-disjoint from the configure/model half: it never
// touches the toplevel→WindowID table, resolving windows only through the O(1)
// surface-object-id index.
//
// RouterWindowDriver owns an instance of this and forwards its two
// SurfaceSceneDelegate calls here; `WlCompositor.sceneDelegate` stays wired to
// RouterWindowDriver.

import Glibc
internal import CompositorServer
internal import CompositorWindowManager
import NucleusDiagnostics
import Tracy
internal import NucleusGraphics
internal import Layers
import RenderModel
import WaylandServer

private extension WaylandShmMetadata {
    var renderFormat: ClientPixelFormat? {
        switch format {
        case 0, DrmFourcc.argb8888: .premultipliedBGRA
        case 1, DrmFourcc.xrgb8888: .opaqueBGRX
        default: nil
        }
    }
}

/// Renderer staging as the memory the display copies a client image into,
/// so the renderer transfers the image from where the copier wrote it.
@MainActor
final class RendererShmStorage: WaylandShmStorage {
    let staging: any ClientStaging

    init(_ staging: any ClientStaging) { self.staging = staging }

    var descriptor: Int32 { staging.descriptor }
}

extension WaylandShmSnapshot {
    /// The image as an upload of the rows that differ from `base`, the
    /// attachment whose image the renderer's texture holds, or of every row
    /// when that is unknown. Nil when the image is not in renderer staging
    /// or not in a format the renderer transfers. The upload keeps the
    /// snapshot, and so its storage, until the transfer completes.
    ///
    /// The renderer transfers rows that start on a pixel. An image whose
    /// stride leaves them elsewhere is packed, whole, into staging from
    /// `makeStaging`, which the upload then keeps in the snapshot's place.
    func renderUpload(
        since base: WaylandShmUpdate.Generation?, receipt: ClientUploadReceipt,
        makeStaging: (_ byteCount: Int) -> (any ClientStaging)?
    ) -> ClientUpload? {
        guard let format = metadata.renderFormat,
            let storage = storage as? RendererShmStorage
        else { return nil }
        guard !metadata.stride.isMultiple(of: 4) else {
            return ClientUpload(
                staging: storage.staging, width: metadata.width, height: metadata.height,
                stride: metadata.stride, format: format, rows: rows(since: base), lease: self,
                receipt: receipt)
        }
        let rowBytes = metadata.width * 4
        let byteCount = rowBytes * metadata.height
        guard let packed = makeStaging(byteCount) else { return nil }
        let mapped = unsafe mmap(nil, byteCount, PROT_WRITE, MAP_SHARED, packed.descriptor, 0)
        guard let mapped = unsafe mapped, unsafe mapped != MAP_FAILED else { return nil }
        defer { unsafe munmap(mapped, byteCount) }
        let stride = metadata.stride
        let height = metadata.height
        withPixels { pixels in
            pixels.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                for row in 0..<height {
                    unsafe memcpy(mapped + row * rowBytes, base + row * stride, rowBytes)
                }
            }
        }
        return ClientUpload(
            staging: packed, width: metadata.width, height: metadata.height, stride: rowBytes,
            format: format, rows: nil, lease: nil, receipt: receipt)
    }
}

@MainActor
final class RouterSurfaceSceneDriver {
    private let model: RouterModel
    private var windowManager: WindowManager { model.windowManager }
    private var server: NucleusCompositorServer { model.server }
    /// Re-resolves surfaces by nominal ID at the model/indexing boundary.
    private let compositor: WlCompositor
    /// Scene author sink: per-commit content publish + layer-surface window authoring.
    /// nil in protocol-only fixtures, where scene publication is intentionally inert.
    private let feeder: SceneFeeder?
    /// The running Xwayland integration, attached once it is brought up.
    weak var xwaylandHost: XwaylandHost?
    /// The owner of keyboard focus, told when a layer surface leaves.
    private weak var seatDriver: RouterSeatDriver?
    private var reportedImports: Set<UInt32> = []
    private var reportedLayerMaps: Set<UInt32> = []
    private var reportedRootMaps: Set<UInt32> = []

    init(
        compositor: WlCompositor, feeder: SceneFeeder?, seatDriver: RouterSeatDriver,
        model: RouterModel
    ) {
        self.model = model
        self.compositor = compositor
        self.feeder = feeder
        self.seatDriver = seatDriver
    }

    private func diagnostic(_ message: String) {
        NucleusLogger(subsystem: "surface-scene").info(message)
    }

    /// Resolve a surface's model window via the O(1) surface-object-id index (never the
    /// toplevel-token table, which the configure/model half owns).
    private func windowID(forSurfaceId id: UInt32) -> WindowID? {
        guard id != 0 else { return nil }
        return server.windows.window(bySurfaceObjectId: id)?.id
    }

    /// Import the committed buffer to the surface's client surface and publish it to the
    /// surface's backing scene layer. SHM uses the commit snapshot and DMA-BUF uses
    /// `DmabufBuffer`. Every DMA-BUF attachment owns a release independently
    /// of the stable client surface identity used by the scene.
    func importCommit(_ commit: SurfaceCommit) {
        // A request for pacing alone carries no changed client pixels.
        guard commit.changesContent else { return }
        let surfaceID = commit.surfaceID
        let surfaceId = surfaceID.rawValue
        guard let surface = compositor.surface(id: surfaceId) else { return }
        // A client cursor surface (wl_pointer.set_cursor): its committed buffer is the
        // cursor image, not window content — route it to the cursor model and stop.
        if surfaceId == model.pointerCursorSurface.surfaceId {
            if commit.bufferAttached {
                model.pointerCursorSurface.applyCommittedImage(
                    surface)
            }
            RenderBridge.requestCursorFrame(server: server)
            return
        }
        if !commit.bufferAttached {
            surface.committedLogicalWidth =
                commit.logicalContentSize.width
            surface.committedLogicalHeight =
                commit.logicalContentSize.height
            if surface.renderClientSurfaceID != 0 {
                applyColorSpace(surface, commit: commit)
                publishContent(surface, commit: commit)
                requestRedraw(for: surface)
            }
            return
        }
        defer {
            answerXwaylandTransaction(surface)
            requestRedraw(for: surface)
        }
        let snapshot = surface.currentShmSnapshot
        guard let buffer = commit.buffer, snapshot != nil || buffer.isLive
        else {
            // The scene departs over a snapshot taken before the renderer
            // texture is released. The role callback that follows this scene
            // commit flips `mapped` off and clears input.
            if let windowID = windowID(forSurfaceId: surfaceId),
                let window = server.window(id: windowID),
                window.mapped
            {
                feeder?.windowClosed(window, clientSurfaceID: surface.renderClientSurfaceID)
            }
            if surface.renderClientSurfaceID != 0 {
                server.renderService?
                    .releaseClientSurface(surface.renderClientSurfaceID)
                surface.renderClientSurfaceID = 0
            }
            surface.committedLogicalWidth = 0
            surface.committedLogicalHeight = 0
            feeder?.surfaceContentDetached(surfaceID: surfaceId)
            return
        }

        if let snapshot {
            let metadata = snapshot.metadata
            let receipt = ClientUploadReceipt()
            guard
                let upload = snapshot.renderUpload(
                    since: surface.uploadedImage, receipt: receipt,
                    makeStaging: { [server] in
                        server.renderService?.makeClientStaging(byteCount: $0)
                    })
            else { importFailed(surface); return }
            let newId =
                server.renderService?.importShm(
                    previousClientSurfaceID: surface.renderClientSurfaceID, upload: upload,
                    content: commit.bufferGeneration) ?? 0

            guard newId != 0 else {
                importFailed(surface)
                return
            }
            // Rows change in place only in the texture the surface kept.
            let changedRows = newId == surface.renderClientSurfaceID ? upload.rows : nil
            surface.renderClientSurfaceID = newId
            surface.didUploadContent(
                generation: commit.bufferGeneration, image: snapshot.generation, receipt: receipt)
            applyColorSpace(surface, commit: commit)
            // The render service owns the copy. No client mapping escapes.
            surface.releaseCurrentBufferImmediately()
            if reportedImports.insert(surfaceId).inserted {
                diagnostic(
                    "surface=\(surfaceId) shm=\(metadata.width)x\(metadata.height) texture=\(newId) generation=\(surface.renderContentGeneration)"
                )
            }
            recordBufferSize(
                surfaceId: surfaceId,
                width: UInt32(metadata.width),
                height: UInt32(metadata.height))
            publishContent(surface, commit: commit, changedRows: changedRows)
            return
        }

        if let dmabuf = buffer.retainedSemanticOwner(
            as: DmabufBuffer.self)
        {
            let attrs = dmabuf.attrs
            // The plane fds are borrowed (owned by DmabufBuffer); the renderer
            // duplicates them before this synchronous call returns.
            guard let renderService = server.renderService, let use = surface.takeBufferUse()
            else {
                importFailed(surface)
                return
            }
            // A buffer committed again while the renderer still holds its
            // last release point is still being read for that commit: the
            // client drew into what the compositor shows, and the frame
            // tears. The timeline's value cannot tell: the new commit's own
            // acquire point, later on the same timeline, implies it.
            if use.releasePoint != nil {
                if let earlier = dmabuf.lastUse, !earlier.isReleased,
                    let previous = earlier.releasePoint
                {
                    NucleusLogger(subsystem: "surface-scene").error(
                        "surface=\(surfaceId) committed a buffer before its release point "
                            + "\(previous.point) signaled")
                }
                dmabuf.lastUse = use
            }
            let zone = Trace.beginZone("desktop.buffer_import")
            if Trace.enabled {
                Trace.plot("frame.buffer", attrs.traceID)
                Trace.plot("frame.use", use.serial)
            }
            let newId = importDmabuf(
                attrs, of: surface, commit: commit, use: use, into: renderService)
            if Trace.enabled { Trace.plot("frame.imported", UInt64(newId != 0 ? 1 : 0)) }
            zone.end()
            guard newId != 0 else {
                importFailed(surface)
                return
            }
            surface.renderClientSurfaceID = newId
            surface.didImportContent(generation: commit.bufferGeneration)
            applyColorSpace(surface, commit: commit)
            if reportedImports.insert(surfaceId).inserted {
                diagnostic(
                    "surface=\(surfaceId) dmabuf=\(attrs.width)x\(attrs.height) format=\(attrs.format) modifier=\(attrs.modifier) texture=\(newId) generation=\(surface.renderContentGeneration)"
                )
            }
            recordBufferSize(
                surfaceId: surfaceId, width: UInt32(attrs.width), height: UInt32(attrs.height))
            publishContent(surface, commit: commit)
            return
        }
        importFailed(surface)
    }

    /// Read the surface's buffers in the color space its client declared
    /// with this commit, from the buffer it shows now on.
    private func applyColorSpace(_ surface: WlSurface, commit: SurfaceCommit) {
        server.renderService?.setSurfaceColorSpace(
            surface.renderClientSurfaceID, commit.aux.colorSpace)
    }

    /// Show the DMA-BUF `commit` attached, returning its client surface, or 0
    /// when the renderer cannot. `use` ends with the buffer's last reader,
    /// which is now when nothing reads it.
    private func importDmabuf(
        _ attrs: DmabufAttrs, of surface: WlSurface, commit: SurfaceCommit,
        use: SurfaceBufferUse, into renderService: any CompositorRenderService
    ) -> UInt32 {
        var acquireFence: Int32?
        if let acquire = commit.aux.syncAcquire {
            acquireFence = acquire.timeline.fence(at: acquire.point)
            guard acquireFence != nil else {
                use.finish()
                return 0
            }
        }
        defer { if let acquireFence { close(acquireFence) } }
        return renderService.importDmabuf(
            Self.renderDmabufImport(
                previousClientSurfaceID: surface.renderClientSurfaceID,
                attrs: attrs, content: commit.bufferGeneration, acquireFence: acquireFence),
            retired: { use.finish() })
    }

    /// Translate the Wayland-owned buffer snapshot into the neutral render-service
    /// request. Plane descriptors remain in wire order.
    static func renderDmabufImport(
        previousClientSurfaceID: UInt32,
        attrs: DmabufAttrs,
        content: UInt64,
        acquireFence: Int32?
    ) -> RenderDmabufImport {
        RenderDmabufImport(
            identity: attrs.identity,
            previousClientSurfaceID: previousClientSurfaceID,
            width: UInt32(attrs.width),
            height: UInt32(attrs.height),
            drmFormat: attrs.format,
            modifier: attrs.modifier,
            planes: attrs.planes.map { plane in
                plane.withBorrowedDescriptor {
                    RenderDmabufPlane(
                        fd: $0.rawValue,
                        offset: plane.offset,
                        stride: plane.stride)
                }
            },
            content: content,
            acquireFence: acquireFence)
    }

    /// Reject a committed buffer that could not become renderer content. Any old
    /// client surface is retired through the normal serial-safe renderer path, while the
    /// new wl_buffer is immediately reusable because no GPU submission references it.
    /// The scene is detached so stale pixels cannot masquerade as the failed commit.
    private func importFailed(_ surface: WlSurface) {
        if surface.renderClientSurfaceID != 0 {
            server.renderService?
                .releaseClientSurface(surface.renderClientSurfaceID)
            surface.renderClientSurfaceID = 0
        }
        surface.releaseCurrentBufferImmediately()
        surface.committedLogicalWidth = 0
        surface.committedLogicalHeight = 0
        feeder?.surfaceContentDetached(surfaceID: surface.objectId)
    }

    /// Resolve the smallest safe output set for a surface commit. Presentation
    /// membership is authoritative once known; role pins and model output affinity
    /// cover first-map commits before the presentation walk has populated it.
    private func requestRedraw(for surface: WlSurface) {
        var outputIDs = surface.enteredOutputIDs
        if let layer = surface.role as? ZwlrLayerSurface {
            outputIDs.insert(layer.outputID)
        } else if let lock =
            surface.role as? ExtSessionLockSurface
        {
            outputIDs.insert(lock.outputID)
        } else if let parent = surface.subsurfaceParent {
            outputIDs.formUnion(parent.enteredOutputIDs)
        } else if let xdg = surface.role as? XdgSurface,
            let popup = xdg.popup,
            let parent = popup.grabOriginSurface
        {
            outputIDs.formUnion(parent.enteredOutputIDs)
        }
        if outputIDs.isEmpty,
            let windowID = windowID(
                forSurfaceId: surface.objectId),
            let outputID = server.window(
                id: windowID)?.currentOutputID
        {
            outputIDs.insert(outputID)
        }
        if outputIDs.isEmpty {
            RenderBridge.requestFrame(server: server, outputId: 0)
            return
        }
        for outputID in outputIDs {
            RenderBridge.requestFrame(
                server: server,
                outputId: outputID,
                reason: .surfaceDamage)
        }
    }

    /// Scene teardown for a destroyed surface: release its client surface, tear down a
    /// child-surface (subsurface/popup) scene layer, and tear down a layer surface's
    /// model window + scene. The seat/model unmap stays on RouterWindowDriver.
    func surfaceDestroyed(surfaceId: UInt32, clientSurfaceID: UInt32) {
        // A client may destroy wl_surface without first issuing the ordinary
        // null-buffer unmap. The window leaves the model at once; its scene
        // departs over a snapshot taken while the client surface is still registered.
        if let windowID = windowID(forSurfaceId: surfaceId),
            let window = server.window(id: windowID),
            window.source == .xdg || window.source == .xwayland
        {
            if feeder?.windowClosed(window, clientSurfaceID: clientSurfaceID) != true {
                feeder?.windowUnmapped(surfaceID: surfaceId)
            }
            model.transactions.cancel(windowID)
            window.mapped = false
            _ = server.destroyWindow(id: windowID)
        } else {
            // A layer surface or a lock surface is its own window (no
            // toplevelWillDestroy), so its model window and scene tear down here.
            destroyLayerSurface(surfaceId: surfaceId)
            destroyLockSurface(surfaceId: surfaceId)
        }
        server.renderService?
            .releaseClientSurface(clientSurfaceID)
        // Tear down a child-surface (subsurface/popup) scene layer; no-ops for a
        // window or unknown id. xdg-toplevel teardown runs through `willDestroyImpl`.
        feeder?.childSurfaceDestroyed(surfaceID: surfaceId)
    }

    /// An Xwayland window's content committed at the size its transaction
    /// asked the X client for: the transaction is ready to latch.
    private func answerXwaylandTransaction(_ surface: WlSurface) {
        guard surface.renderClientSurfaceID != 0,
            let window = server.windows.window(bySurfaceObjectId: surface.objectId),
            window.source == .xwayland, window.mapped
        else { return }
        let width = UInt32(max(1, surface.committedLogicalWidth.rounded()))
        let height = UInt32(max(1, surface.committedLogicalHeight.rounded()))
        let insets = window.chromeInsets
        let frameSize = RenderSize(
            w: Double(width) + insets.horizontal, h: Double(height) + insets.vertical)
        switch model.transactions.clientCommitted(
            window.id, ackedSerial: nil, x11Size: (width, height), frameSize: frameSize)
        {
        case .answered:
            RenderBridge.requestFrame(server: server, forWindowID: window.id)
        case .landedLate:
            feeder?.contentLanded(window)
        case .none:
            followClientSize(window, frameSize: frameSize)
        }
    }

    /// An X client sized its own window, as a terminal does when its rows or
    /// its font change: it asked the desktop for nothing, so its commit at
    /// the new size is all that says so, and the frame takes that size where
    /// it stands. A window the desktop is sizing, or holds fullscreen,
    /// maximized or tiled, keeps the frame the desktop gave it.
    private func followClientSize(_ window: Window, frameSize: RenderSize) {
        guard !model.transactions.awaitsClient(window.id),
            !window.activeFullscreen, !window.activeMaximized,
            !window.requestedFullscreen, !window.requestedMaximized,
            window.tileEdges == TileEdges()
        else { return }
        let previous = window.frame
        let width = UInt32(max(1, frameSize.w.rounded()))
        let height = UInt32(max(1, frameSize.h.rounded()))
        guard width != previous.width || height != previous.height else { return }
        window.setFrame(
            WindowRect(x: previous.x, y: previous.y, width: width, height: height),
            motion: .follow)
        RenderBridge.requestFrame(
            server: server, forWindowID: window.id, includingPreviousRect: previous)
    }

    /// Record the committed buffer's pixel extent onto the surface's model window
    /// for texture sampling. No-ops for a surface with no window.
    private func recordBufferSize(surfaceId: UInt32, width: UInt32, height: UInt32) {
        guard let windowID = windowID(forSurfaceId: surfaceId),
            let window = server.window(id: windowID)
        else { return }
        window.committedBufferSize = RenderSize(w: Double(width), h: Double(height))
    }

    /// Create a root window scene with the surface content that was imported earlier
    /// in the same Wayland commit. `WlSurface.applyLatch` intentionally publishes
    /// scene state before invoking the role callback, so a first-map root has no
    /// scene during `publishContent`; mapping must bind the retained texture itself.
    func mapRootSurface(
        surfaceID: UInt32,
        x: Double,
        y: Double,
        width: Double,
        height: Double
    ) {
        guard let surface = compositor.surface(id: surfaceID) else {
            feeder?.windowMapped(
                surfaceID: surfaceID,
                x: x,
                y: y,
                width: width,
                height: height)
            return
        }
        if reportedRootMaps.insert(surfaceID).inserted {
            diagnostic(
                "root-map surface=\(surfaceID) frame=\(x),\(y) "
                    + "\(width)x\(height) texture=\(surface.renderClientSurfaceID)")
        }
        feeder?.windowMapped(
            surfaceID: surfaceID,
            x: x,
            y: y,
            width: width,
            height: height,
            clientSurfaceID: surface.renderClientSurfaceID,
            sample: contentSample(for: surface))
        publishAlpha(surface)
        // The role callback publishes this root after the commit import's redraw
        // request. Arm the intersecting physical output from the completed
        // first-map state so the retained root and its content land together.
        if let windowID = windowID(
            forSurfaceId: surfaceID)
        {
            RenderBridge.requestFrame(
                server: server,
                forWindowID: windowID,
                reason: .surfaceDamage)
        } else {
            RenderBridge.requestFrame(
                server: server,
                outputId: 0,
                reason: .surfaceDamage)
        }
    }

    /// Publish the surface's freshly-uploaded client surface as its backing layer's
    /// content through the scene feeder. A subsurface composites within its parent
    /// window's scene at its offset (its own backing layer under the parent content);
    /// a window/root surface publishes to its own backing layer. The author resolves
    /// the backing layer from its scene map and no-ops until the scene exists — so
    /// this is safe to call on every commit.
    /// The part of a surface's layer that `rows` of its buffer cover, with
    /// the neighbouring pixel that filtering blends them into. Nil, for all
    /// of it, when every row changed or the surface shows its buffer other
    /// than whole and upright.
    private static func contentDamage(rows: [Range<Int>]?, commit: SurfaceCommit) -> GeometryRect? {
        let logical = commit.logicalContentSize
        let height = Double(commit.bufferPixelSize.height)
        guard let rows, let first = rows.map(\.lowerBound).min(),
            let last = rows.map(\.upperBound).max(), height > 0, logical.height > 0,
            !surfaceRemapsBuffer(
                pixels: commit.bufferPixelSize, bufferScale: commit.bufferScale,
                bufferTransform: commit.bufferTransform,
                viewportSource: commit.aux.viewportSource)
        else { return nil }
        let perRow = logical.height / height
        let top = (Double(first) * perRow).rounded(.down) - 1
        let bottom = (Double(last) * perRow).rounded(.up) + 1
        return GeometryRect(x: 0, y: top, width: logical.width, height: bottom - top)
    }

    private func publishContent(
        _ surface: WlSurface, commit: SurfaceCommit, changedRows: [Range<Int>]? = nil
    ) {
        defer { publishAlpha(surface) }
        let bufferWidth = commit.bufferPixelSize.width
        let bufferHeight = commit.bufferPixelSize.height
        // Stash the surface's own content extent (surface-local logical px) so the
        // router hit-test can bound a hit on this surface when it has no input region.
        let logicalSize = commit.logicalContentSize
        surface.committedLogicalWidth = logicalSize.width
        surface.committedLogicalHeight = logicalSize.height
        // An X window's content is the size its surface committed. Nothing
        // else tells the desktop that an X client drew at a new size, so
        // without this its content would stay scaled to the size it mapped at.
        if let window = server.windows.window(bySurfaceObjectId: surface.objectId),
            window.source == .xwayland
        {
            window.committedLogicalSize = RenderSize(
                w: max(1, logicalSize.width), h: max(1, logicalSize.height))
        }
        if let parent = surface.subsurfaceParent {
            let logicalW = surface.committedLogicalWidth
            let logicalH = surface.committedLogicalHeight
            feeder?.subsurfaceCommitted(
                surfaceID: surface.objectId,
                parentSurfaceID: parent.objectId,
                x: Double(surface.subsurfaceX), y: Double(surface.subsurfaceY),
                width: logicalW, height: logicalH,
                clientSurfaceID: surface.renderClientSurfaceID,
                sample: subsurfaceContentSample(
                    for: surface, bufferWidth: bufferWidth, bufferHeight: bufferHeight,
                    logicalW: logicalW, logicalH: logicalH))
            return
        }
        // An xdg popup composites under its parent window's popup layer at its
        // resolved parent-local placement (logical coordinates).
        if let xdg = surface.role as? XdgSurface, let popup = xdg.popup,
            let parentSurface = popup.parent?.surface
        {
            let place = popup.placement
            let logicalW = Double(max(1, place.width))
            let logicalH = Double(max(1, place.height))
            feeder?.popupCommitted(
                surfaceID: surface.objectId,
                parentSurfaceID: parentSurface.objectId,
                x: Double(place.x), y: Double(place.y),
                width: logicalW, height: logicalH,
                clientSurfaceID: surface.renderClientSurfaceID,
                sample: subsurfaceContentSample(
                    for: surface, bufferWidth: bufferWidth, bufferHeight: bufferHeight,
                    logicalW: logicalW, logicalH: logicalH))
            return
        }
        // A zwlr layer surface is an independent, output-anchored window (panel /
        // wallpaper / overlay) at its arranged geometry and layer z-band.
        if let layerSurface = surface.role as? ZwlrLayerSurface {
            publishLayerSurfaceContent(
                surface, layerSurface, bufferWidth: bufferWidth, bufferHeight: bufferHeight)
            return
        }
        // A session lock's surface is a window covering its output.
        if let lockSurface = surface.role as? ExtSessionLockSurface {
            publishLockSurfaceContent(
                surface, lockSurface, bufferWidth: bufferWidth, bufferHeight: bufferHeight)
            return
        }
        feeder?.surfaceContent(
            surfaceID: surface.objectId,
            clientSurfaceID: surface.renderClientSurfaceID,
            sample: contentSample(for: surface),
            damage: Self.contentDamage(rows: changedRows, commit: commit))
    }

    private func publishAlpha(_ surface: WlSurface) {
        feeder?.surfaceContentOpacity(
            surfaceID: surface.objectId,
            opacity:
                Double(surface.aux.alphaMultiplier)
                / Double(UInt32.max))
    }

    /// Author a layer surface's content: ensure its model window + scene exist at the
    /// arranged geometry (z-banded by layer), then publish its client surface. The window
    /// is borderless and fixed-position — the scene feeder lays it out at the arranged
    /// rect with no chrome and no tile animation. Runs on the map commit (the router's
    /// `applyLatch` publishes content before the role's `layerSurfaceMapped` fires).
    private func publishLayerSurfaceContent(
        _ surface: WlSurface, _ layerSurface: ZwlrLayerSurface,
        bufferWidth: UInt32, bufferHeight: UInt32
    ) {
        let wm = windowManager
        let windowID = wm.layerShellCreated(
            surfaceObjectId: surface.objectId, layer: layerSurface.layer)
        guard let window = wm.server.window(id: windowID) else { return }
        let x = Double(layerSurface.arrangedX)
        let y = Double(layerSurface.arrangedY)
        let w = Double(layerSurface.configuredWidth)
        let h = Double(layerSurface.configuredHeight)
        if reportedLayerMaps.insert(surface.objectId).inserted {
            diagnostic(
                "layer-map surface=\(surface.objectId) output=\(layerSurface.outputID) layer=\(layerSurface.layer) frame=\(x),\(y) \(w)x\(h) buffer=\(bufferWidth)x\(bufferHeight) texture=\(surface.renderClientSurfaceID)"
            )
        }
        window.committedBufferSize = RenderSize(w: Double(bufferWidth), h: Double(bufferHeight))
        window.committedLogicalSize = RenderSize(w: max(1, w), h: max(1, h))
        window.currentOutputID = layerSurface.outputID
        window.setFrame(
            WindowRect(
                x: x, y: y, width: UInt32(max(1, w)), height: UInt32(max(1, h))))
        if !window.mapped {
            window.mapped = true
            feeder?.windowMapped(
                surfaceID: surface.objectId,
                x: x,
                y: y,
                width: w,
                height: h,
                clientSurfaceID: surface.renderClientSurfaceID,
                sample: contentSample(for: surface))
        } else {
            feeder?.surfaceContent(
                surfaceID: surface.objectId,
                clientSurfaceID: surface.renderClientSurfaceID,
                sample: contentSample(for: surface))
        }
    }

    /// Author a lock surface's content: its model window covers its output
    /// above every other window, and is all a locked output shows. A surface
    /// whose output has left shows nowhere.
    private func publishLockSurfaceContent(
        _ surface: WlSurface, _ lockSurface: ExtSessionLockSurface,
        bufferWidth: UInt32, bufferHeight: UInt32
    ) {
        guard let rect = lockSurface.outputRect else { return }
        let wm = windowManager
        let windowID = wm.lockSurfaceCreated(surfaceObjectId: surface.objectId)
        guard let window = wm.server.window(id: windowID) else { return }
        let x = Double(rect.x)
        let y = Double(rect.y)
        let w = Double(max(1, rect.width))
        let h = Double(max(1, rect.height))
        window.committedBufferSize = RenderSize(w: Double(bufferWidth), h: Double(bufferHeight))
        window.committedLogicalSize = RenderSize(w: w, h: h)
        window.currentOutputID = lockSurface.outputID
        window.setFrame(WindowRect(x: x, y: y, width: UInt32(w), height: UInt32(h)))
        if !window.mapped {
            window.mapped = true
            feeder?.windowMapped(
                surfaceID: surface.objectId, x: x, y: y, width: w, height: h,
                clientSurfaceID: surface.renderClientSurfaceID,
                sample: contentSample(for: surface))
        } else {
            feeder?.surfaceContent(
                surfaceID: surface.objectId,
                clientSurfaceID: surface.renderClientSurfaceID,
                sample: contentSample(for: surface))
        }
    }

    /// Tear down a lock surface's model window + scene: its surface or role
    /// was destroyed, or its output left. If it held the keyboard, another
    /// lock surface takes it. No-ops for any other surface id.
    func destroyLockSurface(surfaceId: UInt32) {
        guard let window = server.windows.window(bySurfaceObjectId: surfaceId),
            window.source == .lock
        else { return }
        feeder?.windowUnmapped(surfaceID: surfaceId)
        _ = server.destroyWindow(id: window.id)
        seatDriver?.lockSurfaceUnmapped(surfaceId: surfaceId)
    }

    /// Tear down every lock surface's model window + scene: the session unlocked.
    func destroyLockSurfaces() {
        let surfaces = server.windows.windows.filter { $0.source == .lock }
            .map(\.surfaceObjectId)
        for surface in surfaces { destroyLockSurface(surfaceId: surface) }
    }

    /// Tear down a layer surface's model window + scene on surface destruction.
    /// No-ops for a non-layer surface id. Also reached from
    /// `RouterWindowDriver.layerSurfaceUnmapped` (idempotent).
    func destroyLayerSurface(surfaceId: UInt32) {
        let wm = windowManager
        guard let window = wm.server.windows.window(bySurfaceObjectId: surfaceId),
            window.source == .layerShell
        else { return }
        feeder?.windowUnmapped(surfaceID: surfaceId)
        wm.layerShellPolicy.unregister(id: UInt64(surfaceId))
        xwaylandHost?.updateScale()
        _ = wm.server.destroyWindow(id: window.id)
        seatDriver?.layerSurfacesChanged()
    }

    /// A content sample for a subsurface (no model window): the source rect is the
    /// committed buffer (or its viewport crop) and the logical size is the buffer
    /// scaled down, with the viewport destination override applied when present.
    private func subsurfaceContentSample(
        for surface: WlSurface, bufferWidth: UInt32, bufferHeight: UInt32,
        logicalW: Double, logicalH: Double
    ) -> Layers.ContentSample {
        let src = surface.aux.viewportSource
        let dst = surface.aux.viewportDestination
        return Layers.ContentSample(
            sourceSurfaceID: UInt64(surface.objectId),
            srcX: Float(src?.x ?? 0),
            srcY: Float(src?.y ?? 0),
            srcWidth: Float(src?.width ?? Double(max(1, bufferWidth))),
            srcHeight: Float(src?.height ?? Double(max(1, bufferHeight))),
            logicalWidth: Float(dst.map { Double($0.width) } ?? max(1, logicalW)),
            logicalHeight: Float(dst.map { Double($0.height) } ?? max(1, logicalH)),
            opaqueFullSurface: Self.opaqueRegionCoversSurface(
                surface.opaqueRegion, width: logicalW, height: logicalH))
    }

    private func contentSample(for surface: WlSurface) -> Layers.ContentSample? {
        guard let windowID = windowID(forSurfaceId: surface.objectId),
            let window = server.window(id: windowID)
        else { return nil }
        let buffer = window.committedBufferSize
        // Import runs before the xdg role callback updates the window.
        // Sample the current surface, including any client-side margins.
        // Layer and lock surfaces use their arranged window size.
        let logical =
            surface.role is XdgSurface
            ? RenderSize(w: surface.committedLogicalWidth, h: surface.committedLogicalHeight)
            : window.committedLogicalSize
        let src = surface.aux.viewportSource
        let dst = surface.aux.viewportDestination
        return Layers.ContentSample(
            sourceSurfaceID: UInt64(surface.objectId),
            srcX: Float(src?.x ?? 0),
            srcY: Float(src?.y ?? 0),
            srcWidth: Float(src?.width ?? max(1, buffer.w)),
            srcHeight: Float(src?.height ?? max(1, buffer.h)),
            logicalWidth: Float(dst.map { Double($0.width) } ?? max(1, logical.w)),
            logicalHeight: Float(dst.map { Double($0.height) } ?? max(1, logical.h)),
            opaqueFullSurface: Self.opaqueRegionCoversSurface(
                surface.opaqueRegion, width: logical.w, height: logical.h))
    }

    private static func opaqueRegionCoversSurface(
        _ region: RegionSnapshot?, width: Double, height: Double
    ) -> Bool {
        guard let region, width > 0, height > 0 else { return false }
        let coverW = Int32(max(1, width.rounded(.up)))
        let coverH = Int32(max(1, height.rounded(.up)))
        return region.region.contains(RegionRect(x: 0, y: 0, width: coverW, height: coverH))
    }

}
