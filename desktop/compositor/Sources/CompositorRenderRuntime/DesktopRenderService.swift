package import CompositorRendererLinux
package import CompositorServer
package import NucleusGraphics
package import NucleusRendering
package import RenderModel
internal import Renderer
import Tracy

/// The desktop's side of the renderer. It passes on what the desktop asks and
/// keeps who asked. What the renderer answers waits here for the desktop's
/// next turn, so an answer never runs inside the call that asked or inside
/// the renderer's own work, and a request cancelled meanwhile gets none.
///
/// How a frame showed the copies it took is the exception. That belongs to
/// the frame, so it arrives ahead of the reply to the frame's request.
@MainActor
package final class DesktopRenderService {
    private let renderer: CompositorRenderer
    private let answers = RenderAnswers()
    private var frameCopies: [UInt64: @MainActor (RenderFrameCopyEvent) -> Void] = [:]
    private var surfaceReads: [UInt64: @MainActor (RenderPixelCapture?) -> Void] = [:]

    package init(renderer: CompositorRenderer) {
        self.renderer = renderer
    }

    // MARK: The desktop's turn

    /// Let the renderer collect what the GPU finished, then give the desktop
    /// every answer that waits.
    package func takeTurn() {
        renderer.pollGpuWork()
        answers.deliver()
    }

    /// How long the desktop may wait before its next turn here; nil while
    /// nothing is due.
    package var nextTurnDelay: UInt64? {
        answers.isEmpty ? renderer.gpuWorkPollDelay : 0
    }

    /// Whether the GPU stopped finishing work, after which the renderer
    /// cannot recover.
    package var hasStalled: Bool { renderer.captureWorkStalled }

    // MARK: Answers

    private func report(_ event: RenderFrameCopyEvent, of id: UInt64) {
        switch event {
        case .presented, .unchanged:
            frameCopies[id]?(event)
        case .copied, .failed:
            answers.add { [weak self] in self?.frameCopies.removeValue(forKey: id)?(event) }
        }
    }

    private func report(_ pixels: RenderPixelCapture?, of id: UInt64) {
        answers.add { [weak self] in self?.surfaceReads.removeValue(forKey: id)?(pixels) }
    }
}

extension DesktopRenderService: CompositorRenderService {
    package func requestClientStaging(
        byteCount: Int, answer: @escaping @MainActor ((any ClientStaging)?) -> Void
    ) {
        let staging = Trace.zone("Wayland snapshot allocation") {
            renderer.makeClientStaging(byteCount: byteCount)
        }
        answers.add { answer(staging) }
    }

    package func importShm(_ id: UInt32, upload: ClientUpload, content: UInt64) {
        renderer.registerClientUpload(
            clientSurfaceID: UInt64(id), upload: upload, content: content)
    }

    package func importDmabuf(
        _ request: RenderDmabufImport, refused: @escaping @MainActor () -> Void,
        retired: @escaping @MainActor () -> Void
    ) {
        // The renderer can hold the buffer for longer than this service lives,
        // and its client still gets it back.
        let imported = renderer.importDmabuf(request) { [answers] in answers.add(retired) }
        if !imported { answers.add(refused) }
    }

    package func releaseClientSurface(_ id: UInt32) {
        guard id != 0 else { return }
        renderer.releaseSurfaceTexture(clientSurfaceID: UInt64(id))
    }

    package func setSurfaceColorSpace(_ id: UInt32, _ space: SurfaceColorSpace?) {
        guard id != 0 else { return }
        renderer.setClientSurfaceColorSpace(clientSurfaceID: UInt64(id), space)
    }

    package func probeDmabuf(
        _ buffer: RenderDmabuf, answer: @escaping @MainActor (Bool) -> Void
    ) {
        let importable = renderer.canImport(buffer)
        answers.add { answer(importable) }
    }

    package func setNightLight(kelvin: Double?) { renderer.setNightLight(kelvin: kelvin) }

    package func requestFrameCopy(
        _ id: UInt64, _ copy: RenderFrameCopy,
        onEvent: @escaping @MainActor (RenderFrameCopyEvent) -> Void
    ) {
        frameCopies[id] = onEvent
        let accepted = renderer.copyFrame(id, copy) { [weak self] in self?.report($0, of: id) }
        if !accepted { report(.failed, of: id) }
    }

    package func releaseWaitingFrameCopy(_ id: UInt64, cursor: OutputCursor?) {
        renderer.releaseWaitingFrameCopy(id, cursor: cursor)
    }

    package func requestLayerCopy(
        _ id: UInt64, _ copy: RenderLayerCopy, of publication: ScenePublication,
        onEvent: @escaping @MainActor (RenderFrameCopyEvent) -> Void
    ) {
        frameCopies[id] = onEvent
        // Also for a copy refused below: the next publication carries only
        // the damage since this one.
        renderer.adopt(publication)
        let accepted = renderer.copyLayers(id, copy, adopted: publication) { [weak self] in
            self?.report($0, of: id)
        }
        if !accepted { report(.failed, of: id) }
    }

    package func cancelFrameCopy(_ id: UInt64) {
        frameCopies[id] = nil
        renderer.cancelFrameCopy(id)
    }

    package func beginReadSurface(
        _ id: UInt64, clientSurfaceID: UInt32,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) {
        surfaceReads[id] = completion
        let accepted = renderer.readSurface(id, clientSurfaceID: clientSurfaceID) {
            [weak self] in self?.report($0, of: id)
        }
        if !accepted { report(nil, of: id) }
    }

    package func cancelReadSurface(_ id: UInt64) {
        surfaceReads[id] = nil
        renderer.cancelReadSurface(id)
    }

    package func captureSurfaceSnapshot(
        _ snapshot: SnapshotHandle, of clientSurfaceID: UInt32,
        failed: @escaping @MainActor () -> Void
    ) {
        if !renderer.captureSurfaceSnapshot(snapshot, of: clientSurfaceID) {
            answers.add(failed)
        }
    }
}

extension NucleusCompositorServer {
    /// Give the desktop `service`, what the device of its `renderer` can do,
    /// and client synchronization on the same render node.
    func install(
        _ service: DesktopRenderService, over renderer: CompositorRenderer,
        synchronization: DrmClientSynchronization
    ) {
        renderService = service
        renderDevice = RenderDeviceFacts(
            mainDevice: renderer.renderNodeID,
            sampledFormats: renderer.dmabufSupportedFormats().map {
                RenderDmabufFormat(format: $0.format, modifier: $0.modifier)
            },
            prepareColorSpace: { $0.preparedForRendering() })
        clientSynchronization = synchronization
    }
}

/// The renderer's answers on their way to the desktop, oldest first. Whoever
/// still owes one keeps this alive.
@MainActor
private final class RenderAnswers {
    private var waiting: [@MainActor () -> Void] = []

    var isEmpty: Bool { waiting.isEmpty }

    func add(_ answer: @escaping @MainActor () -> Void) { waiting.append(answer) }

    /// Give every answer that waits now. One can ask the renderer for more,
    /// whose answers wait for the next delivery.
    func deliver() {
        let due = waiting
        waiting = []
        for answer in due { answer() }
    }

    /// A renderer that ends hands back the last client buffers it held when
    /// no turn is left to hear of them.
    isolated deinit { deliver() }
}
