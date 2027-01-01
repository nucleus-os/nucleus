package import CompositorRendererLinux
package import CompositorServer
package import BitmeadowGraphics
package import BitmeadowRendering
package import RenderModel
internal import Renderer
import Tracy

/// Why the primary GPU's renderer, or any renderer that stalls, can do no
/// more work. The compositor then stops, and the session starts it again.
package enum RendererFailure: Sendable {
    /// The GPU stopped finishing work and reported no loss. A wait for the
    /// device may never return, so the compositor does not end the renderer
    /// and leaves the device to the end of its process.
    case stalled
    /// The primary GPU's device is lost.
    case deviceLost
}

/// The desktop's side of its renderers, one per GPU that drives a display. It
/// passes on what the desktop asks to the renderers it concerns and keeps who
/// asked. Every renderer hears of every client's content while it renders,
/// and holds it while its own outputs show it. What a renderer answers waits
/// for the desktop's next turn, so an answer never runs inside the call that
/// asked or inside a renderer's own work, and a request cancelled meanwhile
/// gets none.
///
/// No renderer's thread holds a strong reference to this. Its last release
/// belongs to the main actor, as everything it holds does.
@MainActor
package final class DesktopRenderService {
    private let requests: any RendererRequestQueue
    private let answers: RenderAnswers
    private var frameCopies: [UInt64: @MainActor (RenderFrameCopyOutcome) -> Void] = [:]
    private var surfaceReads: [UInt64: @MainActor (RenderPixelCapture?) -> Void] = [:]
    /// Why a renderer can do no more work, once one cannot. The first
    /// reason heard stays.
    package private(set) var failure: RendererFailure?
    /// The device of the renderer at the place given, not the primary GPU's,
    /// was lost for good: the desktop goes on without that GPU.
    package var onRendererLost: (@MainActor (Int) -> Void)?

    /// - Parameters:
    ///   - requests: Takes what the desktop asks to the renderers.
    ///   - answers: Where everything the renderers have to say waits.
    package init(requests: any RendererRequestQueue, answers: RenderAnswers) {
        self.requests = requests
        self.answers = answers
        for place in requests.renderDevices.keys { watch(place) }
    }

    /// The renderer at `place` joined: hear when it stalls or loses its
    /// device.
    package func rendererJoined(_ place: Int) { watch(place) }

    private func watch(_ place: Int) {
        requests.post(to: place) { [answers, weak self] renderer in
            renderer.onStall = { answers.add { self?.fail(.stalled) } }
            renderer.onDeviceLost = { answers.add { self?.lost(place) } }
        }
    }

    /// Run `request` on every renderer.
    private func everywhere(_ request: @escaping @Sendable (CompositorRenderer) -> Void) {
        for place in requests.renderDevices.keys.sorted() { requests.post(to: place, request) }
    }

    /// The places of the renderers that draw `outputs`, the primary GPU's when
    /// none draws any of them.
    private func renderers(drawing outputs: some Sequence<UInt64>) -> [Int] {
        let places = Set(outputs.compactMap(requests.renderer(drawing:)))
        return places.isEmpty ? [primaryRenderPlace] : places.sorted()
    }

    /// The renderers whose devices sample `buffer`'s layout, the primary GPU's
    /// first.
    private func renderers(sampling buffer: RenderDmabuf) -> [Int] {
        renderers(
            sampling: RenderDmabufFormat(format: buffer.drmFormat, modifier: buffer.modifier))
    }

    private func renderers(sampling layout: RenderDmabufFormat) -> [Int] {
        requests.renderDevices.filter { _, device in
            device.sampledFormats.contains {
                $0.format == layout.format && $0.modifier == layout.modifier
            }
        }.keys.sorted()
    }

    private func fail(_ reason: RendererFailure) {
        if failure == nil { failure = reason }
    }

    /// A GPU's device was lost for good: the primary GPU's ends the
    /// compositor, any other GPU's leaves the desktop.
    private func lost(_ place: Int) {
        guard place != primaryRenderPlace else { return fail(.deviceLost) }
        onRendererLost?(place)
    }

    /// Give the desktop every answer that waits.
    package func deliverAnswers() { answers.deliver() }

    /// The machine is short of memory: have every renderer let go of what it
    /// can draw again.
    package func relieveMemory() { everywhere { $0.relieveMemory() } }

    /// Hands what the renderer says of the copy `id` to whoever asked.
    private func copyReport(_ id: UInt64) -> @Sendable (RenderFrameCopyOutcome) -> Void {
        { [answers, weak self] outcome in
            answers.add { self?.frameCopies.removeValue(forKey: id)?(outcome) }
        }
    }

    /// Hands what the renderer says of the read `id` to whoever asked.
    private func readReport(_ id: UInt64) -> @Sendable (RenderPixelCapture?) -> Void {
        { [answers, weak self] pixels in
            answers.add { self?.surfaceReads.removeValue(forKey: id)?(pixels) }
        }
    }
}

