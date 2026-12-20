package import NucleusRendering
internal import DmaBufLayout
package import NucleusGraphics
internal import FramePlanning
package import CompositorRendererLinux
package import CompositorServer
package import RenderModel
package import Renderer
internal import RendererVulkan
import Tracy

extension FrameCopyPixels: RenderFrameCopyPixels {}

extension NucleusCompositorServer {
    /// Give the desktop `renderer`, what its device can do, and client
    /// synchronization on the same render node.
    func install(_ renderer: CompositorRenderer, synchronization: DrmClientSynchronization) {
        renderService = renderer
        renderDevice = RenderDeviceFacts(
            mainDevice: renderer.renderNodeID,
            sampledFormats: renderer.dmabufSupportedFormats().map {
                RenderDmabufFormat(format: $0.format, modifier: $0.modifier)
            },
            prepareColorSpace: { $0.preparedForRendering() })
        clientSynchronization = synchronization
    }
}

extension RenderDmabuf {
    /// The planes as the renderer imports them, whose descriptors stay this
    /// buffer's.
    fileprivate var borrowedPlanes: [DmaBufPlane] {
        planes.map {
            DmaBufPlane(
                fd: $0.descriptor.rawValue, offset: UInt64($0.offset),
                rowPitch: UInt64($0.stride))
        }
    }
}

extension CompositorRenderer: CompositorRenderService {
    package func importShm(_ id: UInt32, upload: ClientUpload, content: UInt64) {
        registerClientUpload(clientSurfaceID: UInt64(id), upload: upload, content: content)
    }

    package func importDmabuf(
        _ request: RenderDmabufImport, refused: @escaping @MainActor () -> Void,
        retired: @escaping @MainActor () -> Void
    ) {
        let zone = Trace.beginZone("renderer.buffer_import")
        defer { zone.end() }
        let buffer = request.buffer
        if Trace.enabled {
            Trace.plot("frame.buffer", buffer.traceID)
            Trace.plot("frame.use", request.traceUse)
        }
        withExtendedLifetime(request) {
            let planes = buffer.borrowedPlanes
            registerSurfaceDmabuf(
                ImportedClientBuffer(
                    identity: buffer, clientSurfaceID: UInt64(request.clientSurfaceID),
                    fd: planes.first?.fd ?? -1, width: buffer.width, height: buffer.height,
                    drmFormat: buffer.drmFormat, modifier: buffer.modifier, planes: planes,
                    content: request.content),
                attachment: ClientAttachment(retired: retired),
                acquireFence: request.acquireFence?.rawValue, refused: refused)
        }
    }

    package func releaseClientSurface(_ id: UInt32) {
        guard id != 0 else { return }
        releaseSurfaceTexture(clientSurfaceID: UInt64(id))
    }

    package func setSurfaceColorSpace(_ id: UInt32, _ space: SurfaceColorSpace?) {
        guard id != 0 else { return }
        _ = setClientSurfaceColorSpace(clientSurfaceID: UInt64(id), space)
    }

    package func probeDmabuf(
        _ buffer: RenderDmabuf, answer: @escaping @MainActor (Bool) -> Void
    ) {
        let zone = Trace.beginZone("renderer.buffer_probe")
        defer { zone.end() }
        if Trace.enabled { Trace.plot("frame.buffer", buffer.traceID) }
        let importable = withExtendedLifetime(buffer) {
            let planes = buffer.borrowedPlanes
            guard let first = planes.first else { return false }
            return canImportSurfaceDmabuf(
                fd: first.fd, width: buffer.width, height: buffer.height,
                drmFormat: buffer.drmFormat, modifier: buffer.modifier, planes: planes)
        }
        if Trace.enabled { Trace.plot("frame.imported", UInt64(importable ? 1 : 0)) }
        answerLater { answer(importable) }
    }

    package func requestFrameCopy(
        _ id: UInt64, _ copy: RenderFrameCopy,
        onEvent: @escaping @MainActor (RenderFrameCopyEvent) -> Void
    ) {
        guard let width = Int32(exactly: copy.width), let height = Int32(exactly: copy.height),
            width > 0, height > 0,
            let destination = frameCopyDestination(
                copy.destination, width: copy.width, height: copy.height)
        else { return answerLater(id) { onEvent(.failed) } }
        let source = copy.sourceRegion.map {
            FrameCopyRegion(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
        }
        requestFrameCopy(
            id,
            FrameCopyRequest(
                outputID: copy.outputID, source: source, width: width, height: height,
                destination: destination,
                cursor: copy.cursor, waitsForChange: copy.waitsForChange)
        ) { onEvent(RenderFrameCopyEvent($0)) }
    }

    package func requestLayerCopy(
        _ id: UInt64, _ copy: RenderLayerCopy, of publication: ScenePublication,
        onEvent: @escaping @MainActor (RenderFrameCopyEvent) -> Void
    ) {
        // Also for a copy refused below: the next publication carries only
        // the damage since this one.
        adopt(publication)
        guard let width = Int32(exactly: copy.width), let height = Int32(exactly: copy.height),
            width > 0, height > 0,
            let destination = frameCopyDestination(
                copy.destination, width: copy.width, height: copy.height)
        else { return answerLater(id) { onEvent(.failed) } }
        copyLayers(
            id,
            LayerCopyRequest(
                contextID: copy.contextID, rootLayerID: copy.rootLayerID,
                outputID: copy.outputID, logicalX: copy.logicalX, logicalY: copy.logicalY,
                logicalWidth: copy.logicalWidth, logicalHeight: copy.logicalHeight,
                width: width, height: height, destination: destination),
            adopted: publication
        ) { onEvent(RenderFrameCopyEvent($0)) }
    }

    /// `destination` as the renderer writes it: a DMA-BUF imported as a
    /// render target, mapped memory, or rows handed over; nil when it cannot
    /// be one.
    private func frameCopyDestination(
        _ destination: RenderFrameCopyDestination, width: UInt32, height: UInt32
    ) -> FrameCopyDestination<VulkanFrameTarget>? {
        switch destination {
        case .dmabuf(let buffer):
            return withExtendedLifetime(buffer) {
                let planes = buffer.borrowedPlanes
                guard let first = planes.first else { return nil }
                return frameCopyTarget(
                    fd: first.fd, width: width, height: height,
                    drmFormat: buffer.drmFormat, modifier: buffer.modifier, planes: planes)
            }
        case .memory(let file, let offset, let stride):
            return withExtendedLifetime(file) {
                FrameCopyMemory(
                    fd: file.rawValue, offset: offset, stride: stride, height: Int(height)
                ).map { .memory($0) }
            }
        case .pixels:
            return .pixels
        }
    }

    package func beginReadSurface(
        _ id: UInt64, clientSurfaceID: UInt32,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) {
        beginReadSurfaceTextureBGRA(id, clientSurfaceID: clientSurfaceID) { capture in
            completion(
                capture.map {
                    RenderPixelCapture(pixels: $0.pixels, width: $0.width, height: $0.height)
                })
        }
    }
}

extension RenderFrameCopyEvent {
    fileprivate init(_ event: FrameCopyEvent) {
        self =
            switch event {
            case .presented(let scannedOutDirectly, let frame, let damage):
                .presented(
                    directScanout: scannedOutDirectly, frame: frame,
                    damage: damage?.map {
                        RenderCaptureRegion(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                    })
            case .unchanged(let frame): .unchanged(frame: frame)
            case .copied(let pixels): .copied(pixels)
            case .failed: .failed
            }
    }
}
