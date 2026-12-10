import Glibc
internal import NucleusAppHostBundle
import NucleusCompositorPolicy
internal import NucleusCompositorRenderRuntime
import NucleusCompositorRenderSession
internal import NucleusCompositorRendererLinux
internal import NucleusCompositorServer  // private framework implementation
import NucleusCompositorServerTypes
internal import NucleusCompositorWaylandRuntime
internal import NucleusCompositorWindowScene
internal import NucleusConfig
import NucleusRenderHost
import NucleusRenderer
internal import NucleusSessionProtocol

// Compositor bring-up + teardown, Swift-owned.
// `runNucleusCompositor` calls `bringUp` on the main actor, awaits the reactor loop,
// then calls `teardown`. Every platform step is a direct Swift call into the owner
// module (the input/router/xwm hosts in NucleusCompositorWaylandRuntime, the render runtime +
// DRM session in NucleusCompositorRenderRuntime and DRM discovery in
// NucleusRenderer); the display model + router seed + first frame go through
// the runtime-owned desktop.server and frame-demand coordinator directly.

extension CompositorRuntime {
    /// Bring the compositor up. Discovers the DRM device (Swift, over libdrm), opens
    /// the seat + DRM primary node, brings up the render runtime, and starts the
    /// router/shell/input. Returns false on a fatal bring-up failure (the caller
    /// tears down + exits non-zero).
    func bringUp() -> Bool {
        // ── Session configuration ─────────────────────────────────────────
        // The supervisor does not launch the render desktop.server until the
        // configuration service has resolved and delivered this projection.
        // Adopt it before opening the seat so XKB and libinput see the initial
        // policy rather than a temporary default.
        let sessionConfiguration = liveConfiguration

        // ── DRM device discovery (Swift-owned, over libdrm) ───────────────
        guard
            let drmDevice = discoverDrmDevice(
                preferredRenderPath: configuration.drmDevicePath)
        else {
            logRuntime("DRM device discovery failed")
            return false
        }

        // ── libseat session + DRM primary node (Swift-owned) ──────────────
        guard
            desktop.wayland.openSeat(
                configuration: sessionConfiguration.input)
        else {
            logRuntime("session: failed to open Swift-owned seat")
            return false
        }

        // Install the inverted session seams. The render service installs itself
        // only after successful GPU bring-up below.
        desktop.server.sessionControl = self
        let wayland = desktop.wayland
        unsafe drmSession.installDeviceSeat(
            open: { [weak wayland] in
                unsafe wayland?.openDevice($0) ?? -1
            },
            close: { [weak wayland] in wayland?.closeDevice($0) })

        let primaryFd = drmDevice.primaryPath.withCString {
            unsafe drmSession.open(path: $0)
        }
        guard primaryFd >= 0 else {
            logRuntime("session: failed to open DRM primary node through the seat")
            return false
        }

        desktop.server.policy = policyServices.policy
        installShellPolicyPublication()

        // ── Swift render runtime ──────────────────────────────────────────
        var renderNodeStat = stat()
        let renderMainDevice = drmDevice.renderPath.withCString {
            unsafe stat($0, &renderNodeStat) == 0
                ? UInt64(renderNodeStat.st_rdev)
                : 0
        }
        guard renderMainDevice != 0 else {
            logRuntime("render runtime: failed to stat selected render node")
            return false
        }
        guard
            desktop.backend.bringUp(
                drmDeviceFd: primaryFd,
                dmabufMainDevice: renderMainDevice,
                enableValidation: configuration.enableVulkanValidation,
                store: desktop.store,
                resourceHost: desktop.resourceHost,
                asyncRenderWakeSink: renderWake)
        else {
            logRuntime("render runtime: Swift bring-up failed")
            return false
        }
        desktop.backend.installSurfaceRetirement { [weak wayland] in
            wayland?.noteSurfaceBufferRetired($0)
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
        guard desktop.activate(configuredOutputs: sessionConfiguration.outputs) else {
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

        // Build and drain the initial libinput inventory before publishing the
        // Wayland socket. Otherwise an autostart client can bind wl_seat while it
        // still advertises zero capabilities and trigger missing_capability before
        // the first reactor turn processes DEVICE_ADDED.
        guard desktop.wayland.startLibinput() else {
            logRuntime("session: failed to start Swift-owned libinput")
            return false
        }
        desktop.wayland.drainLibinput()

        guard desktop.wayland.addSocket() else {
            logRuntime("router add_socket failed; no Wayland socket available")
            return false
        }
        logRuntime("Wayland compositor listening on the libwayland router")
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
            logRuntime("[xwayland] init failed — continuing without X11 support")
        }

        // ── Hardware cursor + first frame ─────────────────────────────────
        policyServices.cursorTheme.applyDefault()
        desktop.frameDemand.requestFrame(reason: .outputChange)
        return true
    }

    /// Tear down in reverse acquisition order. Wayland clients end first, while
    /// the router graph and scene their resources reach are live; retained
    /// Wayland scene resources then retire while their renderer owner is
    /// live; GPU/scanout state then
    /// drops before the borrowed DRM master fd, followed by Xwayland, app hosts,
    /// and seat/libinput.
    func teardown() async {
        await stopReactor()
        revokeShellSession()
        logRuntime("shutdown: Wayland clients")
        desktop.wayland.disconnectClients()
        logRuntime("shutdown: Wayland scene")
        desktop.wayland.prepareShutdown()
        switch shutdownDisposition {
        case .outputsDisabled:
            logRuntime("shutdown: render runtime")
            desktop.backend.shutdown()
            logRuntime("shutdown: DRM session")
            drmSession.close()
        case .drmDeviceCloseRequired:
            // Closing the primary device is the terminal kernel lifetime barrier
            // when an atomic disable failed or exceeded its bounded grace period.
            // Only then release framebuffer/GBM/Vulkan owners.
            logRuntime("shutdown: revoking DRM session")
            desktop.backend.revokeDrmDevice()
            drmSession.close()
            logRuntime("shutdown: render runtime after DRM device loss")
            desktop.backend.shutdownAfterDrmDeviceLoss()
        }
        logRuntime("shutdown: Xwayland")
        desktop.wayland.shutdownXwayland()
        logRuntime("shutdown: app hosts")
        desktop.hostBundle.invalidate()
        logRuntime("shutdown: input seat")
        desktop.wayland.shutdownInput()
        logRuntime("shutdown: complete")
    }
}
