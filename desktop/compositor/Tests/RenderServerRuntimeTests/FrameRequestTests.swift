import CompositorRenderRuntime
import CompositorServer
import CompositorServerTypes
@testable import CompositorWaylandRuntime
import FramePlanning
import NucleusGraphics
import RenderModel
@testable import RenderServerRuntime
import RenderServerTestSupport
import Testing
import WaylandTestSupport

/// Client windows on virtual outputs whose reports the test delivers, as a
/// render owner on another executor would: late, and in any order between
/// outputs.
@MainActor
private final class RequestScene {
    static let start: UInt64 = 1_000_000_000

    /// A window's surface, with the renderer's name for its content.
    struct Content {
        let wire: UInt32
        let surface: WlSurface
        let clientSurfaceID: UInt32
    }

    /// What one commit asked to hear back.
    struct Commit {
        let callback: UInt32
        let feedback: UInt32
    }

    let fixture: WaylandRouterTestFixture
    private let client: WaylandTestClient
    private var events: [WireMessage] = []
    private var nextObject: UInt32 = 6
    private var nextNode: UInt64 = 1_000_000
    private let compositorObject: UInt32 = 3
    private let presentationObject: UInt32 = 4
    private let lockManagerObject: UInt32 = 5

    var desktop: Desktop<VirtualOutputBackend> { fixture.desktop }
    var backend: VirtualOutputBackend { fixture.backend }

