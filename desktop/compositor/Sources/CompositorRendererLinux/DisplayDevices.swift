//
// The display devices of the session's seat, and the GPUs that render for
// them, as they come, change and go. A device is open while it shows a
// display, and a GPU other than the primary one renders while a device it
// draws for is open, so a GPU none of whose displays shows, because none is
// connected or the desktop turned them off, is not kept awake by the
// session. A closed device keeps what it offered when last read, so its
// displays are still proposed, and showing one opens it. udev names the
// device a hotplug concerns, and the probe reads that device's connectors on
// a thread of its own: a driver may take a long time to read a display, as
// nvidia-drm's firmware path did for up to about 110 ms, and neither the main
// thread nor any display's own waits for it.

import Drm
import Glibc
import Tracy

/// A display device of the session's seat, open or not.
struct SeatDisplay: Sendable {
    /// Its primary node.
    let path: String
    /// The render node of the GPU that renders for it.
    let renderPath: String
    /// udev reported a hotplug of it, or the session resumed, since it was
    /// last read.
    var isStale: Bool
    /// What it offered when last read while closed, or when it closed: its
    /// pipelines and the displays connected to it. Nil while it is open, and
    /// when it could not be read.
    var inventory: DrmTopologyInventory?
    /// What the pending proposal planned for it while closed.
    var pendingTopology: (inventory: DrmTopologyInventory, result: DrmTopologyPlanningResult)?

    init(path: String, renderPath: String, isStale: Bool) {
        self.path = path
        self.renderPath = renderPath
        self.isStale = isStale
    }
}

/// A display device of the session's seat that bring-up left closed.
package struct ClosedDisplay: Sendable, Equatable {
    /// Its primary node.
    package let path: String
    /// The render node of the GPU that renders for it.
    package let renderPath: String
    /// Whether a display may be connected to it: discovery could not read
    /// it. One known to have none is read again only once udev reports a
    /// hotplug of it.
    package let mayShowDisplays: Bool

    package init(path: String, renderPath: String, mayShowDisplays: Bool) {
        self.path = path
        self.renderPath = renderPath
        self.mayShowDisplays = mayShowDisplays
    }
}

/// The session's seat, the display devices of it that bring-up left closed,
/// and how to open one.
package struct SeatDisplays {
    /// The seat's name.
    package let name: String
    package let closed: [ClosedDisplay]
    /// Whether a display device that arrives on the seat joins the session:
    /// false when the session was named the devices it shows.
    package let takesArrivals: Bool
    /// The render node of the GPU that renders for display devices without a
    /// GPU of their own; nil leaves them to the primary GPU.
    package let copyingGPU: String?
    /// Opens a display device's primary node through the seat; negative
    /// when it cannot.
    package let open: @MainActor (String) -> Int32

    package init(
        name: String, closed: [ClosedDisplay] = [], takesArrivals: Bool = false,
        copyingGPU: String? = nil, open: @escaping @MainActor (String) -> Int32 = { _ in -1 }
    ) {
        self.name = name
        self.closed = closed
        self.takesArrivals = takesArrivals
        self.copyingGPU = copyingGPU
        self.open = open
    }
}

/// Reads display devices' connectors, on a thread of its own.
final class DisplayProbe: ThreadResident {
    func turn() -> OwnerThread.Wait { OwnerThread.Wait() }

    /// What `device` offers now: its pipelines and the displays connected to
    /// it. Nil when it cannot be read.
    func read(_ device: DrmDeviceLifetime) -> DrmTopologyInventory? {
        guard DrmCapabilities.enableAtomicModesetting(fd: device.fileDescriptor) else {
            return nil
        }
        return DrmTopologyDiscovery.scan(fd: device.fileDescriptor)
    }
}

/// Owns the probe.
typealias ProbeOwner = ThreadOwner<DisplayProbe>

@MainActor
extension DRMScanoutPresenter {
    // MARK: - Hotplug