extension DesktopRenderService: CompositorRenderService {
    package func renderDevice(drawing outputID: UInt64) -> Int? {
        requests.renderer(drawing: outputID)
    }

    /// Staging is the primary GPU's memory, which every other GPU imports.
    package func requestClientStaging(
        byteCount: Int, answer: @escaping @MainActor ((any ClientStaging)?) -> Void
    ) {
        requests.post(to: primaryRenderPlace) { [answers] renderer in
            let staging = Trace.zone("Wayland snapshot allocation") {
                renderer.makeClientStaging(byteCount: byteCount)
            }
            answers.add { answer(staging) }
        }
    }

    package func releaseClientStaging(
        _ free: @escaping @Sendable () -> Void, freed: @escaping @MainActor () -> Void
    ) {
        requests.post(to: primaryRenderPlace) { [answers] _ in
            free()
            answers.add(freed)
        }
    }

    /// Every renderer hears of the upload, and transfers it where its own
    /// outputs show the surface.
    package func importShm(_ id: UInt32, upload: ClientUpload, content: UInt64) {
        everywhere {
            $0.registerClientUpload(
                clientSurfaceID: UInt64(id), upload: upload, content: content)
        }
    }

    /// The renderer at `place` alone hears of the upload, which every other
    /// renderer heard of before it joined.
    package func replayShm(_ id: UInt32, upload: ClientUpload, content: UInt64, on place: Int) {
        requests.post(to: place) {
            $0.registerClientUpload(
                clientSurfaceID: UInt64(id), upload: upload, content: content)
        }
    }

    /// Every renderer that samples the buffer's layout hears of it, and
    /// imports it where its own outputs show the surface; one that does not
    /// shows nothing of the surface. A buffer no renderer samples is refused
    /// at once.
    package func importDmabuf(
        _ request: RenderDmabufImport, refused: @escaping @MainActor () -> Void,
        retired: @escaping @MainActor () -> Void
    ) {
        guard !renderers(sampling: request.buffer).isEmpty else {
            answers.add(refused)
            answers.add(retired)
            return
        }
        // The renderers can hold the buffer for longer than this service
        // lives, or end before they read it. Its client gets it back once the
        // last lets go. A renderer refuses the buffer when it cannot import
        // it, now or on a device that replaces a lost one.
        let attachment = ClientAttachment(
            refused: { [answers] in answers.add(refused) },
            retired: { [answers] in answers.add(retired) })
        everywhere { renderer in renderer.importDmabuf(request, attachment: attachment) }
    }

    /// The first renderer among `sources` that samples the buffer, the
    /// primary GPU's when it does, copies it; the copy reaches the others in
    /// the desktop's next turn.
    package func carryDmabuf(
        _ id: UInt32, layout: RenderDmabufFormat, content: UInt64, from sources: Set<Int>,
        to places: Set<Int>
    ) {
        guard
            let source = renderers(sampling: layout).first(where: {
                sources.contains($0) && !places.contains($0)
            })
        else { return }
        requests.post(to: source) { [answers, weak self] renderer in
            guard
                let image = renderer.carryClientContent(
                    clientSurfaceID: UInt64(id), content: content)
            else { return }
            answers.add { self?.show(image, on: places) }
        }
    }

    private func show(_ image: CarriedClientImage, on places: Set<Int>) {
        for place in places.sorted() {
            requests.post(to: place) { $0.showCarriedImage(image) }
        }
    }

    package func releaseClientSurface(_ id: UInt32) {
        guard id != 0 else { return }
        everywhere { $0.releaseSurfaceTexture(clientSurfaceID: UInt64(id)) }
    }

    package func setSurfaceColor(_ id: UInt32, _ color: SurfaceColor?) {
        guard id != 0 else { return }
        everywhere { $0.setClientSurfaceColor(clientSurfaceID: UInt64(id), color) }
    }

    package func setSurfaceEncoding(_ id: UInt32, _ encoding: YCbCrEncoding) {
        guard id != 0 else { return }
        everywhere { $0.setClientSurfaceEncoding(clientSurfaceID: UInt64(id), encoding) }
    }

    /// The renderers that sample the buffer's layout try it in turn, the
    /// primary GPU's first, until one imports it.
    package func probeDmabuf(
        _ buffer: RenderDmabuf, answer: @escaping @MainActor (Bool) -> Void
    ) {
        probe(buffer, on: renderers(sampling: buffer)[...], answer: answer)
    }

    /// A renderer that left meanwhile is passed over.
    private func probe(
        _ buffer: RenderDmabuf, on places: ArraySlice<Int>,
        answer: @escaping @MainActor (Bool) -> Void
    ) {
        guard let place = places.first else { return answers.add { answer(false) } }
        let rest = places.dropFirst()
        let posted = requests.post(to: place) { [answers, weak self] renderer in
            let importable = renderer.canImport(buffer)
            answers.add {
                guard !importable, !rest.isEmpty, let self else { return answer(importable) }
                self.probe(buffer, on: rest, answer: answer)
            }
        }
        if !posted { probe(buffer, on: rest, answer: answer) }
    }

