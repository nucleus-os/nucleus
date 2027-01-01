import CompositorDisplayPlanning
import CompositorServer
import CompositorServerTypes
import CompositorWindowScene
import Layers
import Testing
import WaylandProtocolTypes
import WaylandTestSupport

@testable import CompositorWaylandRuntime

extension PresentationClock {
    /// Compose `serial`'s frame at the next deadline after `nowNs` and flip
    /// it at `presentationNs`, which dates the output's timeline as the
    /// backend's presentation does.
    fileprivate mutating func flip(
        _ serial: UInt64, composingFrom nowNs: UInt64, atNs presentationNs: UInt64,
        readyNs: UInt64? = nil
    ) {
        let frame = FrameRequestID(serial: serial)
        request(.surfaceDamage, nowNs: nowNs)
        guard let tickNs = nextTickNs, tick(nowNs: tickNs, as: frame) != nil else { return }
        let id = DisplaySubmissionID(outputID: 1, outputGeneration: 1, serial: serial)
        submitted(frame, as: id, revision: 0, acceptedNs: tickNs, compiledPipelines: 0)
        var refreshed: RefreshTimeline = timeline
        refreshed.completed(acceptedNs: tickNs, datedNs: presentationNs, isFrame: true)
        let shown = completed(id, readyNs: readyNs, on: refreshed, nowNs: presentationNs)
        if let shown { presented(shown, atNs: presentationNs) }
    }
}

/// A router graph with two 640×480 outputs side by side, a wire client bound
/// to `wp_fifo_manager_v1` and `wp_commit_timing_manager_v1`, and a stepped
/// clock the outputs read. Each update a test commits sets the surface's
/// buffer scale to a marker, so the surface's scale names the latest update
/// that applied.
@MainActor
private final class TimingScene {
    static let leftOutput: UInt64 = 1
    static let rightOutput: UInt64 = 2
    static let refreshNs: UInt64 = 16_666_666

    let graph = WaylandTestGraph()
    let runtime: WaylandRouterRuntime
    let client: WaylandTestClient
    /// The stepped time the outputs read, which the layout and its displays
    /// retain.
    private let time = DesktopTimeSource(steppedFrom: 1_000_000_000)
    var clock: UInt64 {
        get { time.nowNs }
        set { time.advance(toNanoseconds: newValue) }
    }
    private let globals: [(name: UInt32, interface: String, version: UInt32)]
    private var nextObjectID: UInt32 = 3
    private var nextSubmissionID: UInt64 = 1
    private var nextWindowID: UInt64 = 9_000
    private let compositorObject: UInt32 = 3
    private let subcompositorObject: UInt32 = 4
    private let presentationObject: UInt32 = 5
    let fifoManagerObject: UInt32 = 6
    private let timingManagerObject: UInt32 = 7

    var server: BitmeadowCompositorServer { graph.server }
    var compositor: WlCompositor { runtime.compositor }