    /// Take udev's reports of DRM nodes. Returns whether the outputs need
    /// reconciling: a display device of the seat came, had a display connect
    /// or leave, or went, or a GPU that renders went. Nothing is read here.
    package func hear(_ events: [DrmNodeEvent]) -> Bool {
        var changed = false
        for event in events {
            let known = seatDisplays.firstIndex { $0.path == event.path }
            switch event.action {
            case .hotplug:
                guard let known else { continue }
                seatDisplays[known].isStale = true
                changed = true
            case .removed:
                if let known { seatDisplays.remove(at: known) }
                if let renderer = rendererPlace(rendering: event.path) {
                    rendererDrmLog.info("render device \(event.path) is gone")
                    // The primary GPU's loss reaches the session through its
                    // device.
                    if loseRenderer(at: renderer) { changed = true }
                    continue
                }
                guard let place = places[event.path], displays[place]?.isGone == false else {
                    continue
                }
                rendererDrmLog.info("display device \(event.path) is gone")
                lose(place)
                changed = true
            case .added:
                guard known == nil, takesArrivals, event.seat == seat,
                    let renderPath = renderPath(ofAddedDisplay: event.path)
                else { continue }
                rendererDrmLog.info(
                    "display device \(event.path) arrived, rendered by \(renderPath)")
                seatDisplays.append(
                    SeatDisplay(path: event.path, renderPath: renderPath, isStale: true))
                changed = true
            }
        }
        return changed
    }

    /// The render node of the GPU that renders for the display device that
    /// arrived at `path`: its own GPU's, or the copying GPU's when it has
    /// none. Nil when `path` is no display device.
    private func renderPath(ofAddedDisplay path: String) -> String? {
        guard path.split(separator: "/").last?.hasPrefix("card") == true,
            let candidate = DrmDeviceEnumerator.candidate(primaryPath: path)
        else { return nil }
        return candidate.renderPath ?? copyingGPU
    }

    /// Have the next reconcile read the display device at `path` again.
    func markStale(_ path: String) {
        if let index = seatDisplays.firstIndex(where: { $0.path == path }) {
            seatDisplays[index].isStale = true
        }
    }

    /// The open display device at `place` is gone: it takes no frame more,
    /// and its outputs are let go of without asking it.
    func lose(_ place: Int) {
        displays[place]?.isGone = true
        for outputID in outputs.keys where DeviceConnector(outputID: outputID).device == place {
            outputs[outputID]?.isStale = true
        }
    }

    /// The place of the renderer on the GPU whose render node is at `path`,
    /// while the GPU is there.
    func rendererPlace(rendering path: String) -> Int? {
        renderers.first { $0.value.path == path && !$0.value.isGone }?.key
    }

    /// The GPU of the renderer at `place` is gone, or its device was lost
    /// for good. The renderer takes no request more, every display device it
    /// draws for goes with its outputs, and it leaves once they closed,
    /// without waiting for the GPU. Returns whether the outputs need
    /// reconciling: false for a renderer lost before, and for the primary
    /// GPU's, which the session cannot go on without and whose loss reaches
    /// it through the device.
    package func loseRenderer(at place: Int) -> Bool {
        guard place != primaryRenderPlace, let renderer = renderers[place], !renderer.isGone
        else { return false }
        rendererDrmLog.error("render device \(renderer.path) is lost; its displays go")
        renderers[place]?.isGone = true
        onRendererLeft?(place)
        for (display, presented) in displays where presented.renderer == place {
            lose(display)
        }
        return true
    }

    // MARK: - Reading

    /// Read every display device of the seat that changed since it was last
    /// read. A closed one is opened to read it and closes again: showing one
    /// of its displays opens it.
    func readStaleDisplays() async {
        let stale = seatDisplays.filter(\.isStale)
        for index in seatDisplays.indices { seatDisplays[index].isStale = false }
        for entry in stale {
            guard state.admitsChanges else {
                // The next reconcile reads what this one did not.
                markStale(entry.path)
                continue
            }
            if let place = places[entry.path], let presented = displays[place] {
                // A device that left takes its place again only once it
                // closed.
                guard !presented.isGone else {
                    markStale(entry.path)
                    continue
                }
                let device = presented.device
                let inventory = await prober.run { $0.read(device) } ?? nil
                guard displays[place]?.device === device else { continue }
                if inventory == nil {
                    rendererDrmLog.error("display device \(entry.path) could not be read")
                }
                displays[place]?.inventory = inventory
            } else {
                await readClosed(entry)
            }
        }
    }

