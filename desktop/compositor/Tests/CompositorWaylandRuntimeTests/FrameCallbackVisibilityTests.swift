@testable import FramePlanning
import CompositorServer
import CompositorServerTypes
import CompositorWindowScene
import Glibc
import Layers
import RenderModel
import Renderer
import Testing
import WaylandProtocolTypes
import WaylandTestSupport

@testable import CompositorWaylandRuntime

extension FrameContribution {
    static func sampled(_ clientSurfaceID: UInt64) -> Self {
        var view = Self.direct(
            clientSurfaceID: clientSurfaceID, content: nil, width: 640, height: 480)
        view.path = .sampled
        return view
    }
}

extension WlCompositor {
    /// A frame latched and accepted at once, as `outputID`'s submission.
    func submitFrame(
        outputID: UInt64, outputGeneration: UInt64, submissionID: UInt64,
        contributions: [FrameContribution], shownRootSurfaceIDs: Set<UInt32>,
        clientDriven: Bool = false
    ) {
        submitFrame(
            latchFrame(
                outputID: outputID, shownRootSurfaceIDs: shownRootSurfaceIDs,
                lockGeneration: nil),
            outputGeneration: outputGeneration, submissionID: submissionID,
            contributions: contributions, clientDriven: clientDriven)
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

    private var wmBase: UInt32?
    private var shm: UInt32?

    /// The bound `xdg_wm_base`, bound by `request` the first time.
    private func xdgWmBase(binding request: inout WireBuilder) throws -> UInt32 {
        if let wmBase { return wmBase }
        let base = allocateObject()
        try bind(&request, "xdg_wm_base", base)
        wmBase = base
        return base
    }

    /// An xdg toplevel the client maps with a `width` by `height` buffer,
    /// and the window the compositor made of it.
    func mapToplevel(width: Int32 = 64, height: Int32 = 64) throws
        -> (wire: UInt32, surface: WlSurface, role: UInt32, window: Window)
    {
        // libwayland takes new ids only in order, so the surface, which
        // sends its own request, comes first.
        let (wire, surface) = try makeSurface()
        var request = WireBuilder()
        let base = try xdgWmBase(binding: &request)
        let role = allocateObject()
        request.message(object: base, opcode: 2) {  // get_xdg_surface
            $0.newId(role)
            $0.object(wire)
        }
        request.message(object: role, opcode: 1) { $0.newId(allocateObject()) }  // get_toplevel
        request.message(object: wire, opcode: 6) { _ in }
        client.send(request)
        client.pump()
        let configure = try #require(
            WireMessage.first(client.drainEvents(), object: role, opcode: 0))

        var map = WireBuilder()
        let pool: UInt32
        if let shm {
            pool = shm
        } else {
            pool = allocateObject()
            try bind(&map, "wl_shm", pool)
            shm = pool
        }
        let stride = width * 4
        let fd = unsafe memfd_create("nucleus-frame-callback-toplevel", 0)
        try #require(fd >= 0)
        let memory = OwnedTestFD(fd)
        try #require(ftruncate(fd, off_t(stride * height)) == 0)
        let shmPool = allocateObject()
        map.message(object: pool, opcode: 0) {  // create_pool, its fd alongside
            $0.newId(shmPool)
            $0.int(stride * height)
        }
        let buffer = allocateObject()
        map.message(object: shmPool, opcode: 0) {  // create_buffer
            $0.newId(buffer)
            $0.int(0)
            $0.int(width)
            $0.int(height)
            $0.int(stride)
            $0.uint(0)
        }
        map.message(object: role, opcode: 4) { $0.uint(configure.u32(0)) }  // ack_configure
        map.message(object: wire, opcode: 1) {  // attach
            $0.object(buffer)
            $0.int(0)
            $0.int(0)
        }
        map.message(object: wire, opcode: 6) { _ in }
        try client.send(map, fds: memory)
        client.pump()
        let error = WaylandProtocolConformanceTests.WireError.first(client.drainEvents())
        #expect(error == nil, "the toplevel was refused: \(String(describing: error))")
        // The scene driver publishes the extent once it uploads the buffer,
        // which this scene does not.
        surface.committedLogicalWidth = Double(width)
        surface.committedLogicalHeight = Double(height)
        let window = try #require(
            server.windows.windows.first { $0.surfaceObjectId == surface.objectId })
        return (wire, surface, role, window)
    }

    /// Opens an xdg popup over the mapped xdg surface `parentRole`, and
    /// returns the popup's wire id.
    func openPopup(over parentRole: UInt32) throws -> UInt32 {
        var request = WireBuilder()
        let base = try xdgWmBase(binding: &request)
        let positioner = allocateObject()
        request.message(object: base, opcode: 1) { $0.newId(positioner) }
        request.message(object: positioner, opcode: 1) {  // set_size
            $0.int(100)
            $0.int(50)
        }
        request.message(object: positioner, opcode: 2) {  // set_anchor_rect
            $0.int(0)
            $0.int(0)
            $0.int(10)
            $0.int(10)
        }
        let child = allocateObject()
        request.message(object: compositorObject, opcode: 0) { $0.newId(child) }
        let childRole = allocateObject()
        request.message(object: base, opcode: 2) {
            $0.newId(childRole)
            $0.object(child)
        }
        let popup = allocateObject()
        request.message(object: childRole, opcode: 2) {  // get_popup
            $0.newId(popup)
            $0.object(parentRole)
            $0.object(positioner)
        }
        client.send(request)
        client.pump()
        let error = WaylandProtocolConformanceTests.WireError.first(client.drainEvents())
        #expect(error == nil, "the popup was refused: \(String(describing: error))")
        return popup
    }

    /// Dismisses the popup `popup`.
    func closePopup(_ popup: UInt32) {
        var request = WireBuilder()
        request.message(object: popup, opcode: 0) { _ in }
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
        submit(
            latch(outputID), contributions: clientSurfaceIDs.map(FrameContribution.sampled))
    }

    /// Latches `outputID`'s next frame, whose reply the test makes.
    func latch(_ outputID: UInt64) -> LatchedFrame {
        clock += 16_666_666
        graph.host.runtime.latchScene(nowNs: clock, targets: [outputID: clock])
        defer { graph.host.runtime.finishContentLatch(nowNs: clock, targets: [outputID: clock]) }
        return latchShown(outputID)
    }

    /// Latches what `outputID` shows without applying anything new.
    func latchShown(_ outputID: UInt64) -> LatchedFrame {
        runtime.compositor.latchFrame(
            outputID: outputID,
            shownRootSurfaceIDs: runtime.feeder.shownRootSurfaceIDs(outputID: outputID),
            lockGeneration: nil)
    }

    /// The display accepts the frame that latched `latched`; returns its
    /// submission.
    func submit(_ latched: LatchedFrame, contributions: [FrameContribution] = []) -> UInt64 {
        let submissionID = nextSubmissionID
        nextSubmissionID += 1
        runtime.compositor.submitFrame(
            latched, outputGeneration: 1, submissionID: submissionID,
            contributions: contributions)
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

/// Frame callbacks follow visibility: an output's submission completes the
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
        let latched = scene.latchShown(output)
        // Committed while the frame is composed, so its reply answers only
        // the two before.
        let later = scene.requestFrame(wire)
        compositor.estimateCallbacks(latched, targetNs: now)
        #expect(compositor.nextCallbackNs(outputs: nil) == now)
        #expect(compositor.nextCallbackNs(outputs: [FrameCallbackScene.rightOutput]) == nil)
        compositor.serviceCallbacks(nowNs: now - 1, outputs: nil)
        #expect(!done(scene.client.drainEvents(), first))
        compositor.serviceCallbacks(nowNs: now, outputs: nil)
        let events = scene.client.drainEvents()
        #expect(done(events, first))
        #expect(done(events, second))
        #expect(!done(events, later))
        compositor.estimateCallbacks(scene.latchShown(output), targetNs: now + 1)
        let refresh = try #require(scene.server.layout.display(id: output)?.clock.refreshNs)
        #expect(compositor.nextCallbackNs(outputs: nil) == now + refresh)
        compositor.serviceCallbacks(nowNs: now + refresh, outputs: nil)
        #expect(done(scene.client.drainEvents(), later))
        #expect(compositor.nextCallbackNs(outputs: nil) == nil)
    }

    @Test func submissionBeatsARacingDeadlineAndFlipCannotRepeatTheCallback() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let output = FrameCallbackScene.leftOutput
        let compositor = scene.runtime.compositor
        let callback = scene.requestFrame(wire)
        compositor.choosePacingOutputs(tree: LayerTree(), lock: nil)
        compositor.estimateCallbacks(scene.latchShown(output), targetNs: 10)
        let frame = scene.submitFrame(on: output)
        #expect(done(scene.client.drainEvents(), callback))
        #expect(compositor.nextCallbackNs(outputs: nil) == nil)
        compositor.serviceCallbacks(nowNs: 10, outputs: nil)
        compositor.presentSubmittedFrame(
            outputID: output, outputGeneration: 0, submissionID: frame,
            timestampNs: 10, refreshNs: 16_666_667, sequence: 1, flags: 0)
        #expect(!done(scene.client.drainEvents(), callback))
        #expect(!done(scene.present(frame, on: output), callback))
        #expect(surface.presentation.completedFrameCallbacks == 1)
    }

    @Test func revokingSyntheticCaptureLeavesHiddenCallbacksHeld() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        let window = scene.mapWindow(surface)
        let compositor = scene.runtime.compositor
        let callback = scene.requestFrame(wire)
        compositor.choosePacingOutputs(tree: LayerTree(), lock: nil)
        compositor.estimateCallbacks(
            scene.latchShown(FrameCallbackScene.leftOutput), targetNs: 10)
        window.minimized = true
        compositor.serviceCallbacks(nowNs: 10, outputs: nil)
        #expect(!done(scene.client.drainEvents(), callback))
        // The synthetic stream owns its own opportunity. No output,
        // submission or presentation evidence exists for a captured update.
        func streamTick(authorized: Bool) {
            guard authorized, compositor.displaysShowing(surface).isEmpty else { return }
            let state = surface.presentation
            state.completeFrameCallbacks(
                through: state.currentCommitID, timestampNs: 100_000_000)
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

    @Test func aDiscardAfterSubmissionDoesNotReplayTheCallback() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        let callback = scene.requestFrame(wire)
        let lost = scene.submitFrame(on: FrameCallbackScene.leftOutput)
        #expect(done(scene.client.drainEvents(), callback))
        #expect(!done(scene.discard(lost, on: FrameCallbackScene.leftOutput), callback))
        #expect(!done(scene.presentFrame(on: FrameCallbackScene.leftOutput), callback))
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

    /// A popup over a fullscreen window keeps it off its output's plane
    /// while it is open, but leaves the window's allocation preference
    /// alone: the client keeps the buffers it allocated to scan out. A
    /// subsurface lasts, and takes the preference away.
    @Test func aPopupLeavesAFullscreenWindowItsAllocationPreference() throws {
        let scene = try FrameCallbackScene()
        let output = FrameCallbackScene.leftOutput
        let (wire, surface, role, window) = try scene.mapToplevel()
        window.specialOutputID = output
        window.currentOutputID = output
        window.activeFullscreen = true
        /// The surface the output may scan out now, and the one offered its
        /// layouts to allocate in.
        func candidates() -> (plane: UInt32?, allocation: UInt32?) {
            let facts = scene.graph.host.scanoutFacts()[output]
            return (facts?.fullscreenRoot?.surfaceObjectID, facts?.allocationCandidate)
        }
        #expect(candidates().plane == surface.objectId)
        #expect(candidates().allocation == surface.objectId)

        let popup = try scene.openPopup(over: role)
        #expect(candidates().plane == nil, "the popup is drawn over the window")
        #expect(candidates().allocation == surface.objectId)
        scene.closePopup(popup)
        #expect(candidates().plane == surface.objectId)

        let (child, _) = try scene.makeSurface()
        scene.attachSubsurface(child, to: wire)
        scene.commit(wire)
        #expect(candidates().plane == nil)
        #expect(candidates().allocation == nil)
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

    /// Commits on `wire` with a frame callback and presentation feedback.
    private func commit(
        _ wire: UInt32, in scene: FrameCallbackScene
    ) -> (callback: UInt32, feedback: UInt32) {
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
        return (callback, feedback)
    }

    private func presented(_ events: [WireMessage], _ feedback: UInt32) -> Bool {
        WireMessage.first(events, object: feedback, opcode: 1) != nil
    }

    private func discarded(_ events: [WireMessage], _ feedback: UInt32) -> Bool {
        WireMessage.first(events, object: feedback, opcode: 2) != nil
    }

    /// A commit made while a frame is composed belongs to the next one: the
    /// reply acknowledges the commit the frame latched, and that commit's
    /// feedback outlives its replacement until the frame flips.
    @Test func aHeldReplyAcknowledgesOnlyTheCommitItsFrameLatched() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        surface.renderClientSurfaceID = 100
        let output = FrameCallbackScene.leftOutput
        scene.presentFrame(on: output, sampling: [100])

        let shown = commit(wire, in: scene)
        let latched = scene.latch(output)
        let next = commit(wire, in: scene)
        #expect(scene.client.drainEvents().allSatisfy { $0.objectId != shown.feedback })

        let submission = scene.submit(latched, contributions: [.sampled(100)])
        let accepted = scene.client.drainEvents()
        #expect(done(accepted, shown.callback))
        #expect(!done(accepted, next.callback))
        #expect(scene.redrawQueued(on: output))
        let flipped = scene.present(submission, on: output)
        #expect(presented(flipped, shown.feedback))
        #expect(flipped.allSatisfy { $0.objectId != next.feedback })

        let following = scene.presentFrame(on: output, sampling: [100])
        #expect(done(following, next.callback))
        #expect(presented(following, next.feedback))
    }

    /// A frame that was never shown gives back what it latched: a replaced
    /// commit is discarded, and the current one waits for another frame.
    @Test func aFrameNotShownReleasesItsLatch() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        surface.renderClientSurfaceID = 100
        let output = FrameCallbackScene.leftOutput
        scene.presentFrame(on: output, sampling: [100])

        let replaced = commit(wire, in: scene)
        let latched = scene.latch(output)
        let current = commit(wire, in: scene)
        #expect(scene.client.drainEvents().allSatisfy { $0.objectId != replaced.feedback })
        scene.runtime.compositor.releaseFrame(latched)
        let released = scene.client.drainEvents()
        #expect(discarded(released, replaced.feedback))
        #expect(!done(released, replaced.callback))

        let unchanged = scene.latch(output)
        scene.runtime.compositor.releaseFrame(unchanged)
        #expect(scene.client.drainEvents().isEmpty)
        let shown = scene.presentFrame(on: output, sampling: [100])
        #expect(done(shown, replaced.callback))
        #expect(done(shown, current.callback))
        #expect(presented(shown, current.feedback))
    }

    /// Two outputs compose one commit and their replies come back in the
    /// other order: its feedback reports the output that paces the surface.
    @Test func repliesFromTwoOutputsSettleOneCommitOnItsPacingOutput() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface, at: .init(x: 540, y: 40, width: 200, height: 100))
        surface.renderClientSurfaceID = 100
        let (left, right) = (FrameCallbackScene.leftOutput, FrameCallbackScene.rightOutput)
        surface.presentation.selectOutput(left)

        let shown = commit(wire, in: scene)
        let leftFrame = scene.latch(left)
        let rightFrame = scene.latch(right)
        scene.commit(wire)
        let rightSubmission = scene.submit(rightFrame, contributions: [.sampled(100)])
        #expect(!done(scene.client.drainEvents(), shown.callback))
        let secondary = scene.present(rightSubmission, on: right)
        #expect(secondary.allSatisfy { $0.objectId != shown.feedback })

        let leftSubmission = scene.submit(leftFrame, contributions: [.sampled(100)])
        #expect(done(scene.client.drainEvents(), shown.callback))
        let primary = scene.present(leftSubmission, on: left)
        let message = try #require(
            WireMessage.first(primary, object: shown.feedback, opcode: 1))
        #expect(message.u32(20) == UInt32(leftSubmission))
        #expect(scene.present(leftSubmission, on: left).isEmpty)
    }

    /// The renderer names the content it read. A frame composed before the
    /// latched commit's upload landed shows an earlier one, and cannot
    /// acknowledge the commit.
    @Test func aFrameThatReadOtherContentDoesNotAcknowledgeTheLatchedCommit() throws {
        let scene = try FrameCallbackScene()
        let (wire, surface) = try scene.makeSurface()
        scene.mapWindow(surface)
        surface.renderClientSurfaceID = 100
        surface.didImportContent(generation: 7)
        let output = FrameCallbackScene.leftOutput
        let latest = commit(wire, in: scene)
        func view(of content: UInt64) -> FrameContribution {
            var view = FrameContribution.sampled(100)
            view.content = content
            return view
        }

        let early = scene.submit(scene.latch(output), contributions: [view(of: 6)])
        #expect(!presented(scene.present(early, on: output), latest.feedback))
        let current = scene.submit(scene.latch(output), contributions: [view(of: 7)])
        #expect(presented(scene.present(current, on: output), latest.feedback))
    }

    @Test func destroyingASurfaceSettlesItsLatchedCommitOnce() throws {
        let scene = try FrameCallbackScene()
        // Only the client holds the surface once this returns.
        let wire = try {
            let (wire, surface) = try scene.makeSurface()
            scene.mapWindow(surface)
            surface.renderClientSurfaceID = 100
            return wire
        }()
        let output = FrameCallbackScene.leftOutput
        let last = commit(wire, in: scene)
        let latched = scene.latch(output)
        var request = WireBuilder()
        request.message(object: wire, opcode: 0) { _ in }
        scene.client.send(request)
        scene.client.pump()
        #expect(discarded(scene.client.drainEvents(), last.feedback))

        let submission = scene.submit(latched, contributions: [.sampled(100)])
        let events = scene.client.drainEvents() + scene.present(submission, on: output)
        #expect(events.allSatisfy { $0.objectId != last.feedback && $0.objectId != last.callback })
    }
}