    init() throws {
        let sink = InMemoryCommitSink()
        runtime = try #require(
            graph.routerRuntime(author: WindowSceneAuthor(commitSinkFactory: { sink })))
        graph.server.layout.time = time
        for (id, x) in [(Self.leftOutput, 0.0), (Self.rightOutput, 640.0)] {
            var mode = WireDisplayMode()
            mode.pixelWidth = 640
            mode.pixelHeight = 480
            mode.refreshMhz = 60_000
            graph.server.applyDisplay(
                OutputState(id: id, name: "Test", mode: mode, logicalX: x),
                primary: id == Self.leftOutput)
        }
        client = try #require(WaylandTestClient(display: runtime.router.display))
        globals = client.globals()
        nextObjectID = 8
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", compositorObject)
        try bind(&setup, "wl_subcompositor", subcompositorObject)
        try bind(&setup, "wp_presentation", presentationObject)
        try bind(&setup, "wp_fifo_manager_v1", fifoManagerObject)
        try bind(&setup, "wp_commit_timing_manager_v1", timingManagerObject)
        client.send(setup)
        client.pump()
        _ = client.drainEvents()
    }

    private func bind(_ builder: inout WireBuilder, _ interface: String, _ id: UInt32) throws {
        let global = try #require(globals.first { $0.interface == interface })
        builder.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
            $0.uint(global.name)
            $0.string(interface)
            $0.uint(global.version)
            $0.newId(id)
        }
    }

    func allocateObject() -> UInt32 {
        defer { nextObjectID += 1 }
        return nextObjectID
    }

    func send(_ build: (inout WireBuilder) -> Void) -> [WireMessage] {
        var request = WireBuilder()
        build(&request)
        client.send(request)
        client.pump()
        return client.drainEvents()
    }

    /// Creates a surface and returns its wire id and its compositor model.
    func makeSurface() throws -> (wire: UInt32, surface: WlSurface) {
        let wire = allocateObject()
        _ = send { $0.message(object: compositorObject, opcode: 0) { $0.newId(wire) } }
        let surface = try #require(
            compositor.liveSurfaceIDs.lazy
                .compactMap { self.compositor.surface(id: $0) }
                .first { $0.protocolResource?.objectID == wire })
        return (wire, surface)
    }

    /// Makes `child` a synchronized subsurface of `parent`.
    func attachSubsurface(_ child: UInt32, to parent: UInt32) {
        let subsurface = allocateObject()
        _ = send {
            $0.message(object: subcompositorObject, opcode: 1) {
                $0.newId(subsurface)
                $0.object(child)
                $0.object(parent)
            }
        }
    }

    /// Maps a window whose root is `surface` on the left output.
    func mapWindow(_ surface: WlSurface) {
        let rect = WindowRect(x: 40, y: 40, width: 200, height: 100)
        let window = server.createWindow(source: .xdg, id: nextWindowID)
        nextWindowID += 1
        window.surfaceObjectId = surface.objectId
        let size = RenderSize(w: rect.width, h: rect.height)
        window.committedLogicalSize = size
        window.setFrame(rect)
        window.mapped = true
        runtime.feeder.windowMapped(
            surfaceID: surface.objectId,
            x: Double(rect.x), y: Double(rect.y),
            width: rect.width, height: rect.height)
    }

    func fifo(for surface: UInt32) -> UInt32 {
        let fifo = allocateObject()
        _ = send {
            $0.message(object: fifoManagerObject, opcode: 1) {
                $0.newId(fifo)
                $0.object(surface)
            }
        }
        return fifo
    }

    func timer(for surface: UInt32) -> UInt32 {
        let timer = allocateObject()
        _ = send {
            $0.message(object: timingManagerObject, opcode: 1) {
                $0.newId(timer)
                $0.object(surface)
            }
        }
        return timer
    }

    /// The objects one committed update asked for.
    struct Commit {
        var frameCallback: UInt32?
        var feedback: UInt32?
        var events: [WireMessage]
    }

    /// Commits an update setting the buffer scale to `marker`, with the
    /// constraints given, and optionally a frame callback and presentation
    /// feedback.
    @discardableResult
    func commit(
        _ surface: UInt32, marker: Int32,
        fifo: UInt32? = nil, setBarrier: Bool = false, waitBarrier: Bool = false,
        timer: UInt32? = nil, timestamp: UInt64? = nil,
        frameCallback: Bool = false, feedback: Bool = false
    ) -> Commit {
        let callback = frameCallback ? allocateObject() : nil
        let feedbackObject = feedback ? allocateObject() : nil
        let events = send { request in
            request.message(object: surface, opcode: 8) { $0.int(marker) }  // set_buffer_scale
            if let fifo, setBarrier { request.message(object: fifo, opcode: 0) { _ in } }
            if let fifo, waitBarrier { request.message(object: fifo, opcode: 1) { _ in } }
            if let timer, let timestamp {
                request.message(object: timer, opcode: 0) {
                    let seconds = timestamp / 1_000_000_000
                    $0.uint(UInt32(truncatingIfNeeded: seconds >> 32))
                    $0.uint(UInt32(truncatingIfNeeded: seconds))
                    $0.uint(UInt32(timestamp % 1_000_000_000))
                }
            }
            if let callback {
                request.message(object: surface, opcode: 3) { $0.newId(callback) }
            }
            if let feedbackObject {
                request.message(object: presentationObject, opcode: 1) {
                    $0.object(surface)
                    $0.newId(feedbackObject)
                }
            }
            request.message(object: surface, opcode: 6) { _ in }  // commit
        }
        return Commit(frameCallback: callback, feedback: feedbackObject, events: events)
    }

    /// One latch of `outputID` at its repaint deadline, its frame aimed at
    /// `target`, then the frame's submission and presentation at `target`.
    /// `sampling` runs where the output samples the frame's content.
    @discardableResult
    func latch(
        on outputID: UInt64, aimingAt target: UInt64, sampling: () -> Void = {}
    ) -> [WireMessage] {
        let leadNs = server.layout.display(id: outputID)?.clock.leadNs ?? 0
        clock = max(clock, target - leadNs)
        let submissionID = nextSubmissionID
        nextSubmissionID += 1
        graph.host.runtime.latchScene(nowNs: clock, targets: [outputID: target])
        sampling()
        compositor.submitFrame(
            outputID: outputID, outputGeneration: 1, submissionID: submissionID,
            contributions: [],
            shownRootSurfaceIDs: runtime.feeder.shownRootSurfaceIDs(outputID: outputID))
        graph.host.runtime.finishContentLatch(nowNs: clock, targets: [outputID: target])
        clock = max(clock, target)
        server.layout.display(id: outputID)?.clock.flip(
            submissionID, composingFrom: clock, atNs: target)
        compositor.presentSubmittedFrame(
            .init(outputID: outputID, outputGeneration: 1, serial: submissionID),
            timestampNs: target, refreshNs: UInt32(Self.refreshNs), sequence: submissionID,
            flags: 0)
        return client.drainEvents()
    }

    /// The loop's arming before it sleeps: every output is armed for the
    /// latches queued content wants.
    func armLatches() {
        graph.host.runtime.compositor.armLatches()
    }

    /// The next refresh after the clock on the outputs' grid.
    var nextRefresh: UInt64 { clock + Self.refreshNs }
}

