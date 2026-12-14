@testable import NucleusFramePlanning
import NucleusCompositorServer
import NucleusCompositorServerTypes
import NucleusCompositorWindowScene
import NucleusLayers
import NucleusRenderModel
import NucleusRenderer
import Testing
import WaylandProtocolTypes
import WaylandTestSupport

@testable import NucleusCompositorWaylandRuntime

extension FrameContribution {
    static func sampled(_ clientSurfaceID: UInt64) -> Self {
        var view = Self.direct(clientSurfaceID: clientSurfaceID, width: 640, height: 480)
        view.path = .sampled
        return view
    }
}

/// A router graph with two 640×480 outputs side by side, a wire client, and
/// the frame loop a render server drives: author an output's scene, submit
/// it, present it.
@MainActor
private final class FrameCallbackScene {
    static let leftOutput: UInt64 = 1
    static let rightOutput: UInt64 = 2

    let graph = WaylandTestGraph()
    let runtime: WaylandRouterRuntime
    let client: WaylandTestClient
    private let globals: [(name: UInt32, interface: String, version: UInt32)]
    private var nextObjectID: UInt32 = 3
    private var nextSubmissionID: UInt64 = 1
    private var nextWindowID: UInt64 = 9_000
    private var clock: UInt64 = 1_000_000_000
    private let compositorObject: UInt32
    private let subcompositorObject: UInt32
    let presentationObject: UInt32

    var server: NucleusCompositorServer { graph.server }

    init() throws {
        let sink = InMemoryCommitSink()
        runtime = try #require(
            graph.routerRuntime(author: WindowSceneAuthor(commitSinkFactory: { sink })))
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
        compositorObject = 3
        subcompositorObject = 4
        presentationObject = 5
        nextObjectID = 6
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", compositorObject)
        try bind(&setup, "wl_subcompositor", subcompositorObject)
        try bind(&setup, "wp_presentation", presentationObject)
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

