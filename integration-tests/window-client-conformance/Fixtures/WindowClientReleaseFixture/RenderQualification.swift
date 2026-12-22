#if os(Linux)
import Dispatch
import Glibc
import NucleusApplicationEvents
import NucleusSynchronization
import NucleusWindowClientHost
import NucleusWindowClientWayland
import RenderModel
import WaylandClientDispatch
import WindowClientRender

/// These barriers are only in the test process. Control never enters the
/// renderer from the UI or the connection while its owner is suspended.
private final class Barriers: Sendable {
    let entered = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)
    let progress = DispatchSemaphore(value: 0)
    let commits = Lock<[UInt64]>([])
    let owner = Lock<pthread_t?>(nil)
    /// Count the frames drawn and hold none of them.
    let still: Bool

    init(still: Bool) { self.still = still }

    func observe(_ event: WindowRenderMilestone) {
        owner.withLock { thread in
            if thread == nil { thread = pthread_self() }
            precondition(thread == pthread_self())
        }
        if still {
            switch event {
            case .committed(let revision): commits.withLock { $0.append(revision) }
            case .recording: progress.signal()
            case .retiring: break
            }
            return
        }
        switch event {
        case .committed(let revision):
            commits.withLock { $0.append(revision) }
            progress.signal()
        case .recording, .retiring:
            if commits.withLock({ $0.count == 1 }) {
                entered.signal()
                precondition(resume.wait(timeout: .now() + 15) == .success)
            }
        }
    }
}

@MainActor
private final class Receiver: NucleusDesktopSeatDelegate {
    var count = 0
    func seat(_ seat: NucleusDesktopSeat, didProduce event: ApplicationInputEvent) {
        MainActor.preconditionIsolated()
        count += 1
    }
}

