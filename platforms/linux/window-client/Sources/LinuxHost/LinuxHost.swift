// The Wayland application host. It owns the process's event loop, one
// Wayland connection, one Vulkan renderer and retained tree shared by every
// scene, the text system, and one xdg-shell toplevel per scene.
//
// The loop is the shell's: it waits on Wayland deliveries, the render wake,
// process-exit signals, and clipboard transfers through the io_uring reactor,
// with a timeout for the next key repeat; dispatches what arrived; and renders
// the scenes that have work and whose window's frame clock is due. A window's
// clock is its `wl_surface.frame` callbacks, so a window renders at most once
// per repaint opportunity the compositor grants it, and not at all while the
// compositor shows it nowhere. A frame samples its scenes' animations at the
// predicted presentation time, publishes them, and lets the renderer present
// each due window's surface.
//
// One seat serves every window: the input router sends each event to the
// scene of the window whose surface it arrived on, and one clipboard over the
// core data device serves every scene.

#if os(Linux)
import Foundation
import Glibc
internal import BitmeadowApp
import BitmeadowDiagnostics
internal import Layers
import LinuxAccessibility
import LinuxReactor
import RenderHost
import RenderModel
internal import BitmeadowUI
internal import BitmeadowWindowClientContracts
internal import BitmeadowWindowClientHost
import WindowClientInput
import WindowClientPasteboard
import WindowClientProcessC
internal import WindowClientRender
import WindowClientRuntime
import BitmeadowWindowClientWayland

@MainActor
final class BitmeadowLinuxHost: PlatformAppHost {
    let lifetime = ApplicationLifetime()
    private let desktop: BitmeadowDesktopHost
    private let renderWake: BitmeadowDesktopRenderWakeSink
    private let exitSignalFileDescriptor: Int32
    private let applicationID: String
    private let accessibility: AtSPIService
    private let accessibilityBridge: AtSPIBridge
    private let memoryPressure = LinuxMemoryPressure()
    private var controllers: [SceneID: LinuxSceneController] = [:]
    private var seat: BitmeadowDesktopSeat?
    private let inputRouter: BitmeadowDesktopInputRouter
    private var selection: BitmeadowDesktopSelectionAdapter?
    /// Every scene's clipboard: the one selection of the session.
    private let pasteboard: Pasteboard
    private var running = false
    /// Whether the event loop is suspended in the reactor, where other
    /// main-actor work runs.
    private var isWaiting = false
    private var exitStatus: Int32 = 0

    init(
        desktop: BitmeadowDesktopHost,
        renderWake: BitmeadowDesktopRenderWakeSink,
        exitSignalFileDescriptor: Int32
    ) {
        self.desktop = desktop
        self.renderWake = renderWake
        self.exitSignalFileDescriptor = exitSignalFileDescriptor
        self.applicationID = Self.defaultApplicationID()
        accessibility = AtSPIService(applicationName: applicationID)
        accessibilityBridge = AtSPIBridge(service: accessibility)
        // A session without input devices is legitimate: windows still render.
        let seat = BitmeadowDesktopSeat(client: desktop.wayland)
        self.seat = seat
        inputRouter = BitmeadowDesktopInputRouter(seat: seat, client: desktop.wayland)
        pasteboard = Pasteboard(adapter: UnavailablePasteboardAdapter())
        accessibility.onAction = { [weak self] request in
            guard let self, accessibilityBridge.perform(request) else { return false }
            requestRender()
            return true
        }
        memoryPressure?.onPressure = { [weak self] in
            guard let self else { return }
            for controller in controllers.values {
                controller.scene.uiContext.handleMemoryPressure()
            }
            desktop.renderer.relieveMemory()
        }
        configureSelection()
        desktop.wayland.onGlobalChanged = { [weak self] kind in
            self?.waylandGlobalChanged(kind)
        }
    }

    isolated deinit {
        close(exitSignalFileDescriptor)
    }

    // MARK: PlatformAppHost