    init(outputs: Int = 1) throws {
        fixture = try #require(
            WaylandRouterTestFixture(
                outputs: (1...UInt64(outputs)).map {
                    .init(id: $0, pixelWidth: 800, pixelHeight: 600)
                },
                startNs: Self.start))
        client = try #require(WaylandTestClient(display: fixture.runtime.router.display))
        var registry = WireBuilder()
        registry.message(object: 1, opcode: 1) { $0.newId(2) }
        send(registry)
        let globals = events.compactMap { $0.objectId == 2 ? $0.registryGlobal() : nil }
        var setup = WireBuilder()
        for (interface, id) in [
            ("wl_compositor", compositorObject), ("wp_presentation", presentationObject),
            ("ext_session_lock_manager_v1", lockManagerObject),
        ] {
            let global = try #require(globals.first { $0.interface == interface })
            setup.message(object: 2, opcode: 0) {
                $0.uint(global.name)
                $0.string(interface)
                $0.uint(global.version)
                $0.newId(id)
            }
        }
        send(setup)
    }

    private func allocate() -> UInt32 {
        defer { nextObject += 1 }
        return nextObject
    }

    private func send(_ request: WireBuilder) {
        #expect(client.send(request))
        receive()
    }

    private func receive() {
        client.pump()
        // As the session's loop does once it has served its clients.
        desktop.server.settleCursor()
        do {
            events += try client.receiveEvents().messages
        } catch {
            Issue.record("the client's events could not be read: \(error)")
        }
    }

    func clock(_ outputID: UInt64) throws -> PresentationClock {
        try #require(desktop.server.layout.display(id: outputID)).clock
    }

    /// Maps a window showing client content on `outputID`.
    func window(on outputID: UInt64, crossing: Bool = false) throws -> Content {
        let wire = allocate()
        var request = WireBuilder()
        request.message(object: compositorObject, opcode: 0) { $0.newId(wire) }
        request.message(object: wire, opcode: 6) { _ in }
        send(request)
        let compositor = fixture.runtime.compositor
        let surface = try #require(
            compositor.liveSurfaceIDs.lazy
                .compactMap { compositor.surface(id: $0) }
                .first { $0.protocolResource?.objectID == wire })
        let display = try #require(desktop.server.layout.display(id: outputID))
        let clientSurfaceID = 300 + wire
        surface.renderClientSurfaceID = clientSurfaceID
        let x = crossing ? display.logicalRect.maxX - 100 : display.logicalRect.x + 40
        let rect = WindowRect(x: x, y: 40, width: 200, height: 100)
        let window = desktop.server.createWindow(source: .xdg)
        window.surfaceObjectId = surface.objectId
        let size = RenderSize(w: rect.width, h: rect.height)
        window.committedLogicalSize = size
        window.setFrame(rect)
        window.mapped = true
        fixture.runtime.feeder.windowMapped(
            surfaceID: surface.objectId, x: Double(rect.x), y: Double(rect.y),
            width: rect.width, height: rect.height,
            clientSurfaceID: clientSurfaceID)
        return Content(wire: wire, surface: surface, clientSurfaceID: clientSurfaceID)
    }

    /// Runs the loop until opening windows have settled and nothing is due.
    func settle() {
        run(for: 2_000_000_000)
    }

    func run(for nanoseconds: UInt64) {
        fixture.run(untilNanoseconds: backend.nowNs + nanoseconds)
        receive()
    }

    /// Commits `content` with a frame callback and presentation feedback.
    /// A commit that changes what outputs show advances the scene.
    func commit(_ content: Content, changingScene: Bool = true) -> Commit {
        let commit = Commit(callback: allocate(), feedback: allocate())
        var request = WireBuilder()
        request.message(object: content.wire, opcode: 3) { $0.newId(commit.callback) }
        request.message(object: presentationObject, opcode: 1) {
            $0.object(content.wire)
            $0.newId(commit.feedback)
        }
        request.message(object: content.wire, opcode: 6) { _ in }
        send(request)
        if changingScene { changeScene() }
        return commit
    }

    func changeScene() {
        let right = desktop.server.layout.displays.map { $0.logicalRect.maxX }.max() ?? 4
        var layer = LayerCreated(
            nodeId: nextNode, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: Float(right), h: 4))
        layer.visualStyle = VisualStyle(
            backgroundColor: Color(r: Float(nextNode % 16) / 16, g: 0, b: 0, a: 1))
        var transaction = RenderModel.Transaction(contextId: compositorContextId)
        transaction.created = [layer]
        transaction.inserted = [LayerInserted(nodeId: nextNode, parentId: 0, index: .max)]
        nextNode += 1
        guard case .success = desktop.store.ingest(transaction) else {
            Issue.record("the scene change was rejected")
            return
        }
        desktop.frameDemand.requestFrame(reason: .surfaceDamage)
    }

    /// Steps to the repaint deadlines of `outputIDs` until the backend has
    /// answered a new request on each, whoever holds the replies.
    func compose(_ outputIDs: Set<UInt64> = [1]) throws {
        let before = backend.replies
        for _ in 0..<16 {
            let waiting = outputIDs.filter {
                backend.replies[$0]?.request == before[$0]?.request
            }
            if waiting.isEmpty { return receive() }
            desktop.armFrames()
            let next = try #require(desktop.nextTickNs(outputIDs: waiting))
            backend.advance(toNanoseconds: next)
            desktop.renderDueOutputs(outputIDs: waiting)
        }
        Issue.record("an output made no request")
    }

    /// Steps to the flips in flight, whoever holds their reports.
    func flip() throws {
        while let next = backend.nextFlipNs() { backend.advance(toNanoseconds: next) }
        receive()
    }

    func release(_ outputID: UInt64 = 1, first count: Int? = nil) {
        backend.releaseReports(on: outputID, first: count)
        receive()
    }

    /// Moves the pointer through the input path.
    func movePointer(toX x: Double, y: Double) {
        let events = desktop.server.events
        var record = WireEventRecord(kind: .mouseMoved, timestampNs: backend.nowNs, x: x, y: y)
        record.data0 = (x - events.cursorX).bitPattern
        record.data1 = (y - events.cursorY).bitPattern
        record.data2 = record.data0
        record.data3 = record.data1
        desktop.wayland.dispatchInputEvent(record, pointerFrame: true)
    }

    /// Locks the session and returns the lock's wire id.
    func lock() -> UInt32 {
        let lock = allocate()
        var request = WireBuilder()
        request.message(object: lockManagerObject, opcode: 1) { $0.newId(lock) }
        send(request)
        return lock
    }

    private func count(_ object: UInt32, _ opcode: UInt16) -> Int {
        events.count { $0.objectId == object && $0.opcode == opcode }
    }

    func done(_ commit: Commit) -> Int { count(commit.callback, 0) }
    func presented(_ commit: Commit) -> Int { count(commit.feedback, 1) }
    func discarded(_ commit: Commit) -> Int { count(commit.feedback, 2) }
    func locked(_ lock: UInt32) -> Int { count(lock, 0) }
}