    package func releaseDmabuf(_ buffer: RenderDmabuf) {
        everywhere { $0.releaseImports(of: buffer) }
    }

    /// The output's own renderer copies its frame.
    package func requestFrameCopy(
        _ id: UInt64, _ copy: RenderFrameCopy,
        completion: @escaping @MainActor (RenderFrameCopyOutcome) -> Void
    ) {
        frameCopies[id] = completion
        let report = copyReport(id)
        guard let place = requests.renderer(drawing: copy.outputID),
            requests.post(
                to: place,
                { renderer in
                    if !renderer.copyFrame(id, copy, completion: report) { report(.failed) }
                })
        else { return report(.failed) }
    }

    package func releaseWaitingFrameCopy(_ id: UInt64, cursor: OutputCursor?) {
        everywhere { $0.releaseWaitingFrameCopy(id, cursor: cursor) }
    }

    /// The renderer of the output whose resources the copy draws at copies
    /// the layers, the primary GPU's when no renderer draws that output. Every
    /// renderer takes the publication.
    package func requestLayerCopy(
        _ id: UInt64, _ copy: RenderLayerCopy, of publication: ScenePublication,
        completion: @escaping @MainActor (RenderFrameCopyOutcome) -> Void
    ) {
        frameCopies[id] = completion
        let report = copyReport(id)
        let copying = renderers(drawing: [copy.outputID])[0]
        var copied = false
        for place in requests.renderDevices.keys.sorted() {
            let posted = requests.post(to: place) { renderer in
                // Also for a copy refused below: the next publication carries
                // only the damage since this one.
                renderer.adopt(publication)
                guard place == copying else { return }
                if !renderer.copyLayers(id, copy, adopted: publication, completion: report) {
                    report(.failed)
                }
            }
            if place == copying { copied = posted }
        }
        if !copied { report(.failed) }
    }

    package func cancelFrameCopy(_ id: UInt64) {
        frameCopies[id] = nil
        everywhere { $0.cancelFrameCopy(id) }
    }

    /// The primary GPU's renderer reads the surface.
    package func beginReadSurface(
        _ id: UInt64, clientSurfaceID: UInt32,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) {
        surfaceReads[id] = completion
        let report = readReport(id)
        requests.post(to: primaryRenderPlace) { renderer in
            if !renderer.readSurface(id, clientSurfaceID: clientSurfaceID, completion: report) {
                report(nil)
            }
        }
    }

    package func cancelReadSurface(_ id: UInt64) {
        surfaceReads[id] = nil
        requests.post(to: primaryRenderPlace) { $0.cancelReadSurface(id) }
    }

    /// The renderer of each output in `outputs` takes a picture of its own,
    /// the primary GPU's when none draws one of them. The snapshot failed once
    /// every one of them failed.
    package func captureSurfaceSnapshot(
        _ snapshot: SnapshotHandle, of clientSurfaceID: UInt32, shownOn outputs: Set<UInt64>,
        failed: @escaping @MainActor () -> Void
    ) {
        let places = renderers(drawing: outputs)
        let tally = SnapshotTally(waiting: places.count, failed: failed)
        for place in places {
            let posted = requests.post(to: place) { [answers] renderer in
                let taken = renderer.captureSurfaceSnapshot(snapshot, of: clientSurfaceID)
                answers.add { tally.hear(taken: taken) }
            }
            if !posted { answers.add { tally.hear(taken: false) } }
        }
    }
}

/// The renderers a snapshot still waits for, and whether one took it.
@MainActor
private final class SnapshotTally {
    private var waiting: Int
    private var taken = false
    private let failed: @MainActor () -> Void

    init(waiting: Int, failed: @escaping @MainActor () -> Void) {
        self.waiting = waiting
        self.failed = failed
    }

    func hear(taken: Bool) {
        self.taken = self.taken || taken
        waiting -= 1
        if waiting == 0, !self.taken { failed() }
    }
}

extension BitmeadowCompositorServer {
    /// Give the desktop `service`, what each render device of `devices` can
    /// do, by its renderer's place, and client synchronization on the
    /// primary GPU's render node, which stays for the session.
    func install(
        _ service: DesktopRenderService, on devices: [Int: RenderDeviceIdentity],
        synchronization: DrmClientSynchronization
    ) {
        renderService = service
        renderDevices = devices.mapValues(RenderDeviceFacts.init)
        clientSynchronization = synchronization
    }
}

extension RenderDeviceFacts {
    /// What `device` can do.
    init(_ device: RenderDeviceIdentity) {
        self.init(
            mainDevice: device.nodeID,
            sampledFormats: device.sampledFormats.map {
                RenderDmabufFormat(format: $0.format, modifier: $0.modifier)
            },
            prepareColorSpace: { $0.preparedForRendering() })
    }
}