    /// Creates a surface and returns its wire id and its compositor model.
    func makeSurface() throws -> (wire: UInt32, surface: WlSurface) {
        let wire = allocateObject()
        var request = WireBuilder()
        request.message(object: compositorObject, opcode: 0) { $0.newId(wire) }
        client.send(request)
        client.pump()
        let surface = try #require(
            runtime.compositor.liveSurfaceIDs.lazy
                .compactMap { self.runtime.compositor.surface(id: $0) }
                .first { $0.protocolResource?.objectID == wire })
        return (wire, surface)
    }

    /// Makes `child` a subsurface of `parent`.
    func attachSubsurface(_ child: UInt32, to parent: UInt32) {
        var request = WireBuilder()
        request.message(object: subcompositorObject, opcode: 1) {
            $0.newId(allocateObject())
            $0.object(child)
            $0.object(parent)
        }
        client.send(request)
        client.pump()
    }

    /// Commits a frame request on `surface`, without a buffer, and returns
    /// the callback's wire id.
    @discardableResult
    func requestFrame(_ surface: UInt32) -> UInt32 {
        let callback = allocateObject()
        var request = WireBuilder()
        request.message(object: surface, opcode: 3) { $0.newId(callback) }
        request.message(object: surface, opcode: 6) { _ in }
        client.send(request)
        client.pump()
        return callback
    }

    func commit(_ surface: UInt32) {
        var request = WireBuilder()
        request.message(object: surface, opcode: 6) { _ in }
        client.send(request)
        client.pump()
    }

    /// Maps a window whose root is `surface` at `rect`, as the window
    /// driver does when its role maps.
    @discardableResult
    func mapWindow(
        _ surface: WlSurface,
        source: WindowSource = .xdg,
        at rect: WindowRect = WindowRect(x: 40, y: 40, width: 200, height: 100)
    ) -> Window {
        let window = server.createWindow(source: source, id: nextWindowID)
        nextWindowID += 1
        window.surfaceObjectId = surface.objectId
        let size = RenderSize(w: Double(rect.width), h: Double(rect.height))
        window.committedLogicalSize = size
        window.committedBufferSize = size
        window.setFrame(rect)
        window.mapped = true
        runtime.feeder.windowMapped(
            surfaceID: surface.objectId,
            x: Double(rect.x), y: Double(rect.y),
            width: Double(rect.width), height: Double(rect.height))
        return window
    }

    /// Composes, submits, and presents one frame on `outputID` as its frame
    /// clock and the page flip do, and returns what the client received.
    @discardableResult
    func presentFrame(on outputID: UInt64, sampling clientSurfaceIDs: [UInt64] = [])
        -> [WireMessage]
    {
        let submissionID = submitFrame(on: outputID, sampling: clientSurfaceIDs)
        return present(submissionID, on: outputID)
    }

    /// Composes and submits one frame on `outputID`, and returns its
    /// submission, which has not presented.
    func submitFrame(on outputID: UInt64, sampling clientSurfaceIDs: [UInt64] = []) -> UInt64 {
        clock += 16_666_666
        let submissionID = nextSubmissionID
        nextSubmissionID += 1
        graph.host.runtime.latchScene(nowNs: clock, targets: [outputID: clock])
        runtime.compositor.submitFrame(
            outputID: outputID, outputGeneration: 1, submissionID: submissionID,
            contributions: clientSurfaceIDs.map(FrameContribution.sampled),
            shownRootSurfaceIDs: runtime.feeder.shownRootSurfaceIDs(outputID: outputID))
        graph.host.runtime.finishContentLatch(nowNs: clock, targets: [outputID: clock])
        return submissionID
    }

    /// The submitted frame `submissionID` presents, as its page flip
    /// completes; returns what the client received.
    func present(_ submissionID: UInt64, on outputID: UInt64) -> [WireMessage] {
        runtime.compositor.presentSubmittedFrame(
            outputID: outputID, outputGeneration: 1, submissionID: submissionID,
            timestampNs: clock, refreshNs: 16_666_666, sequence: submissionID, flags: 0)
        return client.drainEvents()
    }

    /// The submitted frame `submissionID` will never present.
    func discard(_ submissionID: UInt64, on outputID: UInt64) -> [WireMessage] {
        runtime.compositor.discardSubmittedFrames(
            outputID: outputID, outputGeneration: 1, submissionID: submissionID)
        return client.drainEvents()
    }

    func redrawQueued(on outputID: UInt64) -> Bool {
        guard let display = server.layout.display(id: outputID) else { return false }
        return display.clock.hasDemand
    }
}

private func done(_ events: [WireMessage], _ callback: UInt32) -> Bool {
    WireMessage.first(events, object: callback, opcode: 0) != nil
}

