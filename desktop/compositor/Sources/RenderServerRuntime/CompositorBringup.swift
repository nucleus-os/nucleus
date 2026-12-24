import Glibc
internal import AppHostBundle
import CompositorPolicy
internal import CompositorRenderRuntime
import CompositorRenderSession
internal import CompositorRendererLinux
internal import CompositorServer  // private framework implementation
import CompositorServerTypes
internal import CompositorWaylandRuntime
internal import CompositorWindowScene
internal import NucleusConfig
import NucleusDiagnostics
import RenderHost
import Renderer
internal import NucleusSessionProtocol

// Compositor bring-up + teardown, Swift-owned.
// `runNucleusCompositor` calls `bringUp` on the main actor, awaits the reactor loop,
// then calls `teardown`. Every platform step is a direct Swift call into the owner
// module (the input/router/xwm hosts in CompositorWaylandRuntime, the render runtime +
// DRM session in CompositorRenderRuntime and DRM discovery in
// Renderer); the display model + router seed + first frame go through
// the runtime-owned desktop.server and frame-demand coordinator directly.

extension CompositorRuntime {
    /// Bring the compositor up. Discovers the display topology (Swift, over libdrm), opens
    /// the seat + the DRM primary nodes, brings up the render runtime, and starts the
    /// router/shell/input. Returns false on a fatal bring-up failure (the caller
    /// tears down + exits non-zero).
    func bringUp() async -> Bool {
        // ── Session configuration ─────────────────────────────────────────
        // The supervisor does not launch the render desktop.server until the
        // configuration service has resolved and delivered this projection.
        // Adopt it before opening the seat so XKB and libinput see the initial
        // policy rather than a temporary default.
        let sessionConfiguration = liveConfiguration

        // ── Display topology (Swift-owned, over libdrm and udev) ──────────
        // The session renders on every GPU that drives a connected display,
        // and each drives the display devices it renders for.
        let topology: DisplayTopology
        switch discoverDisplayTopology(
            seat: configuration.seat, displays: configuration.displayDevicePaths,
            render: configuration.renderDevicePath)
        {
        case .success(let resolved): topology = resolved
        case .failure(let error):
            NucleusLogger(subsystem: "compositor-runtime").error("cannot start: \(error)")
            return false
        }

        // ── libseat session + DRM primary node (Swift-owned) ──────────────
        guard
            desktop.wayland.openSeat(
                configuration.seat, configuration: sessionConfiguration.input,
                onLidChanged: { [weak self] in self?.lidChanged(closed: $0) })
        else {
            logRuntime("session: failed to open Swift-owned seat")
            return false
        }

        // Install the inverted session seams. The render service installs itself
        // only after successful GPU bring-up below. The DRM node opens and
        // closes through the seat, which the operations retain.
        desktop.server.sessionControl = self
        let wayland = desktop.wayland
        guard let seat = wayland.seatDeviceOperations else {
            logRuntime("session: the seat opened without device access")
            return false
        }
        unsafe drmSession.installDeviceSeat(
            open: { path in
                guard let path = unsafe path else { return -1 }
                return unsafe seat.open(path)
            },
            close: { seat.close($0) })

        desktop.server.policy = policyServices.policy
        installShellPolicyPublication()

        // ── Swift render runtime ──────────────────────────────────────────
        // A display device opens while a display is connected to it. One that
        // discovery could not read opens once the first reconcile reads it,
        // and one with no display opens once udev reports a display
        // connecting.
        let openNode: @MainActor (String) -> Int32 = { [drmSession] path in
            path.withCString { unsafe drmSession.open(path: $0) }
        }
        var gpus: [DisplayGPU] = []
        var closed: [ClosedDisplay] = []
        for gpu in topology.gpus {
            var displays: [DisplayNode] = []
            for device in gpu.devices {
                guard !(device.displays ?? []).isEmpty else { continue }
                let primaryFd = openNode(device.primaryPath)
                guard primaryFd >= 0 else {
                    logRuntime(
                        "session: failed to open DRM primary node \(device.primaryPath) "
                            + "through the seat")
                    for display in gpus.flatMap(\.displays) + displays {
                        drmSession.close(display.fileDescriptor)
                    }
                    return false
                }
                displays.append(DisplayNode(path: device.primaryPath, fileDescriptor: primaryFd))
            }
            gpus.append(DisplayGPU(renderPath: gpu.renderPath, displays: displays))
        }
        let opened = Set(gpus.flatMap(\.displays).map(\.path))
        for device in topology.devices where !opened.contains(device.primaryPath) {
            closed.append(
                ClosedDisplay(
                    path: device.primaryPath, renderPath: device.renderPath,
                    mayShowDisplays: device.displays == nil))
        }
        let seatDisplays = SeatDisplays(
            name: configuration.seat, closed: closed,
            takesArrivals: configuration.displayDevicePaths.isEmpty,
            copyingGPU: topology.copyingGPU, open: openNode)
        // The presenter adopts the primary nodes at once, and the seat closes
        // each after the last object using it is released. The seat takes
        // calls on the main actor alone, so the last release has to happen
        // there.
        do {
            try await desktop.backend.bringUp(
                gpus: gpus,
                seat: seatDisplays,
                closeDisplay: { [drmSession] fd in
                    MainActor.assumeIsolated { drmSession.close(fd) }
                },
                enableValidation: configuration.enableVulkanValidation,
                resourceHost: desktop.resourceHost,
                asyncRenderWakeSink: renderWake)
        } catch {
            logRuntime("render runtime: bring-up failed: \(error)")
            return false
        }
        // XDG_RUNTIME_DIR (set by the isolated session) is required for the router's
        // wl_display_add_socket_auto.
        let hasRuntimeDirectory = unsafe getenv("XDG_RUNTIME_DIR") != nil
        guard hasRuntimeDirectory else {
            logRuntime("XDG_RUNTIME_DIR is required for the Wayland listen socket")
            return false
        }

        // ── Wayland router: the sole live transport ───────────────────────
        // The router is active before the first reconcile, so the outputs
        // attach under their configuration and are advertised as they attach.
        // The lock a dead compositor left comes before any of them shows a
        // frame or anything routes input.
        if reportedSessionLock { desktop.wayland.lockSession() }
        guard await desktop.activate(configuredOutputs: sessionConfiguration.outputs) else {
            logRuntime("render runtime: initial output topology discovery failed")
            return false
        }
        guard !desktop.server.layout.displays.isEmpty else {
            logRuntime("render runtime: no physical DRM outputs attached")
            return false
        }
        logRuntime(
            "render runtime: Swift render path active for "
                + "\(desktop.server.layout.displays.count) output(s)")
        desktop.wayland.publishKeymap()

        // Build and serve the initial libinput inventory before publishing the
        // Wayland socket. Otherwise an autostart client can bind wl_seat while it
        // still advertises zero capabilities and trigger missing_capability before
        // the first reactor turn processes DEVICE_ADDED. Nothing reads the
        // devices again meanwhile, so the turns end.
        guard desktop.wayland.startLibinput() else {
            logRuntime("session: failed to start Swift-owned libinput")
            return false
        }
        desktop.wayland.readInput()
        while desktop.wayland.serveInput() {}

        guard desktop.wayland.addSocket() else {
            logRuntime("router add_socket failed; no Wayland socket available")
            return false
        }
        logRuntime("Swift Wayland server listening")
        policyServices.adoptConfiguration(
            binds: sessionConfiguration.binds,
            epoch: configurationEpoch,
            generation: configurationGeneration)

        publishControlReadiness()

        // ── XWayland (lazy spawn) ─────────────────────────────────────────
        if let xwaylandExecutablePath =
            configuration.xwaylandExecutablePath
        {
            let traceEnabled: Bool
            if let traceValue = unsafe getenv("NUCLEUS_XWAYLAND_TRACE") {
                traceEnabled = unsafe String(cString: traceValue) == "1"
            } else {
                traceEnabled = false
            }
            if !desktop.wayland.bringUpXwayland(
                executablePath: xwaylandExecutablePath,
                traceEnabled: traceEnabled)
            {
                logRuntime(
                    "[xwayland] init failed — continuing without X11 support")
            }
        } else {
            logRuntime("[xwayland] no Xwayland executable configured: no X11 support")
        }

        // ── Hardware cursor + first frame ─────────────────────────────────
        policyServices.cursorTheme.applyDefault()
        desktop.frameDemand.requestFrame(reason: .outputChange)
        return true
    }