/// The `wl_display.error` an event stream carries: the object and the code.
private func protocolError(_ events: [WireMessage]) -> (object: UInt32, code: UInt32)? {
    WireMessage.first(events, object: 1, opcode: 0).map { ($0.u32(0), $0.u32(4)) }
}

/// FIFO barriers and commit timestamps hold a surface's content updates in
/// its queue, released in commit order at the latches their constraints
/// name.
@Suite(.serialized)
@MainActor
struct PresentationTimingTests {
    @Test func aBarrierHoldsTheNextUpdateUntilALatchOfAnOutputShowingTheSurface() throws {
        let scene = try TimingScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let fifo = scene.fifo(for: wire)

        scene.commit(wire, marker: 2, fifo: fifo, setBarrier: true)
        #expect(surface.bufferScale == 2)
        scene.commit(wire, marker: 3, fifo: fifo, setBarrier: true, waitBarrier: true)
        #expect(surface.bufferScale == 2)
        #expect(surface.contentQueue.count == 1)
        // The update waiting arms the output showing the surface, so the
        // latch that clears the barrier comes.
        scene.armLatches()
        #expect(scene.server.layout.display(id: TimingScene.leftOutput)?.clock.hasDemand == true)
        #expect(scene.server.layout.display(id: TimingScene.rightOutput)?.clock.hasDemand == false)

        // A latch of an output that does not show the surface leaves it set.
        scene.latch(on: TimingScene.rightOutput, aimingAt: scene.nextRefresh)
        #expect(surface.bufferScale == 2)

        // The left output's latch shows update 2 for its refresh; the barrier
        // clears once the frame sampled it, and update 3 applies for the
        // next frame.
        scene.latch(on: TimingScene.leftOutput, aimingAt: scene.nextRefresh) {
            #expect(surface.bufferScale == 2)
        }
        #expect(surface.bufferScale == 3)
        #expect(surface.contentQueue.isEmpty)

        // Update 3 set the barrier again: one update per refresh.
        scene.commit(wire, marker: 4, fifo: fifo, setBarrier: true, waitBarrier: true)
        scene.commit(wire, marker: 5, fifo: fifo, setBarrier: true, waitBarrier: true)
        #expect(surface.contentQueue.count == 2)
        scene.latch(on: TimingScene.leftOutput, aimingAt: scene.nextRefresh)
        #expect(surface.bufferScale == 4)
        scene.latch(on: TimingScene.leftOutput, aimingAt: scene.nextRefresh)
        #expect(surface.bufferScale == 5)
    }

