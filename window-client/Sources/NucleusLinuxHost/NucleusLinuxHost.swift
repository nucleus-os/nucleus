// The Wayland application host. It owns the process's event loop, one
// Wayland connection, one Vulkan renderer and retained tree shared by every
// scene, the text system, and one xdg-shell toplevel per scene.
//
// The loop is the shell's: it waits on the Wayland display, the render wake,
// process-exit signals, and clipboard transfers through the io_uring reactor,
// with a timeout for the next key repeat; dispatches what arrived; and renders
// the scenes that have work and whose window's frame clock is due. A window's
// clock is its `wl_surface.frame` callbacks, so a window renders at most once
// per presentation the compositor makes of it, and not at all while the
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
package import NucleusApp
import NucleusDiagnostics
package import NucleusLayers
import NucleusLinuxReactor
import NucleusRenderHost
import NucleusRenderModel
package import NucleusUI
internal import NucleusWindowClientContracts
package import NucleusWindowClientHost
import NucleusWindowClientInput
import NucleusWindowClientPasteboard
import NucleusWindowClientProcessC
import NucleusWindowClientRender
import NucleusWindowClientRuntime
import NucleusWindowClientWayland

@MainActor
package final class NucleusLinuxHost: PlatformAppHost {
    package let lifetime = ApplicationLifetime()
    package let desktop: NucleusDesktopHost
    private let renderWake: NucleusDesktopRenderWakeSink
    private let exitSignalFileDescriptor: Int32
    private let applicationID: String
    private var controllers: [SceneID: LinuxSceneController] = [:]
    private var seat: NucleusDesktopSeat?
    private let inputRouter: NucleusDesktopInputRouter
    private var selection: NucleusDesktopSelectionAdapter?
    /// Every scene's clipboard: the one selection of the session.
    private let pasteboard: Pasteboard
    private var displayNeedsWrite = false
    private var running = true
    private var exitStatus: Int32 = 0

    /// Connect to the session's Wayland compositor and bring up the renderer.
    /// Returns nil when there is no compositor, when it lacks xdg-shell,
    /// `wp_viewporter`, or `wp_fractional_scale_manager_v1`, or when no Vulkan
    /// device can present to it.
    package init?(configuration: NucleusDesktopHostConfiguration = .init()) {
        let log = NucleusLogger(subsystem: "linux-host")
        // Blocked before the renderer starts worker threads, which inherit
        // the mask, so the signalfd is the only delivery path.
        let exitSignalFileDescriptor = nucleus_window_client_create_exit_signal_fd()
        guard exitSignalFileDescriptor >= 0 else {
            log.error("cannot install the process-exit signal descriptor")
            return nil
        }
        guard let renderWake = NucleusDesktopRenderWakeSink() else {
            close(exitSignalFileDescriptor)
            log.error("cannot create the render wake descriptor")
            return nil
        }
        guard
            let desktop = NucleusDesktopHost(
                configuration: configuration,
                asyncRenderWakeSink: renderWake)
        else {
            close(exitSignalFileDescriptor)
            log.error("no Wayland compositor with a Vulkan-presentable device")
            return nil
        }
        let missing = Self.requiredCapabilities.filter {
            desktop.capability(for: $0)?.isValid != true
        }
        guard missing.isEmpty else {
            close(exitSignalFileDescriptor)
            log.error(
                "the compositor lacks "
                    + missing.map(\.rawValue).joined(separator: ", "))
            return nil
        }
        self.desktop = desktop
        self.renderWake = renderWake
        self.exitSignalFileDescriptor = exitSignalFileDescriptor
        self.applicationID = Self.defaultApplicationID()
        // A session without input devices is legitimate: windows still render.
        let seat = NucleusDesktopSeat(client: desktop.wayland)
        self.seat = seat
        inputRouter = NucleusDesktopInputRouter(seat: seat, client: desktop.wayland)
        pasteboard = Pasteboard(adapter: UnavailablePasteboardAdapter())
        configureSelection()
        desktop.wayland.onGlobalChanged = { [weak self] kind in
            self?.waylandGlobalChanged(kind)
        }
    }

    isolated deinit {
        close(exitSignalFileDescriptor)
    }

    static let requiredCapabilities: [NucleusDesktopCapabilityKind] = [
        .compositor, .windowManagement, .viewporter, .fractionalScale,
    ]

    // MARK: PlatformAppHost

    package func makeContext(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> Context {
        let sceneID = request.id
        let sink = RenderCommitSink(
            store: desktop.retainedStore,
            resourceHost: desktop.resourceHost,
            runtimeHost: desktop.applicationHost.layersHost,
            requestFrame: { [weak self] in
                self?.controllers[sceneID]?.requestFrame()
            })
        do {
            return try Context(commitSink: sink)
        } catch {
            throw .contextUnavailable(String(describing: error))
        }
    }

    package func makeServices(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> UIHostServices {
        let sceneID = request.id.rawValue
        return UIHostServices(
            textSystem: desktop.textSystem,
            pasteboard: pasteboard,
            imageSourceResolver: .directResourcesOnly,
            externalImages: desktop.renderer.externalImages,
            diagnosticSink: { diagnostic in
                NucleusLogger(subsystem: "linux-host").error(
                    "scene \(sceneID) UI service failure: \(diagnostic)")
            })
    }

    package func present(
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
                onClose: { [weak self] in self?.sceneDidClose($0) })
        } catch {
            throw .presentationFailed(
                "scene \(request.id.rawValue) has no Wayland window: \(error)")
        }
        controllers[request.id] = controller
        inputRouter.register(window: window, forSurface: controller.surfaceIdentity)
        // NucleusUI decides which cursor from the tracking areas under the
        // pointer; the seat asks the compositor for it.
        scene.onCursorChange = { [weak self] cursor in
            self?.seat?.setCursor(NucleusDesktopInputRouter.cursorShape(for: cursor))
        }
        controller.applySurfaceAssociation()
        scene.transition(to: .active)
    }

    /// Run the event loop on the main actor, which the main run loop keeps on
    /// the main thread, until the last window closes, the compositor
    /// disconnects, or the process receives SIGINT or SIGTERM, then exit with
    /// the loop's status. Does not return.
    package func run() {
        LinuxMainRunLoop.run {
            while await self.turn() {}
            self.detach()
            return self.exitStatus
        }
    }

    package func tearDownScenes() {
        running = false
        for controller in Array(controllers.values) { controller.close() }
        selection?.shutdown()
        selection = nil
    }

    // MARK: Event loop

    /// One pass of the event loop: wait for the display, the render wake, or
    /// a signal; dispatch what arrived; render the scenes that have work and
    /// are due. Returns false once the loop should stop.
    package func turn() async -> Bool {
        guard running else { return false }
        let client = desktop.wayland
        guard let preparation = client.prepareRead() else {
            stop(status: 1, "Wayland read preparation failed")
            return false
        }
        guard flushDisplay() else {
            preparation.read.cancel()
            return false
        }

        let now = NucleusWindowClientMonotonicClock.nowNanoseconds()
        var deadlines = NucleusWindowClientDeadlineSet()
        deadlines.add(relativeNanoseconds: inputRouter.nanosecondsUntilNextRepeat(nowNs: now))
        deadlines.add(
            relativeNanoseconds: selection?.nanosecondsUntilTransferDeadline(nowNanoseconds: now))
        var interests = [
            LinuxReactorInterest(
                token: Token.display.rawValue,
                fileDescriptor: client.fd,
                events: Int16(POLLIN) | (displayNeedsWrite ? Int16(POLLOUT) : 0),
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
            batch = try await desktop.reactor.wait(
                interests: interests,
                timeoutNanoseconds: deadlines.earliestNanoseconds)
        } catch {
            preparation.read.cancel()
            stop(status: 1, "event reactor failed: \(error)")
            return false
        }

        var displayEvents: Int16 = 0
        let eventTime = NucleusWindowClientMonotonicClock.nowNanoseconds()
        for event in batch.events {
            if event.token >> Self.tokenKindShift == Token.selectionTransfer.rawValue {
                selection?.processPollResult(
                    token: event.token & Self.tokenInstanceMask,
                    result: NucleusWindowClientPollResult(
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
                _ = nucleus_window_client_consume_exit_signal(exitSignalFileDescriptor)
                stop(status: 0, nil)
            case .selectionTransfer, nil:
                break
            }
        }
        let display = NucleusWindowClientPollResult(revents: displayEvents)
        let dispatched = preparation.read.complete(readable: display.isReadable)
        if dispatched < 0 || display.isTerminal {
            client.markCompositorDisconnected()
            stop(status: 1, "the Wayland compositor disconnected")
            return false
        }
        let afterDispatch = NucleusWindowClientMonotonicClock.nowNanoseconds()
        selection?.expireTransfers(nowNanoseconds: afterDispatch)
        if inputRouter.nanosecondsUntilNextRepeat(nowNs: afterDispatch) == 0 {
            inputRouter.advanceKeyRepeat(nowNs: afterDispatch)
        }
        renderFrameIfDue()
        if controllers.isEmpty { stop(status: 0, nil) }
        return running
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
        let due = controllers.values.filter { $0.needsFrame && $0.isDue }
        guard !due.isEmpty else { return }
        // Each scene runs its frame at its own window's target, where the
        // renderer also evaluates its layer animations. A scene without a
        // rendered surface yet presents as soon as it can.
        let now = NucleusWindowClientMonotonicClock.nowNanoseconds()
        for controller in due {
            controller.prepareFrame(target: controller.target ?? .immediate(now))
        }
        // Retained-layer animations and external frames awaiting release
        // belong to no one scene.
        if renderer.externalImages.awaitingRelease || desktop.retainedStore.hasActiveAnimations {
            requestRender()
        }
        let ticking = controllers.values.filter(\.needsFrame)
            .compactMap(\.presentedOutputID).map { Set([$0]) }
        renderer.renderDueSurfaces(ticking: ticking)
        if renderer.deviceLost {
            stop(status: 1, "the Vulkan device was lost")
        }
    }

    private func flushDisplay() -> Bool {
        let result = desktop.wayland.flush()
        switch NucleusWindowClientFlushDisposition.classify(result: result, error: errno) {
        case .flushed:
            displayNeedsWrite = false
            return true
        case .needsWrite:
            displayNeedsWrite = true
            return true
        case .disconnected:
            desktop.wayland.markCompositorDisconnected()
            stop(status: 1, "the Wayland compositor disconnected")
            return false
        }
    }

    private func stop(status: Int32, _ reason: String?) {
        if let reason { NucleusLogger(subsystem: "linux-host").error(reason) }
        if running { exitStatus = status }
        running = false
    }

    // MARK: Scenes

    func sceneDidClose(_ controller: LinuxSceneController) {
        inputRouter.unregister(surfaceID: controller.surfaceIdentity)
        if controllers[controller.request.id] === controller {
            controllers[controller.request.id] = nil
        }
    }

    // MARK: Seat

    /// Rebind what depends on a global the compositor replaced: the seat and
    /// everything scoped to it, or the data device the clipboard rides.
    private func waylandGlobalChanged(_ kind: NucleusDesktopCapabilityKind) {
        switch kind {
        case .seat:
            let replacement = NucleusDesktopSeat(client: desktop.wayland)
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
            NucleusDesktopSelectionAdapter(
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
    }
}
#endif