    /// Read the closed display device `entry` names: open its node, read what
    /// it offers and close it again. The displays connected to it are
    /// proposed from what it offered, and showing one opens it.
    private func readClosed(_ entry: SeatDisplay) async {
        let descriptor = openNode(entry.path)
        var inventory: DrmTopologyInventory?
        if descriptor >= 0 {
            let device = DrmDeviceLifetime(adopting: descriptor, close: closeNode)
            inventory = await prober.run { $0.read(device) } ?? nil
            if inventory == nil {
                rendererDrmLog.error("display device \(entry.path) could not be read")
            }
        } else {
            rendererDrmLog.error(
                "display device \(entry.path) could not be opened through the seat")
        }
        guard let index = seatDisplays.firstIndex(where: { $0.path == entry.path }) else {
            return
        }
        guard state.admitsChanges else {
            markStale(entry.path)
            return
        }
        seatDisplays[index].inventory = inventory
        if inventory?.connectors.isEmpty == false, places[entry.path] == nil {
            places[entry.path] = places.count
        }
    }

    /// Open the closed display device at `place` to show a display of it,
    /// which the pending proposal `generation` planned, and start a renderer
    /// on its GPU when none runs.
    func show(_ place: Int, for generation: UInt64) async throws(OutputAttachFailure) {
        guard state.admitsChanges else { throw .backendInactive }
        guard
            let index = seatDisplays.firstIndex(where: { places[$0.path] == place }),
            let pending = seatDisplays[index].pendingTopology,
            pending.result.snapshot.generation == generation
        else { throw .staleProposal }
        let entry = seatDisplays[index]
        let descriptor = openNode(entry.path)
        guard descriptor >= 0 else {
            rendererDrmLog.error(
                "display device \(entry.path) could not be opened through the seat")
            throw .displayUnavailable
        }
        let device = DrmDeviceLifetime(adopting: descriptor, close: closeNode)
        var running = rendererPlace(rendering: entry.renderPath)
        if running == nil { running = await joinRenderer(entry.renderPath) }
        guard let renderer = running else {
            throw state.admitsChanges ? .displayUnavailable : .backendInactive
        }
        do {
            try await join(
                device, path: entry.path, renderer: renderer, inventory: pending.inventory)
        } catch {
            rendererDrmLog.error("display device \(entry.path) could not be shown: \(error)")
            await releaseIfIdle(renderer)
            throw .displayUnavailable
        }
        displays[place]?.pendingTopology = pending
        if let index = seatDisplays.firstIndex(where: { $0.path == entry.path }) {
            seatDisplays[index].inventory = nil
            seatDisplays[index].pendingTopology = nil
        }
    }

    // MARK: - Joining and leaving

    /// Start a renderer on the GPU whose render node is at `renderPath`, for a
    /// display device of it that a display connected to. Nil when it cannot
    /// start, or when the session stopped admitting changes meanwhile.
    private func joinRenderer(_ renderPath: String) async -> Int? {
        let place = nextRendererPlace
        nextRendererPlace += 1
        let renderer: PresentedRenderer
        do {
            renderer = try await Self.startRenderer(
                DisplayGPU(renderPath: renderPath, displays: []), at: place,
                settings: rendererSettings)
        } catch {
            rendererDrmLog.error("render device \(renderPath) could not join: \(error)")
            return nil
        }
        guard state.admitsChanges else {
            await renderer.owner.end()
            return nil
        }
        // In one turn with the notice, so every request from here on reaches
        // it, and none before does.
        renderers[place] = renderer
        hearBuffers(of: renderer)
        onRendererJoined?(place)
        return place
    }