    /// A FIFO client's next frame arrives once the frame before it
    /// presented, as an update that waits on the barrier stamped with the
    /// next refresh: the latch that showed its predecessor cleared the
    /// barrier, so it applies at once and shows in the next frame.
    @Test func aFrameCommittedAfterItsPredecessorPresentedShowsInTheNextFrame() throws {
        let scene = try TimingScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let fifo = scene.fifo(for: wire)
        let timer = scene.timer(for: wire)

        scene.commit(wire, marker: 2, fifo: fifo, setBarrier: true)
        scene.latch(on: TimingScene.leftOutput, aimingAt: scene.nextRefresh) {
            #expect(surface.bufferScale == 2)
        }
        for marker in Int32(3)...6 {
            let target = scene.nextRefresh
            // The driver's first commit attaches nothing and only waits.
            scene.commit(wire, marker: marker - 1, fifo: fifo, waitBarrier: true)
            scene.commit(
                wire, marker: marker, fifo: fifo, setBarrier: true, waitBarrier: true,
                timer: timer, timestamp: target)
            #expect(surface.contentQueue.isEmpty)
            scene.latch(on: TimingScene.leftOutput, aimingAt: target) {
                #expect(surface.bufferScale == marker)
            }
        }
    }

    @Test func aWaitWithoutABarrierAppliesAtOnce() throws {
        let scene = try TimingScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let fifo = scene.fifo(for: wire)

        scene.commit(wire, marker: 2, fifo: fifo, waitBarrier: true)
        #expect(surface.bufferScale == 2)
        #expect(surface.contentQueue.isEmpty)
    }

    @Test func aHiddenSurfacesBarrierClearsOnceASecond() throws {
        let scene = try TimingScene()
        let (wire, surface) = try scene.makeSurface()
        let fifo = scene.fifo(for: wire)

        scene.commit(wire, marker: 2, fifo: fifo, setBarrier: true)
        let barrierSet = scene.clock
        scene.commit(wire, marker: 3, fifo: fifo, setBarrier: true, waitBarrier: true)
        #expect(surface.bufferScale == 2)
        #expect(scene.compositor.nextContentDeadlineNs == barrierSet + 1_000_000_000)

        // No output shows it, so no latch clears its barrier; time does.
        scene.latch(on: TimingScene.leftOutput, aimingAt: scene.nextRefresh)
        scene.clock = barrierSet + 500_000_000
        scene.compositor.serviceContentUpdates(nowNs: scene.clock)
        #expect(surface.bufferScale == 2)
        scene.clock = barrierSet + 1_000_000_000
        scene.compositor.serviceContentUpdates(nowNs: scene.clock)
        #expect(surface.bufferScale == 3)

        // Update 3 set the barrier when it applied: the next waits a second
        // from then.
        scene.commit(wire, marker: 4, fifo: fifo, waitBarrier: true)
        #expect(scene.compositor.nextContentDeadlineNs == scene.clock + 1_000_000_000)
    }

    @Test func aTimestampInThePastAppliesAtOnce() throws {
        let scene = try TimingScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let timer = scene.timer(for: wire)

        scene.commit(wire, marker: 2, timer: timer, timestamp: scene.clock - 1_000_000)
        #expect(surface.bufferScale == 2)
        #expect(surface.contentQueue.isEmpty)
    }

    @Test func aFutureTimestampAppliesAtTheFirstFrameAimedAtOrAfterIt() throws {
        let scene = try TimingScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let timer = scene.timer(for: wire)
        let refresh = TimingScene.refreshNs
        let timestamp = scene.clock + 4 * refresh

        scene.commit(wire, marker: 2, timer: timer, timestamp: timestamp)
        #expect(surface.bufferScale == 1)
        // The output showing the surface wakes for the frame that aims at
        // the timestamp, not before it.
        scene.armLatches()
        let clock = try #require(scene.server.layout.display(id: TimingScene.leftOutput)?.clock)
        let wake = try #require(clock.timerNs)
        let aimed = clock.target(composingNoEarlierThan: wake)
        #expect(aimed >= timestamp)
        #expect(aimed < timestamp + refresh)

        scene.latch(on: TimingScene.leftOutput, aimingAt: timestamp - refresh)
        #expect(surface.bufferScale == 1)
        scene.latch(on: TimingScene.leftOutput, aimingAt: timestamp)
        #expect(surface.bufferScale == 2)
    }