@MainActor
func qualifyRendering(layer: Bool, still: Bool) async -> Int32 {
    guard let wake = NucleusDesktopRenderWakeSink(),
        let host = await NucleusDesktopHost(
            configuration: .init(enableVulkanValidation: true),
            asyncRenderWakeSink: wake),
        let seat = NucleusDesktopSeat(client: host.wayland)
    else { fail("startup") }
    let renderer = host.renderer
    let receiver = Receiver()
    seat.delegate = receiver
    let client = host.wayland
    let window =
        layer
        ? nil
        : try? host.createWindow(
            configuration: .init(title: "Render gate", applicationID: "org.nucleus.gate"))
    let panel =
        layer
        ? NucleusDesktopLayerSurface(
            client: client,
            config: .init(
                layer: .top, anchor: [.top, .left, .right], width: 0, height: 64,
                exclusiveZone: 64, namespace: "render-gate"), output: nil) : nil
    defer { withExtendedLifetime((panel, window, seat)) {} }
    guard roundtrip(client) == 0, roundtrip(client) == 0,
        let surface = window?.surface ?? panel?.wlSurface
    else { fail("configure") }
    let width = Int32(panel?.configuredWidth ?? 320)
    let height = Int32(panel?.configuredHeight ?? 240)
    var mapping: WaylandProxy<WlBufferClient>?
    defer { withExtendedLifetime(mapping) {} }
    do {
        try panel?.scale.setLogicalSize(width: width, height: height)
        try window?.setDestinationSize(width: width, height: height)
        try window?.setContentGeometry(width: width, height: height)
        if window != nil {
            // Mapping activates a toplevel and can issue another configure.
            // Resolve that policy decision before deliberately holding UI.
            mapping = try map(surface, on: client, width: width, height: height)
            guard roundtrip(client) == 0 else { fail("activation configure") }
        }
    } catch { fail("geometry") }
    guard
        let output = renderer.addSurface(
            waylandSurface: surface, window: window, width: width,
            height: height, scale: 1, presentationContextID: 1)
    else { fail("output") }
    defer { withExtendedLifetime(output) {} }
    let barriers = Barriers(still: still)
    renderer.observeRendering { barriers.observe($0) }
    let store = host.retainedStore
    var transaction = RenderModel.Transaction(contextId: ContextID(raw: 1))
    transaction.created = [LayerCreated(nodeId: 1, kind: .container, bounds: Bounds(w: 64, h: 64))]
    transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
    if !still {
        // The fade shows only on a layer that draws something.
        var fill = LayerPropertyUpdate(nodeId: 1)
        fill.backgroundColor = .init(0.3, 0.3, 0.3, 1)
        transaction.propertyUpdates = [fill]
    }
    _ = store.ingest(transaction)
    renderer.setSurfaceRoot(1, forSurface: output.id, label: "gate")
    func animate(_ id: UInt64) {
        store.addAnimation(
            layerId: 1,
            AnimationRecord(
                id: AnimationID(raw: id), layerId: 1,
                animation: .basic(
                    BasicAnimation(
                        keyPath: .opacity, fromValue: 0.2, toValue: 1,
                        duration: 120, timingFunction: .linear)), beginTimePending: true))
    }
    animate(1)
    renderer.renderDueSurfaces(targets: renderer.frameTargets(), ticking: [[output.id]])
    if still {
        // The layer is empty, so no step of its fade changes a pixel. The
        // renderer keeps sampling it while this actor never yields, and
        // submits no image beyond those that first map the surface.
        for frame in 1...60 {
            guard barriers.progress.wait(timeout: .now() + 5) == .success else {
                fail("the animation stopped after \(frame - 1) frames")
            }
        }
        let images = barriers.commits.withLock { $0.count }
        guard images <= 3 else { fail("\(images) images for 60 unchanged frames") }
        renderer.stop()
        await renderer.termination.wait()
        guard renderer.validation?.errorCount == 0, roundtrip(client) == 0 else {
            fail("shutdown")
        }
        print("render gate passed")
        return 0
    }
    for phase in ["recording", "retirement"] {
        guard barriers.entered.wait(timeout: .now() + 15) == .success else {
            fail(
                "enter \(phase) commits=\(barriers.commits.withLock { $0 }) permit=\(surface.presentationPermit != nil)"
            )
        }
        defer { barriers.resume.signal() }
        let start = receiver.count
        print("held " + phase)
        fflush(nil)
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            guard roundtrip(client) == 0 else { fail("sync " + phase) }
        } while receiver.count == start && ContinuousClock.now < deadline
        guard receiver.count > start else { fail("input " + phase) }
        for i in 2...10 { animate(UInt64(i) + (phase == "recording" ? 0 : 10)) }
    }
    // No actor turn or new publication between initial submission and
    // these commits. The peer has to grant two more frame callbacks.
    for _ in 0..<3 {
        guard barriers.progress.wait(timeout: .now() + 15) == .success else {
            fail("retained frame")
        }
    }
    let first = barriers.commits.withLock { Array($0.prefix(3)) }
    guard Set(first).count == 1 else { fail("unexpected publication") }
    let deadline = ContinuousClock.now + .seconds(10)
    while renderer.frameTargets().isEmpty && ContinuousClock.now < deadline { await Task.yield() }
    renderer.renderDueSurfaces(targets: renderer.frameTargets())
    let latest = store.revision
    guard latest > first[0] else { fail("revision") }
    while !barriers.commits.withLock({ $0.contains(latest) }) {
        guard barriers.progress.wait(timeout: .now() + 15) == .success,
            ContinuousClock.now < deadline
        else { fail("newest frame") }
    }
    renderer.stop()
    await renderer.termination.wait()
    guard renderer.validation?.errorCount == 0, roundtrip(client) == 0 else { fail("shutdown") }
    print("render gate passed")
    return 0
}