    /// Show the display device `device`, open at `path`, through the renderer
    /// at `renderer` from the next reconcile. `inventory` is what it offered
    /// when read; nil has the next reconcile read it.
    func join(
        _ device: DrmDeviceLifetime, path: String, renderer: Int,
        inventory: DrmTopologyInventory? = nil
    ) async throws(DisplayBringUpFailure) {
        // Atomic properties are hidden until this open file opts in. The
        // descriptor used to probe the inventory may already be closed.
        guard DrmCapabilities.enableAtomicModesetting(fd: device.fileDescriptor) else {
            throw .atomicModesettingUnavailable(device: path)
        }
        let caps = DrmCapabilities.discover(fd: device.fileDescriptor)
        let admission = try DrmDisplayAdmission.admit(
            fd: device.fileDescriptor, path: path, caps: caps)
        let place = places[path] ?? places.count
        places[path] = place
        let rendererOwner = self.renderer(at: renderer).owner
        let renderPath = self.renderer(at: renderer).path
        if !seatDisplays.contains(where: { $0.path == path }) {
            seatDisplays.append(
                SeatDisplay(path: path, renderPath: renderPath, isStale: inventory == nil))
        }
        guard let gbm = GbmDeviceLifetime(drm: device) else { throw .noGBM(device: path) }
        let gemHandles = GemHandleTable(device: device)
        let policy = DisplayDriverPolicy(driver: admission.driver) {
            NvidiaDisplayMemory(display: device)
        }
        let allocation = try await rendererOwner.run {
            frames throws(DisplayBringUpFailure) in
            let allocation = try ScanoutAllocation(
                from: frames.renderer, at: renderPath, to: gbm, at: path)
            frames.join(
                ScanoutDevice(
                    allocation: allocation, gemHandles: gemHandles, clientStorage: policy.storage),
                at: place)
            return allocation
        }
        guard let allocation else { throw .noThread }
        let display = await DisplayOwner.start(named: Self.displayThreadName(path)) {
            DRMDisplayDevice(
                device: device, gbm: gbm, caps: caps, admission: admission, driverPolicy: policy)
        }
        guard let display else {
            _ = await rendererOwner.run { $0.leave(place) }
            throw .noThread
        }
        let answers = answers
        display.post { [weak self] device in
            device.report = { report in
                if case .flipped(let flip) = report { rendererOwner.post { $0.noteFlipped(flip) } }
                let offeredNs = Trace.enabled ? rendererMonotonicNowNs() : 0
                answers.add { self?.hear(report, from: path) }
                // Write the trace after posting so the markers themselves
                // cannot delay this handoff. Match by identity, not slice order.
                if offeredNs != 0, case .visible(let flip, _) = report {
                    let zone = Trace.beginZone("display.feedback")
                    Trace.plot("frame.output", flip.outputID)
                    Trace.plot("frame.generation", flip.outputGeneration)
                    Trace.plot("frame.submission", flip.submissionID)
                    Trace.plot("frame.offered_ns", offeredNs)
                    zone.end()
                }
            }
        }
        displays[place] = PresentedDisplay(
            display: display, renderer: renderer, device: device, path: path, admission: admission,
            copiesFrames: allocation.crossesDevices, clientStorage: policy.storage,
            deviceID: device.deviceID, inventory: inventory)
        rendererDrmLog.info(
            "display device \(path) ready rendered_by=\(renderPath) scanout=\(allocation.name) "
                + "kernel_timestamp_monotonic=\(caps.timestampMonotonic)")
    }

    /// Close every open display device that shows no output: one that is
    /// gone, one no display is connected to any more, and one whose displays
    /// the desktop turned off. One whose displays are still connected keeps
    /// what it offered, so they are still proposed. A device that came back
    /// meanwhile is read in another reconcile.
    package func closeEmptyDisplays() async {
        let leaving = displays.filter { place, _ in
            !outputs.keys.contains { DeviceConnector(outputID: $0).device == place }
        }
        for place in leaving.keys.sorted() { await leave(place) }
        if !leaving.isEmpty, seatDisplays.contains(where: \.isStale) { onDevicesChanged?() }
    }

    /// Close the display device at `place`, which shows no output. Its
    /// renderer lets go of it once the GPU finished every frame, then its
    /// display, and releasing it here closes its node. A renderer that draws
    /// for no other display device leaves with it.
    private func leave(_ place: Int) async {
        guard let presented = displays.removeValue(forKey: place) else { return }
        let renderer = renderer(at: presented.renderer)
        // A GPU that is gone finishes nothing more.
        if !renderer.isGone { _ = await renderer.owner.run { $0.leave(place) } }
        await presented.display.end()
        if !presented.isGone,
            let index = seatDisplays.firstIndex(where: { $0.path == presented.path })
        {
            seatDisplays[index].inventory = presented.inventory
        }
        rendererDrmLog.info("display device \(presented.path) closed")
        await releaseIfIdle(presented.renderer)
    }

    /// End the renderer at `place` if it draws for no display device any
    /// more, letting go of everything it holds: its imports, its caches and
    /// its device, so the GPU can suspend. The primary GPU's stays.
    private func releaseIfIdle(_ place: Int) async {
        guard place != primaryRenderPlace,
            !displays.values.contains(where: { $0.renderer == place }),
            let renderer = renderers.removeValue(forKey: place)
        else { return }
        if !renderer.isGone { onRendererLeft?(place) }
        await renderer.owner.end()
        rendererDrmLog.info("render device \(renderer.path) released")
    }

    /// The name of the thread that commits a display device's frames, such
    /// as `display-card1`: the kernel keeps 15 bytes of a thread's name.
    static func displayThreadName(_ path: String) -> String {
        String(("display-" + (path.split(separator: "/").last.map(String.init) ?? "")).prefix(15))
    }
}
