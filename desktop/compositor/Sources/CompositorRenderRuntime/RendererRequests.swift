internal import CompositorRendererLinux
internal import CompositorServer
internal import DmaBufLayout
internal import FramePlanning
internal import NucleusGraphics
internal import RenderModel
package import Renderer
internal import RendererVulkan
import Tracy

// The desktop's requests in the renderer's terms. Each call says whether the
// renderer took the request; one it refused is never heard of again.

extension FrameCopyPixels: RenderFrameCopyPixels {}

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

extension CompositorRenderer {
    func importDmabuf(
        _ request: RenderDmabufImport, retired: @escaping @MainActor () -> Void
    ) -> Bool {
        let zone = Trace.beginZone("renderer.buffer_import")
        defer { zone.end() }
        let buffer = request.buffer
        if Trace.enabled {
            Trace.plot("frame.buffer", buffer.traceID)
            Trace.plot("frame.use", request.traceUse)
        }
        return withExtendedLifetime(request) {
            let planes = buffer.borrowedPlanes
            return registerSurfaceDmabuf(
                ImportedClientBuffer(
                    identity: buffer, clientSurfaceID: UInt64(request.clientSurfaceID),
                    fd: planes.first?.fd ?? -1, width: buffer.width, height: buffer.height,
                    drmFormat: buffer.drmFormat, modifier: buffer.modifier, planes: planes,
                    content: request.content),
                attachment: ClientAttachment(retired: retired),
                acquireFence: request.acquireFence?.rawValue)
        }
    }

    /// Whether the renderer can show `buffer`.
    func canImport(_ buffer: RenderDmabuf) -> Bool {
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
        return importable
    }

    func copyFrame(
        _ id: UInt64, _ copy: RenderFrameCopy,
        onEvent: @escaping @MainActor (RenderFrameCopyEvent) -> Void
    ) -> Bool {
        guard let width = Int32(exactly: copy.width), let height = Int32(exactly: copy.height),
            width > 0, height > 0,
            let destination = frameCopyDestination(
                copy.destination, width: copy.width, height: copy.height)
        else { return false }
        let source = copy.sourceRegion.map {
            FrameCopyRegion(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
        }
        return requestFrameCopy(
            id,
            FrameCopyRequest(
                outputID: copy.outputID, source: source, width: width, height: height,
                destination: destination,
                cursor: copy.cursor, waitsForChange: copy.waitsForChange)
        ) { onEvent(RenderFrameCopyEvent($0)) }
    }

    /// Copy layers as `publication`, which the renderer has adopted, holds
    /// them.
    func copyLayers(
        _ id: UInt64, _ copy: RenderLayerCopy, adopted publication: ScenePublication,
        onEvent: @escaping @MainActor (RenderFrameCopyEvent) -> Void
    ) -> Bool {
        guard let width = Int32(exactly: copy.width), let height = Int32(exactly: copy.height),
            width > 0, height > 0,
            let destination = frameCopyDestination(
                copy.destination, width: copy.width, height: copy.height)
        else { return false }
        return copyLayers(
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

    func readSurface(
        _ id: UInt64, clientSurfaceID: UInt32,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) -> Bool {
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