/// Move one square around a still background, a frame at a time, so every
/// buffer of the pool is reused with an earlier square in it. Then keep the
/// last frame up until told to end.
@MainActor
func presentSparseEdits() async -> Int32 {
    guard let wake = NucleusDesktopRenderWakeSink(),
        let host = await NucleusDesktopHost(
            configuration: .init(enableVulkanValidation: true), asyncRenderWakeSink: wake),
        let window = try? host.createWindow(
            configuration: .init(title: "Sparse edits", applicationID: "org.nucleus.sparse"))
    else { fail("startup") }
    let client = host.wayland
    let renderer = host.renderer
    let width: Int32 = 320
    let height: Int32 = 240
    guard roundtrip(client) == 0, roundtrip(client) == 0 else { fail("configure") }
    let surface = window.surface
    var mapping: WaylandProxy<WlBufferClient>?
    defer { withExtendedLifetime(mapping) {} }
    do {
        try window.setDestinationSize(width: width, height: height)
        try window.setContentGeometry(width: width, height: height)
        // Mapping can bring another configure, which would refuse the frame
        // in flight.
        mapping = try map(surface, on: client, width: width, height: height)
        guard roundtrip(client) == 0 else { fail("activation configure") }
    } catch { fail("geometry") }
    guard
        let output = renderer.addSurface(
            waylandSurface: surface, window: window, width: width, height: height, scale: 1,
            presentationContextID: 1)
    else { fail("output") }
    defer { withExtendedLifetime((output, window)) {} }
    let commits = DispatchSemaphore(value: 0)
    renderer.observeRendering { if case .committed = $0 { commits.signal() } }

    let store = host.retainedStore
    func fill(_ id: UInt64, _ gray: Float) -> LayerPropertyUpdate {
        var update = LayerPropertyUpdate(nodeId: id)
        update.backgroundColor = .init(gray, gray, gray, 1)
        return update
    }
    var scene = RenderModel.Transaction(contextId: ContextID(raw: 1))
    scene.created = [
        LayerCreated(
            nodeId: 1, kind: .container, bounds: Bounds(w: Float(width), h: Float(height))),
        LayerCreated(nodeId: 2, kind: .container, bounds: Bounds(w: 24, h: 24)),
    ]
    scene.inserted = [
        LayerInserted(nodeId: 1, parentId: 0, index: 0),
        LayerInserted(nodeId: 2, parentId: 1, index: 0),
    ]
    scene.propertyUpdates = [fill(1, 0.25), fill(2, 0.35)]
    _ = store.ingest(scene)
    renderer.setSurfaceRoot(1, forSurface: output.id, label: "sparse")

    for step in 0..<24 {
        // The last step is the corner the test looks for.
        let column = step == 23 ? 12 : (step * 5) % 13
        let row = step == 23 ? 9 : (step * 7) % 10
        var move = RenderModel.Transaction(contextId: ContextID(raw: 1))
        var update = LayerPropertyUpdate(nodeId: 2)
        update.position = Point2D(x: Float(column * 24), y: Float(row * 24))
        move.propertyUpdates = [update]
        _ = store.ingest(move)
        let deadline = ContinuousClock.now + .seconds(5)
        while renderer.frameTargets().isEmpty && ContinuousClock.now < deadline {
            await Task.yield()
        }
        renderer.renderDueSurfaces(targets: renderer.frameTargets())
        while commits.wait(timeout: .now()) != .success {
            guard ContinuousClock.now < deadline else { fail("step \(step) was not committed") }
            await Task.yield()
        }
    }
    print("sparse edits shown")
    fflush(nil)
    signal(SIGTERM, SIG_IGN)
    let ended = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
    await withCheckedContinuation { done in
        ended.setEventHandler { @Sendable in done.resume() }
        ended.resume()
    }
    ended.cancel()
    renderer.stop()
    await renderer.termination.wait()
    guard renderer.validation?.errorCount == 0, roundtrip(client) == 0 else { fail("shutdown") }
    return 0
}
#endif
