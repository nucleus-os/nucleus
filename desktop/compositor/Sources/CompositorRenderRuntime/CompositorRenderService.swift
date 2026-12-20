package import NucleusRendering
internal import DmaBufLayout
package import NucleusGraphics
internal import FramePlanning
import Drm
import Glibc
package import CompositorRendererLinux
package import CompositorServer
package import RenderModel
package import Renderer
internal import RendererVulkan

extension DrmSyncobjTimeline: RenderSyncobjTimeline {
    package func signal(point: UInt64) {
        DrmSyncPoint(timeline: self, point: point).signal()
    }
}

extension FrameCopyPixels: RenderFrameCopyPixels {}

extension CompositorRenderer: CompositorRenderService {
    package func importSyncobjTimeline(fd: Int32) -> (any RenderSyncobjTimeline)? {
        syncobjTimeline(importing: fd)
    }

    package func readinessDescriptor(acquire: RenderSyncPoint, deadlineNs: UInt64) -> Int32? {
        guard let timeline = acquire.timeline as? DrmSyncobjTimeline else { return nil }
        let point = DrmSyncPoint(timeline: timeline, point: acquire.point)
        point.setDeadline(deadlineNs)
        return point.signalDescriptor()?.release()
    }

    package func readinessDescriptor(dmabufPlane planeFD: Int32, deadlineNs: UInt64) -> Int32? {
        guard
            let fd = DmaBufSync.exportSyncFile(dmabufFd: planeFD, flags: DmaBufSync.read)?
                .release()
        else { return nil }
        DmaBufSync.setDeadline(syncFile: fd, deadlineNs)
        return fd
    }

    package func importShm(
        previousClientSurfaceID: UInt32, upload: ClientUpload, content: UInt64
    ) -> UInt32 {
        let id = previousClientSurfaceID != 0 ? previousClientSurfaceID : allocSurfaceId()
        return registerClientUpload(
            clientSurfaceID: UInt64(id), upload: upload, content: content) ? id : 0
    }

    package func importDmabuf(
        _ request: RenderDmabufImport, retired: @escaping @MainActor () -> Void
    ) -> UInt32 {
        let attachment = ClientAttachment(retired: retired)
        guard let firstPlane = request.planes.first,
            (request.acquire == nil) == (request.release == nil)
        else { return 0 }
        // Every timeline a client names was imported by this renderer.
        func syncPoint(_ point: RenderSyncPoint?) -> DrmSyncPoint?? {
            guard let point else { return .some(nil) }
            guard let timeline = point.timeline as? DrmSyncobjTimeline else { return nil }
            return DrmSyncPoint(timeline: timeline, point: point.point)
        }
        guard let acquire = syncPoint(request.acquire) else { return 0 }
        let id =
            request.previousClientSurfaceID != 0
            ? request.previousClientSurfaceID
            : allocSurfaceId()
        let planes = request.planes.map {
            DmaBufPlane(
                fd: $0.fd,
                offset: UInt64($0.offset),
                rowPitch: UInt64($0.stride))
        }
        return registerSurfaceDmabuf(
            ImportedClientBuffer(
                identity: request.identity,
                clientSurfaceID: UInt64(id),
                fd: firstPlane.fd,
                width: request.width,
                height: request.height,
                drmFormat: request.drmFormat,
                modifier: request.modifier,
                planes: planes, content: request.content),
            attachment: attachment, acquire: acquire
        ) ? id : 0
    }

    package func releaseClientSurface(_ id: UInt32) {
        guard id != 0 else { return }
        releaseSurfaceTexture(clientSurfaceID: UInt64(id))
    }

    package var prepareColorSpace: @Sendable (SurfaceColorSpace) -> SurfaceColorSpace? {
        { $0.preparedForRendering() }
    }

    package func setSurfaceColorSpace(_ id: UInt32, _ space: SurfaceColorSpace?) -> Bool {
        guard id != 0 else { return true }
        return setClientSurfaceColorSpace(clientSurfaceID: UInt64(id), space)
    }

    package func dmabufFormats() -> [RenderDmabufFormat] {
        dmabufSupportedFormats().map {
            RenderDmabufFormat(format: $0.format, modifier: $0.modifier)
        }
    }

    package func dmabufScanoutTranche(outputID: UInt64) -> RenderDmabufScanoutTranche? {
        guard let scanout = presenter?.scanoutFormats(outputID: outputID) else { return nil }
        return RenderDmabufScanoutTranche(
            device: scanout.device,
            formats: scanout.formats.map {
                RenderDmabufFormat(format: $0.format, modifier: $0.modifier)
            })
    }

    package func probeDmabuf(_ request: RenderDmabufProbe) -> Bool {
        guard let firstPlane = request.planes.first else { return false }
        return canImportSurfaceDmabuf(
            fd: firstPlane.fd,
            width: request.width,
            height: request.height,
            drmFormat: request.drmFormat,
            modifier: request.modifier,
            planes: request.planes.map {
                DmaBufPlane(
                    fd: $0.fd,
                    offset: UInt64($0.offset),
                    rowPitch: UInt64($0.stride))
            })
    }

