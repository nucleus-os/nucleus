// The Wayland application host. It owns the process's event loop, one
// Wayland connection, one Vulkan renderer and retained tree shared by every
// scene, the text system, and one xdg-shell toplevel per scene.
//
// The loop is the shell's: it waits on the Wayland display, the render wake,
// and process-exit signals through the io_uring reactor, dispatches what
// arrived, and renders the scenes that have work and whose window's frame
// clock is due. A window's clock is its `wl_surface.frame` callbacks, so a
// window renders at most once per presentation the compositor makes of it,
// and not at all while the compositor shows it nowhere. A frame samples its
// scenes' animations at the predicted presentation time, publishes them, and
// lets the renderer present each due window's swapchain.

#if os(Linux)
import Foundation
import Glibc
package import NucleusApp
import NucleusAppHostProtocols
import NucleusDiagnostics
package import NucleusLayers
import NucleusLinuxReactor
import NucleusRenderHost
import NucleusRenderModel
package import NucleusUI
internal import NucleusWindowClientContracts
package import NucleusWindowClientHost
import NucleusWindowClientProcessC
import NucleusWindowClientRender
import NucleusWindowClientRuntime
import NucleusWindowClientWayland

@MainActor
package final class NucleusLinuxHost: PlatformAppHost {
    package let desktop: NucleusDesktopHost
    private let renderWake: NucleusDesktopRenderWakeSink
    private let exitSignalFileDescriptor: Int32
    private let applicationID: String
    private var controllers: [SceneID: LinuxSceneController] = [:]
    private var displayNeedsWrite = false
    private var running = true
    private var exitStatus: Int32 = 0
    private var isShutDown = false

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
            desktop.renderer.shutdown()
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
            pasteboard: Pasteboard(adapter: UnavailablePasteboardAdapter()),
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
        guard !isShutDown else {
            throw .presentationFailed("the application has terminated")
        }
        guard let window = scene.windows.first else {
            throw .presentationFailed("scene \(request.id.rawValue) has no window")
        }
        let controller: LinuxSceneController
        do {
            controller = try LinuxSceneController(
                host: self,
                request: request,
                scene: scene,
                window: window,
                applicationID: applicationID)
        } catch {
            throw .presentationFailed(
                "scene \(request.id.rawValue) has no Wayland window: \(error)")
        }
        controllers[request.id] = controller
        scene.transition(to: .active)
    }

    /// Run the event loop on the main actor, which the main run loop keeps on
    /// the main thread, until the last window closes, the compositor
    /// disconnects, or the process receives SIGINT or SIGTERM, then exit with
    /// the loop's status. Does not return.
    package func run() {
        LinuxMainRunLoop.run {
            while await self.turn() {}
            self.shutdown()
            return self.exitStatus
        }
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
        if preparation.dispatchedEventCount > 0 { requestRender() }
        guard flushDisplay() else {
            preparation.read.cancel()
            return false
        }

        let interests = [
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

        let batch: LinuxReactorBatch
        do {
            batch = try await desktop.reactor.wait(
                interests: interests,
                timeoutNanoseconds: nil)
        } catch {
            preparation.read.cancel()
            stop(status: 1, "event reactor failed: \(error)")
            return false
        }

        var displayEvents: Int16 = 0
        for event in batch.events {
            switch Token(rawValue: event.token) {
            case .display:
                displayEvents |= event.failureCode == nil ? event.returnedEvents : Int16(POLLERR)
            case .renderWake:
                if renderWake.drain() { requestRender() }
            case .exitSignal:
                _ = nucleus_window_client_consume_exit_signal(exitSignalFileDescriptor)
                stop(status: 0, nil)
            case nil:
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
        if dispatched > 0 { requestRender() }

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
        let due = controllers.values.filter { $0.needsFrame && $0.isDue(renderer) }
        guard !due.isEmpty else { return }
        // Each scene's per-frame work samples the earliest due target; the
        // renderer evaluates layer animations per surface at its own. A scene
        // without a swapchain yet presents as soon as it can.
        let now = NucleusWindowClientMonotonicClock.nowNanoseconds()
        let target =
            due.map { $0.target(renderer) ?? .immediate(now) }
            .min { $0.presentationNanoseconds < $1.presentationNanoseconds } ?? .immediate(now)
        for controller in due {
            controller.prepareFrame(target: target)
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
        if controllers[controller.request.id] === controller {
            controllers[controller.request.id] = nil
        }
    }

    /// Close every scene and release the GPU in order: windows close, their
    /// swapchains go, then render resources and the device. Idempotent.
    package func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        for controller in Array(controllers.values) { controller.close() }
        desktop.renderer.shutdown()
        desktop.applicationHost.invalidate()
        renderWake.shutdown()
        _ = desktop.wayland.flush()
    }

    /// The xdg-shell application ID: the executable's name, which is the
    /// name its desktop entry carries.
    private static func defaultApplicationID() -> String {
        ProcessInfo.processInfo.processName
    }

    private enum Token: UInt64 {
        case display = 1
        case renderWake = 2
        case exitSignal = 3
    }
}
#endif