    @Test func aSlowFrameDoesNotArmATimestampOneRefreshTooEarly() throws {
        let scene = try TimingScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let timer = scene.timer(for: wire)
        let display = try #require(scene.server.layout.display(id: TimingScene.leftOutput))
        let refresh = display.clock.refreshNs

        // Phase the grid, then spend a whole interval composing a frame.
        var clock = PresentationClock(refreshNs: refresh)
        clock.flip(1, composingFrom: scene.clock, atNs: scene.clock)
        clock.request(.surfaceDamage, nowNs: scene.clock)
        let start = try #require(clock.nextTickNs)
        scene.clock += 2 * refresh
        clock.flip(2, composingFrom: start, atNs: scene.clock, readyNs: start + refresh)
        display.clock = clock

        // Even a single nanosecond excludes the earlier target.
        let earlier = scene.clock + 3 * refresh
        let timestamp = earlier + 1
        scene.commit(wire, marker: 2, timer: timer, timestamp: timestamp)
        scene.armLatches()
        let wake = try #require(display.clock.timerNs)
        #expect(display.clock.target(composingNoEarlierThan: wake) == earlier + refresh)
        #expect(surface.contentQueue.count == 1)
    }

    @Test func aTimestampJustPastARefreshExcludesIt() throws {
        let scene = try TimingScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let timer = scene.timer(for: wire)
        let refresh = scene.clock + 3 * TimingScene.refreshNs

        scene.commit(wire, marker: 2, timer: timer, timestamp: refresh + 1_000)
        scene.latch(on: TimingScene.leftOutput, aimingAt: refresh)
        #expect(surface.bufferScale == 1)
        #expect(surface.earliestPresentationNs == nil)
        scene.latch(on: TimingScene.leftOutput, aimingAt: refresh + TimingScene.refreshNs)
        #expect(surface.bufferScale == 2)
        #expect(surface.earliestPresentationNs == refresh + 1_000)
    }

    @Test func replacingAnAttachmentClearsItsBoundBeforeSubmission() throws {
        let scene = try TimingScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let timer = scene.timer(for: wire)
        let timestamp = scene.clock + 3 * TimingScene.refreshNs
        scene.commit(wire, marker: 2, timer: timer, timestamp: timestamp)
        scene.latch(on: TimingScene.leftOutput, aimingAt: timestamp) {
            #expect(surface.earliestPresentationNs == timestamp)
            scene.commit(wire, marker: 3)
            #expect(surface.earliestPresentationNs == timestamp)
            _ = scene.send {
                $0.message(object: wire, opcode: 1) {
                    $0.object(0)
                    $0.int(0)
                    $0.int(0)
                }
                $0.message(object: wire, opcode: 6) { _ in }
            }
            #expect(surface.earliestPresentationNs == nil)
        }
    }

    @Test func aHiddenSurfacesTimestampAppliesWhenItsTimeComes() throws {
        let scene = try TimingScene()
        let (wire, surface) = try scene.makeSurface()
        let timer = scene.timer(for: wire)
        let timestamp = scene.clock + 100_000_000

        scene.commit(wire, marker: 2, timer: timer, timestamp: timestamp)
        #expect(scene.compositor.nextContentDeadlineNs == timestamp)
        scene.clock = timestamp - 1
        scene.compositor.serviceContentUpdates(nowNs: scene.clock)
        #expect(surface.bufferScale == 1)
        scene.clock = timestamp
        scene.compositor.serviceContentUpdates(nowNs: scene.clock)
        #expect(surface.bufferScale == 2)
    }

    @Test func aFarFutureTimestampHoldsItsUpdateAndEveryUpdateBehindIt() throws {
        let scene = try TimingScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let timer = scene.timer(for: wire)

        scene.commit(wire, marker: 2, timer: timer, timestamp: .max)
        // An update without constraints never overtakes one queued ahead.
        scene.commit(wire, marker: 3)
        #expect(surface.contentQueue.count == 2)
        for _ in 0..<4 {
            scene.latch(on: TimingScene.leftOutput, aimingAt: scene.nextRefresh)
        }
        #expect(surface.bufferScale == 1)
        #expect(surface.contentQueue.count == 2)
        // A shown surface waits on its outputs' frames, not on a timer.
        #expect(scene.compositor.nextContentDeadlineNs == nil)
    }

    @Test func queueExhaustionNeverForcesAnUnreadyLatch() throws {
        let scene = try TimingScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let timer = scene.timer(for: wire)
        let limit = WlSurface.contentQueueLimit

        for marker in 0..<limit {
            scene.commit(wire, marker: Int32(2 + marker), timer: timer, timestamp: .max)
        }
        #expect(surface.contentQueue.count == limit)
        let overflow = scene.commit(wire, marker: 99, timer: timer, timestamp: .max)
        #expect(protocolError(overflow.events)?.code == 2)  // wl_display.error.no_memory
        #expect(surface.bufferScale == 1)
    }