/// Each frame request carries what it was made with and takes one reply,
/// which settles that request whatever has happened since.
@MainActor
@Suite(.serialized) struct FrameRequestTests {
    @Test func heldRepliesSettleTheirOwnRequestsInAnyOrder() throws {
        let scene = try RequestScene(outputs: 2)
        let windows = [try scene.window(on: 1), try scene.window(on: 2)]
        scene.settle()
        for output: UInt64 in [1, 2] { scene.backend.holdReports(on: output) }
        let first = windows.map { scene.commit($0) }
        try scene.compose([1, 2])
        let shown = scene.desktop.store.revision
        let requests = scene.backend.replies.mapValues(\.request)
        // Newer commits arrive while both frames are being composed.
        let second = windows.map { scene.commit($0) }
        #expect(scene.desktop.store.revision != shown)
        #expect((first + second).allSatisfy { scene.done($0) == 0 })

        // The second output answers first.
        scene.release(2, first: 1)
        #expect(try scene.clock(2).awaitsFlip(of: try #require(requests[2])))
        #expect(try scene.clock(2).acknowledgedRevision == shown)
        #expect(try scene.clock(1).composing?.request == requests[1])
        #expect(first.map { scene.done($0) } == [0, 1])
        try scene.flip()
        scene.release(2, first: 1)
        #expect(first.map { scene.presented($0) } == [0, 1])
        #expect(try scene.clock(1).composing?.request == requests[1])

        // The first output's reply and flip arrive together.
        scene.release(1, first: 2)
        #expect(try scene.clock(1).acknowledgedRevision == shown)
        #expect(first.map { scene.done($0) } == [1, 1])
        #expect(first.map { scene.presented($0) } == [1, 1])
        #expect(second.allSatisfy { scene.done($0) == 0 && scene.presented($0) == 0 })

        for output: UInt64 in [1, 2] { scene.release(output) }
        scene.run(for: 200_000_000)
        for commit in first + second {
            #expect(scene.done(commit) == 1)
            #expect(scene.presented(commit) == 1)
            #expect(scene.discarded(commit) == 0)
        }
        for output: UInt64 in [1, 2] {
            #expect(
                try scene.clock(output).acknowledgedRevision == scene.desktop.store.revision)
        }
    }

    @Test func completionReturnsCreditWhileVisibilityWaits() throws {
        let scene = try RequestScene()
        let window = try scene.window(on: 1)
        scene.settle()
        scene.backend.holdReports(on: 1)
        let first = scene.commit(window)
        try scene.compose()
        scene.release(first: 1)
        let id = try #require(try scene.clock(1).flight?.id)
        try scene.flip()
        // Deliver completion alone. The backend still holds its report,
        // which will repeat the completion before reporting visibility.
        let completion = OutputPresentation(
            id: id, presentationNs: scene.backend.nowNs, sequence: 1, refreshCount: nil,
            timeline: try scene.clock(1).timeline, hardwareFlip: false, readyNs: nil)
        scene.desktop.outputCompleted(completion)
        #expect(try scene.clock(1).flight == nil)
        #expect(scene.done(first) == 1 && scene.presented(first) == 0)
        let second = scene.commit(window)
        try scene.compose()
        let next = try #require(try scene.clock(1).composing?.request)
        scene.release(first: 1)
        #expect(try scene.clock(1).composing?.request == next)
        #expect(scene.presented(first) == 1 && scene.presented(second) == 0)
        scene.release()
        let flight = try #require(try scene.clock(1).flight)
        #expect(flight.id != id && flight.timing.request == next)
        scene.desktop.outputCompleted(completion)
        scene.desktop.outputPresented(completion)
        scene.desktop.outputPresentationDiscarded(id)
        #expect(try scene.clock(1).flight == flight)
        try scene.flip()
        for commit in [first, second] {
            #expect(scene.done(commit) == 1 && scene.presented(commit) == 1)
            #expect(scene.discarded(commit) == 0)
        }
    }

    enum Replacement: CaseIterable { case mode, replug }

    @Test(arguments: Replacement.allCases)
    func aReplyForAReplacedBindingLeavesTheReplacementAlone(_ replacement: Replacement) throws {
        let scene = try RequestScene(outputs: 2)
        let window = try scene.window(on: 1)
        scene.settle()
        scene.backend.holdReports(on: 1)
        let commit = scene.commit(window)
        try scene.compose()
        let stale = try #require(scene.backend.replies[1]).request
        let bound = scene.desktop.outputs.bindings[1]
        var output = VirtualOutputBackend.Output(id: 1, pixelWidth: 800, pixelHeight: 600)
        switch replacement {
        case .mode:
            try scene.flip()
            output.refreshMhz = 120_000
        case .replug:
            #expect(scene.fixture.disconnect(1))
        }
        #expect(scene.fixture.connect(output))
        #expect(scene.desktop.outputs.bindings[1] != bound)
        #expect(scene.backend.heldReportCount(on: 1) == 2)

        scene.changeScene()
        try scene.compose()
        let current = try #require(scene.backend.replies[1]).request
        #expect(current != stale)
        // The old binding's acceptance, then its flip or discard.
        for _ in 0..<2 {
            scene.release(first: 1)
            #expect(try scene.clock(1).composing?.request == current)
            #expect(try scene.clock(1).flight == nil)
            #expect(try scene.clock(1).acknowledgedRevision == nil)
            #expect(try scene.clock(1).timeline.refreshedNs == nil)
        }
        scene.release()
        #expect(try scene.clock(1).awaitsFlip(of: current))
        scene.run(for: 200_000_000)
        #expect(try scene.clock(1).acknowledgedRevision == scene.desktop.store.revision)
        #expect(scene.done(commit) == 1)
        #expect(scene.presented(commit) + scene.discarded(commit) == 1)
    }

    /// A frame the desktop asked for unlocked shows the desktop. Neither an
    /// acceptance nor a flip that arrives after the lock says otherwise.
    @Test(arguments: [false, true])
    func aFrameRequestedBeforeTheLockCannotCoverIt(acceptedBeforeTheLock: Bool) throws {
        let scene = try RequestScene()
        let window = try scene.window(on: 1)
        scene.settle()
        scene.backend.holdReports(on: 1)
        let commit = scene.commit(window)
        try scene.compose()
        if acceptedBeforeTheLock { scene.release(first: 1) }
        // A copy asked for from here on outdates the frame on its way.
        let unlocked = scene.desktop.currentLockGeneration()
        let lock = scene.lock()
        #expect(scene.desktop.currentLockGeneration() > unlocked)
        try scene.flip()
        scene.release(first: acceptedBeforeTheLock ? 1 : 2)
        #expect(scene.locked(lock) == 0)
        #expect(scene.presented(commit) == 1)

        // The next frame composes under the lock, and its flip covers it.
        try scene.compose()
        guard case .submitted(let blank)? = scene.backend.replies[1]?.result else {
            Issue.record("the locked frame was not accepted")
            return
        }
        #expect(blank.contributions.isEmpty)
        scene.release(first: 1)
        #expect(scene.locked(lock) == 0)
        try scene.flip()
        scene.release()
        #expect(scene.locked(lock) == 1)
        #expect(scene.presented(commit) == 1)
        #expect(scene.discarded(commit) == 0)
    }

    @Test(arguments: [
        VirtualOutputBackend.Interruption.blocked, .rejected, .failed(.recording),
    ])
    func aFrameThatWasNotShownKeepsItsCallbacksForTheNext(
        _ interruption: VirtualOutputBackend.Interruption
    ) throws {
        let scene = try RequestScene()
        let window = try scene.window(on: 1)
        scene.settle()
        let acknowledged = try scene.clock(1).acknowledgedRevision
        let accepted = scene.backend.submittedFrames
        scene.backend.holdReports(on: 1)
        scene.backend.interruptNextFrame[1] = interruption
        let first = scene.commit(window)
        try scene.compose()
        let second = scene.commit(window)
        // A reply is pending that could still present the first commit.
        #expect(scene.discarded(first) == 0)
        scene.release()
        #expect(scene.backend.submittedFrames == accepted)
        #expect(try scene.clock(1).composing == nil)
        #expect(try scene.clock(1).flight == nil)
        #expect(try scene.clock(1).acknowledgedRevision == acknowledged)
        #expect(scene.done(first) == 0)
        #expect(scene.presented(first) == 0)
        #expect(scene.discarded(first) == 1)
        if case .blocked = interruption {
            scene.run(for: 100_000_000)
            #expect(scene.done(first) == 0)
            scene.backend.returnCredit(1)
        }
        scene.run(for: 200_000_000)
        #expect(scene.done(first) == 1)
        #expect(scene.done(second) == 1)
        #expect(scene.presented(first) == 0)
        #expect(scene.discarded(first) == 1)
        #expect(scene.presented(second) == 1)
        #expect(scene.discarded(second) == 0)
    }

    @Test func aLocalWindowOpensWithoutDrivingTheOtherDisplay() throws {
        let scene = try RequestScene(outputs: 2)
        scene.settle()
        let window = try scene.window(on: 1)
        let still = scene.backend.replies[2]?.request
        let frames = try scene.clock(1).submittedSerial
        scene.settle()
        #expect(try scene.clock(1).submittedSerial > frames + 1)
        #expect(scene.backend.replies[2]?.request == still)
        #expect(try scene.clock(2).acknowledgedRevision == scene.desktop.store.revision)
        #expect(!scene.desktop.store.presentDirty)
        #expect(
            scene.desktop.sceneAuthor.presentedPlace(surfaceID: UInt64(window.surface.objectId))?
                .scale.x == 1)
    }

    /// A window opens on two displays that compose at their own times. Each
    /// frame shows the motion further along, of one unchanged revision.
    @Test func displaysAnimateOneRevisionAtTheirOwnTimes() throws {
        let scene = try RequestScene(outputs: 2)
        scene.settle()
        let window = try scene.window(on: 1, crossing: true)
        for output in 1...2 as ClosedRange<UInt64> {
            try scene.compose([output])
            try scene.flip()
        }
        let store = scene.desktop.store
        #expect(store.hasActiveAnimations)
        let revision = store.revision
        let author = scene.desktop.sceneAuthor
        let surface = UInt64(window.surface.objectId)
        var scales: [Double] = []
        for output in [1, 2, 1, 2] as [UInt64] {
            try scene.compose([output])
            guard case .submitted = scene.backend.replies[output]?.result else {
                Issue.record("\(String(describing: scene.backend.replies[output]?.result))")
                return
            }
            scales.append(try #require(author.presentedPlace(surfaceID: surface)).scale.x)
            try scene.flip()
        }
        #expect(store.revision == revision)
        #expect(scales == scales.sorted() && Set(scales).count > 1, "\(scales)")

        scene.settle()
        #expect(store.revision > revision)
        #expect(!store.hasActiveAnimations && !store.presentDirty)
        #expect(author.presentedPlace(surfaceID: surface)?.scale.x == 1)
    }

    @Test func anUnchangedReplyPacesTheClientWithoutPresentingIt() throws {
        let scene = try RequestScene()
        let window = try scene.window(on: 1)
        scene.settle()
        let accepted = scene.backend.submittedFrames
        scene.backend.holdReports(on: 1)
        let first = scene.commit(window, changingScene: false)
        try scene.compose()
        #expect(scene.backend.replies[1]?.result == .unchanged)
        let second = scene.commit(window, changingScene: false)
        #expect(scene.done(first) == 0)
        scene.release()
        scene.run(for: 200_000_000)
        #expect(scene.backend.submittedFrames == accepted)
        #expect(scene.done(first) == 1)
        #expect(scene.done(second) == 1)
        #expect(scene.presented(first) == 0)
        #expect(scene.discarded(first) == 1)
        #expect(scene.presented(second) == 0)
    }

    /// A frame that scans the client's buffer out settles like a composed
    /// one, but a client's pixels never blank a locked output.
    @Test(arguments: [false, true])
    func aDirectReplySettlesItsRequestAndNeverCoversTheLock(receiptOnly: Bool) throws {
        let scene = try RequestScene()
        let window = try scene.window(on: 1)
        scene.settle()
        scene.backend.holdReports(on: 1)
        let commit = scene.commit(window)
        let lock = scene.lock()
        try scene.compose()
        let reply = try #require(scene.backend.replies[1])
        guard case .submitted(var submission) = reply.result else {
            Issue.record("the frame was not accepted")
            return
        }
        // The virtual backend has no planes to scan out, so the display's
        // answer is the test's.
        submission.contributions = [
            .direct(
                clientSurfaceID: UInt64(window.clientSurfaceID), content: nil, width: 200,
                height: 100)
        ]
        let before = try #require(scene.desktop.observation.path(for: 1))
        scene.desktop.outputReplied(
            OutputFrameReply(request: reply.request, result: .submitted(submission)))
        #expect(try scene.clock(1).awaitsFlip(of: reply.request))
        let completion = OutputPresentation(
            id: submission.id,
            presentationNs: scene.backend.nowNs + 1, sequence: 1, refreshCount: nil,
            timeline: try scene.clock(1).timeline, hardwareFlip: true, readyNs: nil,
            receiptOnly: receiptOnly)
        scene.desktop.outputCompleted(completion)
        #expect(try scene.clock(1).flight == nil)
        #expect(scene.presented(commit) == 0)
        scene.desktop.outputPresented(completion)
        scene.desktop.outputPresented(completion)
        scene.release(first: 0)
        let after = try #require(scene.desktop.observation.path(for: 1))
        #expect(after.acceptedDirect == before.acceptedDirect + 1)
        #expect(after.presentedDirect == before.presentedDirect + 1)
        let frame = try #require(
            scene.desktop.observation.controlFrames.first { $0.output.rawValue == 1 }?
                .latest?.composition)
        #expect(frame.generation == submission.outputGeneration)
        #expect(frame.submission == submission.submissionID)
        #expect(frame.path == .direct)
        #expect((frame.outcome == .receipt) == receiptOnly)
        #expect(scene.discarded(commit) == 0)
        #expect(try scene.clock(1).flight == nil)
        #expect(scene.presented(commit) == 1)
        #expect(scene.locked(lock) == 0)
    }

    /// A cursor that moves while a frame is on its way shows by itself at the
    /// first deadline the display can make: after the frame's flip, or with
    /// no frame to show, at once. The desktop's answers change none of it.
    @Test(arguments: [true, false])
    func aCursorThatMovesDuringAFrameFollowsIt(frameChangesTheScene: Bool) throws {
        let scene = try RequestScene()
        let window = try scene.window(on: 1)
        scene.desktop.server.cursor.setImage(
            CursorImage(
                pixels: [1, 2, 3, 255], width: 1, height: 1, hotPixelX: 0,
                hotPixelY: 0, scale: 1))
        scene.movePointer(toX: 400, y: 300)
        scene.settle()
        let shown = scene.backend.cursorCommits.count
        scene.backend.holdReports(on: 1)
        _ = scene.commit(window, changingScene: frameChangesTheScene)
        try scene.compose()
        let frameFlip = scene.backend.nextFlipNs()
        for x in [500.0, 600.0] { scene.movePointer(toX: x, y: 300) }
        if frameChangesTheScene {
            // The frame holds the CRTC until it flips.
            scene.backend.advance(toNanoseconds: try #require(frameFlip))
            #expect(scene.backend.cursorCommits.count == shown)
        } else {
            #expect(scene.backend.replies[1]?.result == .unchanged)
        }
        try scene.flip()
        #expect(scene.backend.cursorCommits.last?.cursor?.x == 600)
        #expect(scene.backend.planeCursor(outputID: 1)?.x == 600)
        if frameChangesTheScene { #expect(scene.backend.cursorCommits.count == shown + 1) }
        let commits = scene.backend.cursorCommits.count
        scene.release()
        scene.settle()
        #expect(scene.backend.cursorCommits.count == commits)
    }

    /// A frame the output could not take holds nothing back: the plane shows
    /// the cursor without waiting for the frame's credit, and the frame that
    /// follows shows it where it is.
    @Test func theCursorOfABlockedFrameCommitsAlone() throws {
        let scene = try RequestScene()
        scene.desktop.server.cursor.setImage(
            CursorImage(
                pixels: [1, 2, 3, 255], width: 1, height: 1, hotPixelX: 0,
                hotPixelY: 0, scale: 1))
        scene.movePointer(toX: 400, y: 300)
        scene.settle()
        let shown = scene.backend.cursorCommits.count
        scene.backend.interruptNextFrame[1] = .blocked
        scene.changeScene()
        // The frame's request is the first the display hears of the image.
        scene.desktop.server.cursor.setImage(
            CursorImage(
                pixels: [4, 5, 6, 255], width: 1, height: 1, hotPixelX: 0,
                hotPixelY: 0, scale: 1))
        scene.desktop.armFrames()
        #expect(scene.backend.cursorCommits.count == shown)
        try scene.compose()
        #expect(scene.backend.replies[1]?.result == .blocked)
        try scene.flip()
        #expect(scene.backend.cursorCommits.count == shown + 1)
        #expect(scene.backend.cursorCommits.last?.cursor?.pixels == [4, 5, 6, 255])
        scene.backend.returnCredit(1)
        scene.settle()
        #expect(scene.backend.cursorCommits.count == shown + 1)
        #expect(scene.backend.planeCursor(outputID: 1)?.pixels == [4, 5, 6, 255])
        #expect(try scene.clock(1).acknowledgedRevision == scene.desktop.store.revision)
    }

    /// Where a client's cursor waits when the session locks.
    enum WaitingCursor: CaseIterable {
        /// Behind the flip that shows an earlier image.
        case behindAFlip
        /// For the commit deadline of the next vblank.
        case forItsDeadline
        /// For a frame, since the plane refused the image.
        case forAFrame
    }

    /// While the display shows one cursor image and flips to another, a
    /// client replaces it twice more. A lock then revokes the newest: no
    /// commit made after the lock shows a client's image, wherever the image
    /// was waiting.
    @Test(arguments: WaitingCursor.allCases)
    func aLockRevokesACursorItsDisplayHasYetToShow(_ waiting: WaitingCursor) throws {
        let scene = try RequestScene()
        let server = scene.desktop.server
        func replaceImage(_ value: UInt8) {
            server.cursor.setImage(
                CursorImage(
                    pixels: [value, value, value, 255], width: 1, height: 1, hotPixelX: 0,
                    hotPixelY: 0, scale: 1))
            server.updateCursor()
            server.settleCursor()
        }
        replaceImage(1)
        scene.movePointer(toX: 400, y: 300)
        scene.settle()
        let displayed = try #require(scene.backend.planeCursor(outputID: 1)).generation
        let commits = scene.backend.cursorCommits.count
        for value: UInt8 in 2...4 { replaceImage(value) }
        // The first replacement flips, and the others wait for that flip.
        #expect(scene.backend.cursorCommits.count == commits + 1)
        #expect(scene.backend.cursorCommits.last?.cursor?.generation == displayed + 1)
        let flipNs = try #require(scene.backend.nextFlipNs())
        switch waiting {
        case .behindAFlip: break
        case .forItsDeadline: scene.backend.advance(toNanoseconds: flipNs)
        case .forAFrame:
            scene.backend.refusingCursorCommits = [1]
            scene.backend.advance(toNanoseconds: flipNs)
            scene.backend.advance(toNanoseconds: flipNs + 16_000_000)
            #expect(try scene.clock(1).demand.contains(.cursor))
        }
        #expect(scene.backend.cursorCommits.count == commits + 1)
        let revoked = server.cursor.generation
        #expect(revoked == displayed + 3)

        _ = scene.lock()
        #expect(server.cursor.generation > revoked)
        scene.settle()
        let after = scene.backend.cursorCommits.dropFirst(commits + 1)
        #expect(
            after.allSatisfy { ($0.cursor?.generation ?? .max) > revoked },
            "the plane showed a client's cursor after the lock: \(after)")
        #expect((scene.backend.planeCursor(outputID: 1)?.generation ?? .max) > revoked)
    }

    /// A lock revokes the cursor at once, not with the frame it asks for:
    /// that request waits while the output draws an earlier frame, and the
    /// display commits its cursor plane without it.
    @Test func aLockRevokesTheCursorWhileAFrameIsDrawn() throws {
        let scene = try RequestScene()
        let server = scene.desktop.server
        server.cursor.setImage(
            CursorImage(
                pixels: [1, 1, 1, 255], width: 1, height: 1, hotPixelX: 0,
                hotPixelY: 0, scale: 1))
        scene.movePointer(toX: 400, y: 300)
        scene.settle()
        scene.backend.holdReports(on: 1)
        scene.changeScene()
        try scene.compose()
        // The output hears of this image while its frame is on its way.
        server.cursor.setImage(
            CursorImage(
                pixels: [2, 2, 2, 255], width: 1, height: 1, hotPixelX: 0,
                hotPixelY: 0, scale: 1))
        server.updateCursor()
        server.settleCursor()
        let revoked = server.cursor.generation
        let commits = scene.backend.cursorCommits.count

        _ = scene.lock()
        try scene.flip()
        scene.run(for: 100_000_000)
        #expect(try scene.clock(1).composing != nil, "the desktop heard of the frame")
        let after = scene.backend.cursorCommits.dropFirst(commits)
        #expect(
            after.allSatisfy { ($0.cursor?.generation ?? .max) > revoked },
            "the plane showed a client's cursor after the lock: \(after)")
        #expect(scene.backend.planeCursor(outputID: 1)?.generation != revoked)
        scene.release()
        scene.settle()
        #expect((scene.backend.planeCursor(outputID: 1)?.generation ?? .max) > revoked)
    }

    /// Night light and a gamma ramp show with the frame that carries them.
    /// One asked for before they changed keeps its colors, and one the
    /// display refused or a new binding leaves them to the next.
    @Test func aColorAdjustmentShowsWithTheFrameThatCarriesIt() throws {
        let scene = try RequestScene(outputs: 2)
        let display = try #require(scene.desktop.server.layout.display(id: 1))
        let values = (0..<OutputGammaRamp.size).map { UInt16(65_535 - $0) }
        let ramp = OutputGammaRamp(red: values, green: values, blue: values)
        let adjusted = OutputColorAdjustment(nightLightKelvin: 3_400, gammaRamp: ramp)
        scene.settle()
        scene.backend.holdReports(on: 1)
        scene.changeScene()
        try scene.compose()
        scene.desktop.server.setNightLight(kelvin: 3_400)
        display.setGammaRamp(ramp)
        #expect(scene.backend.presentedAdjustment(on: 1) == OutputColorAdjustment())

        try scene.flip()
        scene.release()
        scene.backend.interruptNextFrame[1] = .rejected
        try scene.compose()
        #expect(scene.backend.presentedAdjustment(on: 1) == OutputColorAdjustment())
        scene.settle()
        #expect(scene.backend.presentedAdjustment(on: 1) == adjusted)
        #expect(
            scene.backend.presentedAdjustment(on: 2)
                == OutputColorAdjustment(nightLightKelvin: 3_400))

        let bound = scene.desktop.outputs.bindings[1]
        #expect(
            scene.fixture.connect(
                .init(id: 1, pixelWidth: 800, pixelHeight: 600, refreshMhz: 120_000)))
        #expect(scene.desktop.outputs.bindings[1] != bound)
        scene.settle()
        #expect(scene.backend.presentedAdjustment(on: 1) == adjusted)

        scene.desktop.server.setNightLight(kelvin: nil)
        display.setGammaRamp(nil)
        scene.settle()
        let accepted = scene.backend.submittedFrames
        for id: UInt64 in [1, 2] {
            #expect(scene.backend.presentedAdjustment(on: id) == OutputColorAdjustment())
        }
        // Setting what already shows asks for nothing.
        scene.desktop.server.setNightLight(kelvin: nil)
        display.setGammaRamp(nil)
        #expect(try scene.clock(1).demand.isEmpty)
        scene.settle()
        #expect(scene.backend.submittedFrames == accepted)
    }

    /// The client an output may scan out is the one in the scene its frame
    /// was asked to show.
    @Test func aFrameOffersTheFullscreenClientOfItsScene() throws {
        let scene = try RequestScene(outputs: 2)
        let content = try scene.window(on: 1)
        scene.settle()
        #expect(scene.backend.scanoutOffers[1]?.surface == nil)
        let window = try #require(
            scene.desktop.server.windows.windows.first {
                $0.surfaceObjectId == content.surface.objectId
            })
        window.setFrame(WindowRect(x: 0, y: 0, width: 800, height: 600))
        window.specialOutputID = 1
        window.currentOutputID = 1
        window.activeFullscreen = true
        scene.changeScene()
        try scene.compose([1, 2])
        let offer = try #require(scene.backend.scanoutOffers[1])
        #expect(offer.rootClientSurfaceID == UInt64(content.clientSurfaceID))
        #expect(offer.candidate.layoutFillsOutput)
        #expect(scene.backend.scanoutOffers[2]?.surface == nil)
    }

    @Test func aSceneThatCannotBePublishedWaitsForRoom() throws {
        let scene = try RequestScene()
        let window = try scene.window(on: 1)
        scene.settle()
        let store = scene.desktop.store
        var leases: [RenderSnapshot] = []
        while let lease = store.publish() {
            leases.append(lease)
            scene.changeScene()
        }
        let accepted = scene.backend.submittedFrames
        let commit = scene.commit(window)
        for _ in 0..<3 {
            scene.run(for: 50_000_000)
            #expect(try scene.clock(1).awaiting == .publication)
            #expect(try scene.clock(1).nextTickNs == nil)
            #expect(scene.backend.submittedFrames == accepted)
            #expect(scene.done(commit) == 0)
        }
        leases.removeAll()
        scene.run(for: 200_000_000)
        #expect(try scene.clock(1).awaiting == nil)
        #expect(try scene.clock(1).acknowledgedRevision == store.revision)
        #expect(scene.done(commit) == 1)
        #expect(scene.presented(commit) == 1)
        #expect(scene.discarded(commit) == 0)
    }
}