/// Frame callbacks follow visibility: an output's presentation completes the
/// callbacks of every surface its frame showed, whatever commit it sampled,
/// and no others.
@Suite(.serialized)
@MainActor
struct FrameCallbackVisibilityTests {
    @Test func oneUnchangedOpportunityServicesTheLatchedCallbacksAndGoesIdle() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let output = FrameCallbackScene.leftOutput
        scene.presentFrame(on: output)
        let compositor = scene.runtime.compositor
        let first = scene.requestFrame(wire)
        let second = scene.requestFrame(wire)
        compositor.choosePacingOutputs(tree: LayerTree(), lock: nil)
        let now: UInt64 = 1_000_000_000
        compositor.estimateCallbacks(outputID: output, targetNs: now)
        #expect(compositor.nextCallbackNs(outputs: nil) == now)
        #expect(compositor.nextCallbackNs(outputs: [FrameCallbackScene.rightOutput]) == nil)
        let later = scene.requestFrame(wire)
        compositor.serviceCallbacks(nowNs: now - 1, outputs: nil)
        #expect(!done(scene.client.drainEvents(), first))
        compositor.serviceCallbacks(nowNs: now, outputs: nil)
        let events = scene.client.drainEvents()
        #expect(done(events, first))
        #expect(done(events, second))
        #expect(!done(events, later))
        compositor.estimateCallbacks(outputID: output, targetNs: now + 1)
        let refresh = try #require(scene.server.layout.display(id: output)?.clock.refreshNs)
        #expect(compositor.nextCallbackNs(outputs: nil) == now + refresh)
        compositor.serviceCallbacks(nowNs: now + refresh, outputs: nil)
        #expect(done(scene.client.drainEvents(), later))
        #expect(compositor.nextCallbackNs(outputs: nil) == nil)
    }

    @Test func submissionTakesARacingDeadlineAndOnlyItsGenerationCanComplete() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let output = FrameCallbackScene.leftOutput
        let compositor = scene.runtime.compositor
        let callback = scene.requestFrame(wire)
        compositor.choosePacingOutputs(tree: LayerTree(), lock: nil)
        compositor.estimateCallbacks(outputID: output, targetNs: 10)
        let frame = scene.submitFrame(on: output)
        #expect(compositor.nextCallbackNs(outputs: nil) == nil)
        compositor.serviceCallbacks(nowNs: 10, outputs: nil)
        compositor.presentSubmittedFrame(
            outputID: output, outputGeneration: 0, submissionID: frame,
            timestampNs: 10, refreshNs: 16_666_667, sequence: 1, flags: 0)
        #expect(!done(scene.client.drainEvents(), callback))
        #expect(done(scene.present(frame, on: output), callback))
        #expect(surface.presentation.completedFrameCallbacks == 1)
    }

    @Test func revokingSyntheticCaptureLeavesHiddenCallbacksHeld() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        let window = scene.mapWindow(surface)
        let compositor = scene.runtime.compositor
        let callback = scene.requestFrame(wire)
        compositor.choosePacingOutputs(tree: LayerTree(), lock: nil)
        compositor.estimateCallbacks(outputID: FrameCallbackScene.leftOutput, targetNs: 10)
        window.minimized = true
        compositor.serviceCallbacks(nowNs: 10, outputs: nil)
        #expect(!done(scene.client.drainEvents(), callback))
        // The synthetic stream owns its own opportunity. No output,
        // submission or presentation evidence exists for a captured update.
        func streamTick(authorized: Bool) {
            guard authorized, compositor.displaysShowing(surface).isEmpty else { return }
            let state = surface.presentation
            state.completeEstimated(count: state.pendingCount, timestampNs: 100_000_000)
        }
        streamTick(authorized: true)
        #expect(done(scene.client.drainEvents(), callback))
        let held = scene.requestFrame(wire)
        streamTick(authorized: false)
        #expect(!done(scene.client.drainEvents(), held))
        #expect(compositor.nextCallbackNs(outputs: nil) == nil)
        window.minimized = false
        #expect(done(scene.presentFrame(on: FrameCallbackScene.leftOutput), held))
    }

    @Test func aSupersededCommitSeenOnlyOnASecondaryUsesThatFlip() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface, at: .init(x: 540, y: 40, width: 200, height: 100))
        let feedback = scene.allocateObject()
        var request = WireBuilder()
        request.message(object: scene.presentationObject, opcode: 1) {
            $0.object(wire)
            $0.newId(feedback)
        }
        request.message(object: wire, opcode: 6) { _ in }
        scene.client.send(request)
        scene.client.pump()
        surface.renderClientSurfaceID = 100
        surface.presentation.selectOutput(FrameCallbackScene.rightOutput)
        let events = scene.presentFrame(on: FrameCallbackScene.leftOutput, sampling: [100])
        #expect(WireMessage.first(events, object: feedback, opcode: 1) == nil)
        scene.commit(wire)
        let presented = try #require(
            WireMessage.first(scene.client.drainEvents(), object: feedback, opcode: 1))
        #expect(presented.u32(20) == 1)
    }

    @Test func aFrameRequestWithoutABufferSchedulesAFrameAndCompletesOnIt() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        // The first frame enters the window on its output.
        scene.presentFrame(on: FrameCallbackScene.leftOutput)
        #expect(!scene.redrawQueued(on: FrameCallbackScene.leftOutput))

        let callback = scene.requestFrame(wire)
        #expect(scene.redrawQueued(on: FrameCallbackScene.leftOutput))
        #expect(!scene.redrawQueued(on: FrameCallbackScene.rightOutput))
        #expect(done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
    }

    /// A frame composed before a callback's commit applied cannot show what
    /// that commit drew, so its presentation leaves the callback for the
    /// next frame.
    @Test func aFrameComposedBeforeTheCallbacksCommitLeavesItForTheNext() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        scene.presentFrame(on: FrameCallbackScene.leftOutput)

        let composed = scene.submitFrame(on: FrameCallbackScene.leftOutput)
        let callback = scene.requestFrame(wire)
        #expect(!done(scene.present(composed, on: FrameCallbackScene.leftOutput), callback))
        #expect(done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
    }

    /// A frame that took a callback and then never presents hands it to the
    /// next frame that shows the surface.
    @Test func aDiscardedFrameReturnsTheCallbacksItTook() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let callback = scene.requestFrame(wire)
        let lost = scene.submitFrame(on: FrameCallbackScene.leftOutput)
        #expect(!done(scene.discard(lost, on: FrameCallbackScene.leftOutput), callback))
        #expect(done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
    }

    @Test func onlyTheOutputShowingTheSurfaceCompletesItsCallback() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let callback = scene.requestFrame(wire)
        #expect(!done(scene.presentFrame(on: FrameCallbackScene.rightOutput), callback))
        #expect(done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
    }

    @Test func aHiddenWorkspaceHoldsCallbacksUntilShown() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        let window = scene.mapWindow(surface)
        window.spaceHidden = true
        let callback = scene.requestFrame(wire)
        #expect(!done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
        window.spaceHidden = false
        #expect(done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
    }

    @Test func aMinimizedWindowHoldsCallbacksUntilRestored() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        let window = scene.mapWindow(surface)
        window.minimized = true
        let callback = scene.requestFrame(wire)
        #expect(!done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
        window.minimized = false
        #expect(done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
    }

    @Test func aWindowBehindAFullscreenWindowHoldsCallbacksUntilUncovered() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let (_, fullscreenSurface) = try scene.makeSurface()
        let fullscreen = scene.mapWindow(
            fullscreenSurface, at: WindowRect(x: 0, y: 0, width: 640, height: 480))
        fullscreen.specialOutputID = FrameCallbackScene.leftOutput
        fullscreen.activeFullscreen = true

        let callback = scene.requestFrame(wire)
        #expect(!done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
        fullscreen.activeFullscreen = false
        #expect(done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
    }

    /// A fullscreen window covers the shell's panels on its output, as macOS
    /// hides the menu bar; the overlay layer stays above it.
    @Test func aShellPanelUnderAFullscreenWindowHoldsCallbacksButTheOverlayDoesNot() throws {
        let scene = try FrameCallbackScene()
        let (panelWire, panelSurface) = try scene.makeSurface()
        let panel = scene.mapWindow(
            panelSurface, source: .layerShell, at: WindowRect(x: 0, y: 0, width: 640, height: 28))
        panel.level = 100
        let (overlayWire, overlaySurface) = try scene.makeSurface()
        let overlay = scene.mapWindow(
            overlaySurface, source: .layerShell,
            at: WindowRect(x: 400, y: 40, width: 200, height: 80))
        overlay.level = Window.layerShellOverlayLevel
        let (_, fullscreenSurface) = try scene.makeSurface()
        let fullscreen = scene.mapWindow(
            fullscreenSurface, at: WindowRect(x: 0, y: 0, width: 640, height: 480))
        fullscreen.specialOutputID = FrameCallbackScene.leftOutput
        fullscreen.activeFullscreen = true

        let panelCallback = scene.requestFrame(panelWire)
        let overlayCallback = scene.requestFrame(overlayWire)
        let covered = scene.presentFrame(on: FrameCallbackScene.leftOutput)
        #expect(!done(covered, panelCallback))
        #expect(done(covered, overlayCallback))
        fullscreen.activeFullscreen = false
        #expect(done(scene.presentFrame(on: FrameCallbackScene.leftOutput), panelCallback))
    }

    /// The shell's panels under a fullscreen window leave its output free to
    /// scan the window out directly; an overlay-level surface above it, or a
    /// panel once the window leaves fullscreen, does not.
    @Test func aShellPanelUnderAFullscreenWindowLeavesItsOutputFreeToScanOut() throws {
        let scene = try FrameCallbackScene()
        let (_, panelSurface) = try scene.makeSurface()
        let panel = scene.mapWindow(
            panelSurface, source: .layerShell, at: WindowRect(x: 0, y: 0, width: 640, height: 28))
        panel.level = 100
        panel.currentOutputID = FrameCallbackScene.leftOutput
        let (_, fullscreenSurface) = try scene.makeSurface()
        let fullscreen = scene.mapWindow(
            fullscreenSurface, at: WindowRect(x: 0, y: 0, width: 640, height: 480))
        fullscreen.specialOutputID = FrameCallbackScene.leftOutput
        fullscreen.currentOutputID = FrameCallbackScene.leftOutput
        let output = FrameCallbackScene.leftOutput

        #expect(scene.graph.host.scanoutFacts()[output]?.layerShellActiveOnOutput == true)
        fullscreen.activeFullscreen = true
        #expect(scene.graph.host.scanoutFacts()[output]?.layerShellActiveOnOutput == false)

        let (_, overlaySurface) = try scene.makeSurface()
        let overlay = scene.mapWindow(
            overlaySurface, source: .layerShell,
            at: WindowRect(x: 400, y: 40, width: 200, height: 80))
        overlay.level = Window.layerShellOverlayLevel
        overlay.currentOutputID = output
        #expect(scene.graph.host.scanoutFacts()[output]?.layerShellActiveOnOutput == true)
        overlay.mapped = false
        fullscreen.activeFullscreen = false
        #expect(scene.graph.host.scanoutFacts()[output]?.layerShellActiveOnOutput == true)
    }

    @Test func whileLockedOnlyLockSurfacesCompleteCallbacks() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let (lockWire, lockSurface) = try scene.makeSurface()
        scene.mapWindow(
            lockSurface, source: .lock, at: WindowRect(x: 0, y: 0, width: 640, height: 480))
        _ = scene.graph.host.runtime.sessionLockDriver.sessionLockBegin()

        let callback = scene.requestFrame(wire)
        let lockCallback = scene.requestFrame(lockWire)
        let locked = scene.presentFrame(on: FrameCallbackScene.leftOutput)
        #expect(done(locked, lockCallback))
        #expect(!done(locked, callback))

        scene.graph.host.runtime.sessionLockDriver.sessionLockEnd()
        #expect(done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
    }

    @Test func subsurfaceCallbacksCompleteWithTheirRoot() throws {
        let scene = try FrameCallbackScene()
        let (rootWire, root) = try scene.makeSurface()
        let (childWire, _) = try scene.makeSurface()
        scene.attachSubsurface(childWire, to: rootWire)
        let window = scene.mapWindow(root)
        window.minimized = true

        // A synchronized subsurface's commit applies with its parent's.
        let callback = scene.requestFrame(childWire)
        scene.commit(rootWire)
        #expect(!done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
        window.minimized = false
        #expect(done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
    }

    /// Presentation feedback stays exact while callbacks follow visibility:
    /// a frame that shows the surface but samples older content completes
    /// the callback and leaves the feedback waiting for its own commit.
    @Test func feedbackWaitsForItsOwnCommitWhileCallbacksFollowVisibility() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let callback = scene.allocateObject()
        let feedback = scene.allocateObject()
        var request = WireBuilder()
        request.message(object: wire, opcode: 3) { $0.newId(callback) }
        request.message(object: scene.presentationObject, opcode: 1) {
            $0.object(wire)
            $0.newId(feedback)
        }
        request.message(object: wire, opcode: 6) { _ in }
        scene.client.send(request)
        scene.client.pump()
        // The surface's content now lives under 100; 99 is older content a
        // frame may still sample.
        surface.renderClientSurfaceID = 99
        surface.renderClientSurfaceID = 100

        let stale = scene.presentFrame(on: FrameCallbackScene.leftOutput, sampling: [99])
        #expect(done(stale, callback))
        #expect(WireMessage.first(stale, object: feedback, opcode: 1) == nil)

        let current = scene.presentFrame(on: FrameCallbackScene.leftOutput, sampling: [100])
        #expect(WireMessage.first(current, object: feedback, opcode: 1) != nil)
    }
}