    package var presentationClockID: UInt32 {
        presenter?.presentationClockID ?? UInt32(CLOCK_MONOTONIC)
    }

    package func gammaRampSize(outputID: UInt64) -> UInt32 {
        presenter?.gammaRampSize(outputID: outputID) ?? 0
    }

    package func clearGamma(outputID: UInt64) {
        presenter?.clearGamma(outputID: outputID)
    }

    package func forcePresent(outputID: UInt64) {
        presenter?.forcePresent(outputID: outputID)
    }

    package func applyGamma(_ ramp: RenderGammaRamp) -> Bool {
        presenter?.applyGamma(
            outputID: ramp.outputID,
            red: ramp.red,
            green: ramp.green,
            blue: ramp.blue) ?? false
    }

    package func requestFrameCopy(
        _ copy: RenderFrameCopy,
        onEvent: @escaping @MainActor (RenderFrameCopyEvent) -> Void
    ) -> UInt64? {
        guard let width = Int32(exactly: copy.width), let height = Int32(exactly: copy.height),
            width > 0, height > 0,
            let destination = frameCopyDestination(
                copy.destination, width: copy.width, height: copy.height)
        else { return nil }
        let source = copy.sourceRegion.map {
            FrameCopyRegion(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
        }
        return requestFrameCopy(
            FrameCopyRequest(
                outputID: copy.outputID, source: source, width: width, height: height,
                destination: destination,
                cursor: copy.cursor, waitsForChange: copy.waitsForChange)
        ) { event in
            switch event {
            case .presented(let scannedOutDirectly, let frame, let damage):
                onEvent(
                    .presented(
                        directScanout: scannedOutDirectly, frame: frame,
                        damage: damage?.map {
                            RenderCaptureRegion(
                                x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                        }))
            case .unchanged(let frame): onEvent(.unchanged(frame: frame))
            case .copied(let pixels): onEvent(.copied(pixels))
            case .failed: onEvent(.failed)
            }
        }
    }

    package func requestLayerCopy(
        _ copy: RenderLayerCopy, of publication: ScenePublication,
        onEvent: @escaping @MainActor (RenderFrameCopyEvent) -> Void
    ) -> UInt64? {
        // Also for a copy refused below: the next publication carries only
        // the damage since this one.
        adopt(publication)
        guard let width = Int32(exactly: copy.width), let height = Int32(exactly: copy.height),
            width > 0, height > 0,
            let destination = frameCopyDestination(
                copy.destination, width: copy.width, height: copy.height)
        else { return nil }
        return copyLayers(
            LayerCopyRequest(
                contextID: copy.contextID, rootLayerID: copy.rootLayerID,
                outputID: copy.outputID, logicalX: copy.logicalX, logicalY: copy.logicalY,
                logicalWidth: copy.logicalWidth, logicalHeight: copy.logicalHeight,
                width: width, height: height, destination: destination),
            adopted: publication
        ) { event in
            switch event {
            case .presented(let scannedOutDirectly, let frame, _):
                onEvent(.presented(directScanout: scannedOutDirectly, frame: frame, damage: nil))
            case .unchanged(let frame): onEvent(.unchanged(frame: frame))
            case .copied(let pixels): onEvent(.copied(pixels))
            case .failed: onEvent(.failed)
            }
        }
    }

    /// `destination` as the renderer writes it: a DMA-BUF imported as a
    /// render target, mapped memory, or rows handed over; nil when it cannot
    /// be one.
    private func frameCopyDestination(
        _ destination: RenderFrameCopyDestination, width: UInt32, height: UInt32
    ) -> FrameCopyDestination<VulkanFrameTarget>? {
        switch destination {
        case .dmabuf(let dmabuf):
            guard let first = dmabuf.planes.first else { return nil }
            return frameCopyTarget(
                fd: first.fd, width: width, height: height,
                drmFormat: dmabuf.drmFormat, modifier: dmabuf.modifier,
                planes: dmabuf.planes.map {
                    DmaBufPlane(
                        fd: $0.fd, offset: UInt64($0.offset), rowPitch: UInt64($0.stride))
                })
        case .memory(let fd, let offset, let stride):
            return FrameCopyMemory(fd: fd, offset: offset, stride: stride, height: Int(height))
                .map { .memory($0) }
        case .pixels:
            return .pixels
        }
    }

    package func beginReadSurface(
        clientSurfaceID: UInt32,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) -> UInt64? {
        beginReadSurfaceTextureBGRA(clientSurfaceID: clientSurfaceID) { capture in
            completion(
                capture.map {
                    RenderPixelCapture(pixels: $0.pixels, width: $0.width, height: $0.height)
                })
        }
    }

    package func captureSurfaceSnapshot(
        clientSurfaceID: UInt32
    ) -> CapturedSurfaceSnapshot? {
        guard
            let capture = captureSurfaceSnapshot(
                clientSurfaceID: UInt64(clientSurfaceID))
        else { return nil }
        return CapturedSurfaceSnapshot(
            handle: capture.handle,
            width: capture.width,
            height: capture.height,
            release: { [self] in releaseSnapshot($0) })
    }
}