    @Test func destroyingASurfaceDiscardsItsQueuedUpdates() throws {
        let scene = try TimingScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let timer = scene.timer(for: wire)

        let queued = scene.commit(
            wire, marker: 2, timer: timer, timestamp: .max, frameCallback: true, feedback: true)
        #expect(surface.contentQueue.count == 1)
        let events = scene.send { $0.message(object: wire, opcode: 0) { _ in } }  // destroy

        let feedback = try #require(queued.feedback)
        let callback = try #require(queued.frameCallback)
        #expect(WireMessage.first(events, object: feedback, opcode: 2) != nil)  // discarded
        #expect(WireMessage.first(events, object: callback, opcode: 0) == nil)  // never done
        #expect(protocolError(events) == nil)
        // The queued update's objects are gone with it.
        let deleted = events.filter { $0.objectId == 1 && $0.opcode == 1 }.map { $0.u32(0) }
        #expect(deleted.contains(callback))
        #expect(deleted.contains(feedback))
    }

    @Test func aQueuedParentUpdateCarriesTheChildUpdateCommittedBeforeIt() throws {
        let scene = try TimingScene()
        let (parentWire, parent) = try scene.makeSurface()
        let (childWire, child) = try scene.makeSurface()
        scene.mapWindow(parent)
        scene.attachSubsurface(childWire, to: parentWire)
        let fifo = scene.fifo(for: parentWire)

        scene.commit(parentWire, marker: 2, fifo: fifo, setBarrier: true)
        scene.commit(childWire, marker: 2)
        scene.commit(parentWire, marker: 3, fifo: fifo, waitBarrier: true)
        // The child's next update belongs to the parent's next commit.
        scene.commit(childWire, marker: 3)
        #expect(child.bufferScale == 1)

        scene.latch(on: TimingScene.leftOutput, aimingAt: scene.nextRefresh)
        #expect(parent.bufferScale == 3)
        #expect(child.bufferScale == 2)

        scene.commit(parentWire, marker: 4)
        #expect(child.bufferScale == 3)
    }

    @Test func aSecondFifoForASurfaceIsAnError() throws {
        let scene = try TimingScene()
        let (wire, _) = try scene.makeSurface()
        _ = scene.fifo(for: wire)
        let second = scene.allocateObject()
        let events = scene.send {
            $0.message(object: scene.fifoManagerObject, opcode: 1) {
                $0.newId(second)
                $0.object(wire)
            }
        }
        let error = try #require(protocolError(events))
        #expect(error.object == scene.fifoManagerObject)
        #expect(error.code == 0)  // already_exists
    }

    @Test func aFifoOutlivingItsSurfaceRejectsRequests() throws {
        let scene = try TimingScene()
        let (wire, _) = try scene.makeSurface()
        let fifo = scene.fifo(for: wire)
        _ = scene.send { $0.message(object: wire, opcode: 0) { _ in } }  // destroy
        let events = scene.send { $0.message(object: fifo, opcode: 0) { _ in } }  // set_barrier
        let error = try #require(protocolError(events))
        #expect(error.object == fifo)
        #expect(error.code == 0)  // surface_destroyed
    }

    @Test func aSecondTimestampForOneUpdateIsAnError() throws {
        let scene = try TimingScene()
        let (wire, _) = try scene.makeSurface()
        let timer = scene.timer(for: wire)
        let events = scene.send { request in
            for _ in 0..<2 {
                request.message(object: timer, opcode: 0) {
                    $0.uint(0)
                    $0.uint(1)
                    $0.uint(0)
                }
            }
        }
        let error = try #require(protocolError(events))
        #expect(error.object == timer)
        #expect(error.code == 1)  // timestamp_exists
    }

    @Test func aTimestampWithAnInvalidNanosecondFieldIsAnError() throws {
        let scene = try TimingScene()
        let (wire, _) = try scene.makeSurface()
        let timer = scene.timer(for: wire)
        let events = scene.send {
            $0.message(object: timer, opcode: 0) {
                $0.uint(0)
                $0.uint(1)
                $0.uint(1_000_000_000)
            }
        }
        let error = try #require(protocolError(events))
        #expect(error.object == timer)
        #expect(error.code == 0)  // invalid_timestamp
    }
}