    /// End the session's protocol relationships, in order: stop accepting
    /// clients and revoke the shell's session, disconnect every client, end
    /// Xwayland, tell every pending presentation callback it was cancelled,
    /// and end the renderer and the displays. The loop disabled the outputs
    /// before returning, or a failed bring-up never presented. Every thread
    /// lets go of the DRM devices first, so the seat closes each on the main
    /// actor with its last user. Releasing the runtime then frees everything
    /// else. An abandoned owner is not ended: its process ends without it.
    /// Returns whether every thread ended.
    func teardown() async -> Bool {
        logRuntime("shutdown: stop accepting clients")
        stopReactor()
        revokeShellSession()
        logRuntime("shutdown: Wayland peak charges: \(desktop.wayland.peakCharges)")
        logRuntime("shutdown: Wayland clients")
        desktop.wayland.disconnectClients()
        logRuntime("shutdown: Xwayland")
        desktop.wayland.shutdownXwayland()
        logRuntime("shutdown: pending presentations")
        desktop.hostBundle.invalidate()
        if shutdownDisposition == .drmDeviceCloseRequired {
            // Releasing removes the framebuffers the kernel still scans out,
            // and closing the primary nodes ends the rest.
            logRuntime("shutdown: outputs still enabled; releasing the devices ends them")
        }
        if let abandonedOwner {
            logRuntime(
                "shutdown: the \(abandonedOwner.rawValue) does not answer; "
                    + "the process ends without ending it")
            return false
        }
        logRuntime("shutdown: renderer and display")
        guard await endBackend() else {
            logRuntime(
                "shutdown: the renderer or the display does not answer; "
                    + "the process ends without ending it")
            return false
        }
        logRuntime("shutdown: complete")
        return true
    }

    /// End the renderer and the displays, or return false once they took so
    /// long that a driver must hold one of their threads. The loop that
    /// watches the owners no longer runs, and the supervisor waits only a few
    /// seconds for a compositor whose shell has gone.
    private func endBackend() async -> Bool {
        let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
        let backend = desktop.backend
        Task {
            await backend.end()
            answer.yield(true)
        }
        let limit = Task {
            try? await Task.sleep(for: .seconds(2))
            answer.yield(false)
        }
        defer { limit.cancel() }
        for await ended in answers { return ended }
        return false
    }
}