    func makeContext(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> Context {
        let sink = RenderCommitSink(
            store: desktop.retainedStore,
            resourceHost: desktop.resourceHost,
            runtimeHost: desktop.applicationHost.layersHost)
        do {
            return try Context(commitSink: sink)
        } catch {
            throw .contextUnavailable(String(describing: error))
        }
    }

    func makeServices(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> UIHostServices {
        let sceneID = request.id.rawValue
        return UIHostServices(
            textSystem: desktop.textSystem,
            pasteboard: pasteboard,
            imageSourceResolver: .directResourcesOnly,
            externalImages: desktop.renderer.externalImages,
            diagnosticSink: { diagnostic in
                BitmeadowLogger(subsystem: "linux-host").error(
                    "scene \(sceneID) UI service failure: \(diagnostic)")
            })
    }

    func present(
        _ scene: WindowScene,
        request: ScenePresentationRequest
    ) throws(PlatformAppHostError) {
        guard let window = scene.windows.first else {
            throw .presentationFailed("scene \(request.id.rawValue) has no window")
        }
        let controller: LinuxSceneController
        do {
            controller = try LinuxSceneController(
                desktop: desktop,
                request: request,
                scene: scene,
                window: window,
                applicationID: applicationID,
                onFrameRequest: { [weak self] in self?.frameRequested() },
                onClose: { [weak self] in self?.sceneDidClose($0) })
        } catch {
            throw .presentationFailed(
                "scene \(request.id.rawValue) has no Wayland window: \(error)")
        }
        accessibilityBridge.attach(scene)
        controllers[request.id] = controller
        inputRouter.register(window: window, forSurface: controller.surfaceIdentity)
        // BitmeadowUI decides which cursor from the tracking areas under the
        // pointer; the seat asks the compositor for it.
        scene.onCursorChange = { [weak self] cursor in
            self?.seat?.setCursor(BitmeadowDesktopInputRouter.cursorShape(for: cursor))
        }
        controller.applySurfaceAssociation()
        scene.transition(to: .active)
    }

    /// Scene materialization is complete. The process loop that drove
    /// discovery can now service the host's runtime sources.
    func run() {
        running = !controllers.isEmpty
    }

    func serve() async -> Int32 {
        while await turn() {}
        return exitStatus
    }

    func shutdown() async {
        detach()
        desktop.renderer.stop()
        await desktop.renderer.termination.wait()
    }

    func tearDownScenes() {
        running = false
        desktop.wayland.onGlobalChanged = nil
        for controller in Array(controllers.values) { controller.close() }
        accessibility.close()
        pasteboard.shutdown()
        selection = nil
    }

    // MARK: Event loop

    /// One pass of the event loop: wait for the display, the render wake, or
    /// a signal; dispatch what arrived; render the scenes that have work and
    /// are due. Returns false once the loop should stop.
    func turn() async -> Bool {
        guard running else { return false }
        let client = desktop.wayland

        let now = BitmeadowWindowClientMonotonicClock.nowNanoseconds()
        var deadlines = BitmeadowWindowClientDeadlineSet()
        deadlines.add(relativeNanoseconds: inputRouter.nanosecondsUntilNextRepeat(nowNs: now))
        deadlines.add(
            relativeNanoseconds: selection?.nanosecondsUntilTransferDeadline(nowNanoseconds: now))
        var interests = [
            LinuxReactorInterest(
                token: Token.display.rawValue,
                fileDescriptor: client.eventFD,
                events: Int16(POLLIN),
                mode: .multishot),
            LinuxReactorInterest(
                token: Token.renderWake.rawValue,
                fileDescriptor: renderWake.fileDescriptor,
                events: Int16(POLLIN),
                mode: .multishot),
            LinuxReactorInterest(
                token: Token.exitSignal.rawValue,
                fileDescriptor: exitSignalFileDescriptor,
                events: Int16(POLLIN),
                mode: .multishot),
        ]
        deadlines.add(relativeMicroseconds: accessibility.timeoutMicroseconds())
        let bus = accessibility.fileDescriptor
        let events = accessibility.pollEvents
        if BitmeadowWindowClientPollInterestPolicy.shouldRegister(
            fileDescriptor: bus, events: events)
        {
            interests.append(
                LinuxReactorInterest(
                    token: Token.accessibility.rawValue, fileDescriptor: bus, events: events))
        }
        if let memoryPressure, memoryPressure.fileDescriptor >= 0 {
            interests.append(
                LinuxReactorInterest(
                    token: Token.memoryPressure.rawValue,
                    fileDescriptor: memoryPressure.fileDescriptor,
                    events: memoryPressure.pollEvents))
        }
        for descriptor in selection?.pollDescriptors ?? [] {
            interests.append(
                LinuxReactorInterest(
                    token: Token.selectionTransfer.rawValue << Self.tokenKindShift
                        | descriptor.token,
                    fileDescriptor: descriptor.fileDescriptor,
                    events: descriptor.events))
        }

        let batch: LinuxReactorBatch
        do {
            desktop.renderer.awaitsFrame = controllers.values.contains(where: \.needsFrame)
            isWaiting = true
            defer { isWaiting = false }
            batch = try await desktop.reactor.wait(
                interests: interests,
                timeoutNanoseconds: deadlines.earliestNanoseconds)
        } catch {
            stop(status: 1, "event reactor failed: \(error)")
            return false
        }

        var displayEvents: Int16 = 0
        let eventTime = BitmeadowWindowClientMonotonicClock.nowNanoseconds()
        var accessibilityEvents: Int16 = 0
        for event in batch.events {
            if event.token >> Self.tokenKindShift == Token.selectionTransfer.rawValue {
                selection?.processPollResult(
                    token: event.token & Self.tokenInstanceMask,
                    result: BitmeadowWindowClientPollResult(
                        revents: event.failureCode == nil ? event.returnedEvents : Int16(POLLERR)),
                    nowNanoseconds: eventTime)
                continue
            }
            switch Token(rawValue: event.token) {
            case .display:
                displayEvents |= event.failureCode == nil ? event.returnedEvents : Int16(POLLERR)
            case .renderWake:
                if renderWake.drain() { requestRender() }
            case .exitSignal:
                _ = bitmeadow_window_client_consume_exit_signal(exitSignalFileDescriptor)
                stop(status: 0, nil)
            case .accessibility:
                accessibilityEvents |=
                    event.failureCode == nil ? event.returnedEvents : Int16(POLLERR)
            case .memoryPressure:
                if event.failureCode == nil, event.returnedEvents & Int16(POLLERR) == 0 {
                    memoryPressure?.process()
                } else {
                    memoryPressure?.transportDidFail(operation: "polling memory pressure")
                }
            case .selectionTransfer, nil:
                break
            }
        }
        // Include input preceding a render tick even when only the render
        // wake made the readiness snapshot. Delivery takes one finite batch.
        if displayEvents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0
            || client.dispatchEvents() < 0
        {
            client.markCompositorDisconnected()
            stop(status: 1, "the Wayland compositor disconnected")
            return false
        }
        // Finish the display read before dispatching actions that can change a scene.
        if BitmeadowWindowClientPollResult(revents: accessibilityEvents).isTerminal {
            accessibility.transportDidFail(operation: "polling AT-SPI")
        } else if accessibilityEvents != 0 || accessibility.timeoutMicroseconds() == 0 {
            // A question is about what the display shows now.
            let moved = controllers.values.map { $0.scene.catchUpWithDisplay() }
            if moved.contains(true) { accessibilityBridge.publish() }
            _ = accessibility.process()
        }
        let afterDispatch = BitmeadowWindowClientMonotonicClock.nowNanoseconds()
        selection?.expireTransfers(nowNanoseconds: afterDispatch)
        if inputRouter.nanosecondsUntilNextRepeat(nowNs: afterDispatch) == 0 {
            inputRouter.advanceKeyRepeat(nowNs: afterDispatch)
        }
        renderFrameIfDue()
        if controllers.isEmpty { stop(status: 0, nil) }
        return running
    }

    /// End the loop's wait for a scene that gained work during it, such as a
    /// view a task added: no event is coming to carry the change. A request
    /// made during a pass is served by that pass or by the window's next
    /// frame callback, so it wakes nothing and an animation keeps its pace.
    private func frameRequested() {
        if isWaiting { desktop.reactor.wake() }
    }

    /// Give every scene work: something global changed.
    func requestRender() {
        for controller in controllers.values { controller.requestFrame() }
    }

    /// Render the scenes that have work and whose window's frame clock is
    /// due. A due scene that still animates but presented nothing asks its
    /// clock for the next tick, so it advances at the rate it is shown.
    private func renderFrameIfDue() {
        let renderer = desktop.renderer
        if renderer.deviceLost {
            stop(status: 1, "the Vulkan device was lost")
            return
        }
        guard controllers.values.contains(where: \.needsFrame) else { return }
        let targets = renderer.frameTargets()
        let due = controllers.values.filter { controller in
            controller.needsFrame
                && (controller.presentedOutputID.map { targets[$0] != nil } ?? true)
        }
        guard !due.isEmpty else { return }
        // Each scene runs its frame at its own window's target, where the
        // renderer also evaluates its layer animations. A scene without a
        // rendered surface yet presents as soon as it can.
        let now = BitmeadowWindowClientMonotonicClock.nowNanoseconds()
        for controller in due {
            controller.prepareFrame(
                target: controller.presentedOutputID.flatMap { targets[$0] } ?? .immediate(now))
        }
        // External frames awaiting release belong to no one scene.
        if renderer.externalImages.awaitingRelease { requestRender() }
        let ticking = controllers.values.filter(\.needsFrame)
            .compactMap(\.presentedOutputID).map { Set([$0]) }
        renderer.renderDueSurfaces(targets: targets, ticking: ticking)
        // The renderer runs layer animations by itself. A scene comes back for
        // the end of each, which belongs to no one scene either.
        if let end = desktop.retainedStore.nextAnimationEndNanoseconds {
            for controller in controllers.values { controller.requestFrame(at: end) }
        }
        // After the frame, which no assistive technology may delay.
        accessibilityBridge.publish()
    }

    private func stop(status: Int32, _ reason: String?) {
        if let reason { BitmeadowLogger(subsystem: "linux-host").error(reason) }
        if running { exitStatus = status }
        running = false
    }

    // MARK: Scenes

    func sceneDidClose(_ controller: LinuxSceneController) {
        accessibilityBridge.detach(controller.scene)
        inputRouter.unregister(surfaceID: controller.surfaceIdentity)
        if controllers[controller.request.id] === controller {
            controllers[controller.request.id] = nil
        }
    }

    // MARK: Seat

    /// Rebind what depends on a global the compositor replaced: the seat and
    /// everything scoped to it, or the data device the clipboard rides.
    private func waylandGlobalChanged(_ kind: BitmeadowDesktopCapabilityKind) {
        guard running else { return }
        switch kind {
        case .seat:
            let replacement = BitmeadowDesktopSeat(client: desktop.wayland)
            seat = replacement
            inputRouter.replaceSeat(replacement, client: desktop.wayland)
            configureSelection()
        case .dataDevice:
            configureSelection()
        default:
            break
        }
    }

    /// Put the clipboard on the current seat's data device, or make it
    /// unavailable without one.
    private func configureSelection() {
        selection?.shutdown()
        selection = seat.flatMap { seat in
            BitmeadowDesktopSelectionAdapter(
                client: desktop.wayland,
                seat: seat,
                pollSetDidChange: { [reactor = desktop.reactor] in reactor.wake() },
                diagnosticHandler: { [weak pasteboard] operation, failure in
                    pasteboard?.reportAdapterFailure(failure, operation: operation)
                })
        }
        pasteboard.replaceAdapter(selection ?? UnavailablePasteboardAdapter())
    }

    /// The xdg-shell application ID: the executable's name, which is the
    /// name its desktop entry carries.
    private static func defaultApplicationID() -> String {
        ProcessInfo.processInfo.processName
    }

    /// A reactor token's kind sits above its instance, which only clipboard
    /// transfers carry.
    private static let tokenKindShift: UInt64 = 56
    private static let tokenInstanceMask: UInt64 = (1 << tokenKindShift) - 1

    private enum Token: UInt64 {
        case display = 1
        case renderWake = 2
        case exitSignal = 3
        case selectionTransfer = 4
        case accessibility = 5
        case memoryPressure = 6
    }
}
#endif
