// The public control surface of the compositor's Wayland-runtime module: the narrow set of verbs the
// composition root (the exe's CompositorRuntime / CompositorBringup) drives to bring the router live,
// pump it, author scene frames, and report presentation. These are ordinary Swift calls, NOT C-ABI
// entry points — the genuine process entry is a type-checked `@c` implementation
// in the executable. The router
// graph (RouterHost, NucleusWaylandRouter, the protocol impls) stays internal to this module; this
// facade is the only way in, so the exe never touches the runtime's internals. Every entry runs on
// the compositor's main actor (the loop drives them on that thread) and crosses only Sendable values.

import Glibc
package import NucleusCompositorServer
package import NucleusCompositorWindowManager
package import NucleusCompositorWindowScene
import NucleusLinuxPrimitives
import WaylandServer
import WaylandProtocolTypes
import WaylandServerC

package struct WaylandRuntimeDiagnostics: Sendable, Equatable {
    package var traceProtocolEffects: Bool

    package init(traceProtocolEffects: Bool = false) {
        self.traceProtocolEffects = traceProtocolEffects
    }
}

@MainActor
package final class WaylandRuntime {
    let host: RouterHost

    package init(
        server: NucleusCompositorServer,
        windowManager: WindowManager,
        diagnostics: WaylandRuntimeDiagnostics = WaylandRuntimeDiagnostics()
    ) {
        self.host = RouterHost(
            server: server,
            windowManager: windowManager,
            diagnostics: diagnostics)
    }

    // MARK: - Router lifecycle

    /// Construct the router graph. Idempotent.
    package func activateRouter(author: WindowSceneAuthor) {
        guard host.runtime == nil,
            let runtime = WaylandRouterRuntime(author: author, host: host)
        else { return }
        host.install(runtime)
        runtime.idle.noteUserInput(atMs: monotonicNowNs() / 1_000_000)
    }

    /// The router graph `activateRouter(author:)` constructed, or nil before it
    /// ran or when construction failed.
    package var routerRuntime: WaylandRouterRuntime? { host.runtime }

    /// Destroy every connected Wayland client. Their resources' destroy
    /// handlers reach the whole router graph, so clients end while it is
    /// alive: in the compositor's ordered teardown, and at the latest when
    /// this runtime, the graph's sole owner, is released. Idempotent.
    package func disconnectClients() {
        host.disconnectClients()
    }

    isolated deinit {
        host.disconnectClients()
    }

    /// Retire scene-owned transition resources before the render service tears
    /// down. Idempotent and safe when router bring-up never completed.
    package func prepareShutdown() {
        host.feeder?.shutdown()
    }

    /// Add a live wl_output global from a DRM output snapshot. `name`/`description` are NUL-terminated
    /// UTF-8 (or null for the defaults).
    package func addOutput(
        _ outputId: UInt64, _ x: Int32, _ y: Int32,
        _ physicalWidthMm: Int32, _ physicalHeightMm: Int32,
        _ pixelWidth: Int32, _ pixelHeight: Int32, _ refreshMhz: Int32, _ scale: Int32,
        _ logicalWidth: Int32, _ logicalHeight: Int32, _ fractionalScale: Double,
        _ name: UnsafePointer<CChar>?, _ description: UnsafePointer<CChar>?,
        adaptiveSyncEnabled: Bool = false
    ) {
        let nm = unsafe name.map { unsafe String(cString: $0) } ?? "Nucleus"
        let desc =
            unsafe description.map {
                unsafe String(cString: $0)
            } ?? nm
        guard let runtime = host.runtime else { return }
        runtime.applyOutput(
            OutputInfo(
                outputId: outputId, x: x, y: y,
                physicalWidthMm: physicalWidthMm, physicalHeightMm: physicalHeightMm,
                pixelWidth: pixelWidth, pixelHeight: pixelHeight, refreshMhz: refreshMhz,
                scale: scale,
                name: nm, description: desc,
                logicalWidth: logicalWidth, logicalHeight: logicalHeight,
                fractionalScale: fractionalScale,
                adaptiveSyncEnabled: adaptiveSyncEnabled))
    }

    /// Withdraw an output global after emitting surface leaves and cleaning up
    /// output-bound protocol state.
    package func removeOutput(_ outputID: UInt64) {
        host.runtime?.removeOutput(outputID)
    }

    /// Emit output-bound teardown while the output remains available to window
    /// migration policy.
    @discardableResult
    package func prepareOutputRemoval(
        _ outputID: UInt64
    ) -> Bool {
        host.runtime?.prepareOutputRemoval(
            outputID) ?? false
    }

    /// Withdraw the prepared output global after window/focus migration.
    package func finishOutputRemoval(
        _ outputID: UInt64
    ) {
        host.runtime?.finishOutputRemoval(
            outputID)
    }

    /// Add the listen socket and export WAYLAND_DISPLAY/XDG_SESSION_TYPE. Returns true on success.
    /// (Xwayland's parent socket fd is adopted directly through `router.display.createClient(fd:)`.)
    package func addSocket() -> Bool {
        guard let runtime = host.runtime else { return false }
        let name: String
        if let configured = unsafe getenv("WAYLAND_DISPLAY"),
            unsafe configured.pointee != 0
        {
            name = unsafe String(cString: configured)
            guard runtime.router.display.addSocket(named: name) else {
                return false
            }
        } else {
            guard let automatic = runtime.router.display.addSocketAuto() else {
                return false
            }
            name = automatic
        }
        unsafe setenv("WAYLAND_DISPLAY", name, 1)
        unsafe setenv("XDG_SESSION_TYPE", "wayland", 1)
        return true
    }

    // MARK: - Event loop

    /// The router's aggregate event-loop epoll fd, for the reactor's one multishot poll registration
    /// (the `wayland_loop` token). -1 before the router exists.
    package func eventLoopFd() -> Int32 {
        host.router?.eventLoopFd ?? -1
    }

    /// The router's aggregate `wl_event_loop` epoll fd became readable: dispatch queued client requests
    /// into the Swift protocol impls, project window-model changes to the external-shell observers, and
    /// flush the resulting events back.
    package func dispatch() {
        guard let router = host.router else { return }
        router.dispatch()
        host.server.drainChanges()
        router.flushClients()
    }

    package func flushClients() {
        host.router?.flushClients()
    }

    /// Adopt the supervisor-issued Wayland endpoint for the current shell
    /// generation. Synthetic-input globals are visible only on this exact
    /// managed client connection.
    package func installTrustedSyntheticInputClient(
        fileDescriptor: Int32
    ) -> Bool {
        host.installTrustedSyntheticInputClient(
            fileDescriptor: fileDescriptor)
    }

    package func revokeTrustedSyntheticInputClient() {
        host.revokeTrustedSyntheticInputClient()
    }

    /// Run a deferred keybind action that arrived from outside the input path.
    ///
    /// The control socket routes through here rather than duplicating the
    /// executor, so a command and a chord perform the same work — including
    /// the parts that depend on keyboard focus, which is why this cannot be a
    /// pure function over the action alone.
    /// Install the owner that applies display configurations arriving over
    /// wlr-output-management.
    package func installOutputManagementDelegate(
        _ delegate: any OutputManagementDelegate
    ) {
        host.runtime?.outputManagement.delegate = delegate
    }

    /// Re-advertise every head. Called when output topology or geometry
    /// changes, which is also what invalidates outstanding configurations.
    package func outputManagementOutputsChanged() {
        host.runtime?.outputManagement.outputsChanged()
    }

    /// Listening sockets committed by sandbox managers. Each is registered as
    /// its own reactor interest so a confined application's first connection is
    /// accepted on arrival rather than on the next unrelated wake.
    package var securityContextListenerFileDescriptors: [Int32] {
        host.runtime?.securityContext.listeners.map(\.listenFD) ?? []
    }

    /// Accept every queued connection on every committed listener, tagging each
    /// new client with the identity of the socket it arrived on.
    @discardableResult
    package func acceptSecurityContextClients() -> Bool {
        host.runtime?.securityContext.acceptPendingClients() ?? false
    }

    package func executeDeferredAction(
        kind: UInt8,
        configurationIndex: UInt32 = .max,
        value: UInt32
    ) {
        host.inputHost?.dispatch.executeDeferredAction(
            action: kind,
            configurationIndex: configurationIndex,
            value: value)
    }

    /// The next protocol idle deadline in the monotonic clock domain. A nil
    /// deadline contributes no wakeup to the compositor loop.
    package func nextIdleDeadlineNs() -> UInt64? {
        guard let milliseconds = host.runtime?.idle.nextDeadlineMs
        else { return nil }
        let result = milliseconds.multipliedReportingOverflow(by: 1_000_000)
        return result.overflow ? UInt64.max : result.partialValue
    }

    package func idleTick(nowNs: UInt64) {
        host.runtime?.idle.idleTick(nowMs: nowNs / 1_000_000)
    }

    package func noteUserInput(nowNs: UInt64) {
        host.runtime?.idle.noteUserInput(
            atMs: nowNs / 1_000_000)
    }

    private func monotonicNowNs() -> UInt64 {
        LinuxMonotonicClock.nowNanoseconds()
    }

    // MARK: - Per-frame authoring + presentation

    /// One presentation frame for `outputId` (predicted to present at `predictedPresentNs`): advance +
    /// author each scene-visible window's eased tiling layout, model z-stack, output membership, and
    /// session-lock blank into the retained tree, ahead of the render pass. Returns whether any tile
    /// animation is still in flight, so the loop keeps requesting frames. No-op (false) until the
    /// feeder is constructed at router activation.
    package func authorSceneFrame(outputId: UInt64, predictedPresentNs: UInt64) -> Bool {
        host.feeder?.authorFrame(
            outputID: outputId, predictedPresentNs: predictedPresentNs) ?? false
    }

    /// An atomic KMS commit was accepted. Freeze the exact surface commits sampled
    /// by this output frame, and the surfaces it shows, before mutable scene
    /// state can advance.
    package func noteSubmitted(
        outputID: UInt64,
        outputGeneration: UInt64,
        submissionID: UInt64,
        targetPresentationNs: UInt64,
        sampledIOSurfaceIDs: [UInt64],
        directScanout: Bool
    ) {
        host.runtime?.compositor.submitFrame(
            outputID: outputID,
            outputGeneration: outputGeneration,
            submissionID: submissionID,
            targetPresentationNs: targetPresentationNs,
            sampledIOSurfaceIDs: sampledIOSurfaceIDs,
            shownRootSurfaceIDs: host.feeder?.shownRootSurfaceIDs(outputID: outputID) ?? [],
            zeroCopy: directScanout)
        host.runtime?.screencopy.outputSubmitted(
            outputID)
    }

    /// Complete the immutable record matching this binding generation and
    /// submission. A stale flip has no record and therefore completes nothing.
    package func notePresented(
        _ outputId: UInt64,
        _ outputGeneration: UInt64,
        _ submissionID: UInt64,
        _ presentationNs: UInt64,
        _ refreshNs: UInt32,
        _ sequence: UInt64,
        variableRefresh: Bool
    ) {
        // The kernel timestamps each flip at its vblank. Under variable
        // refresh the reported refresh is the panel's fastest, and the frame
        // showed as soon as it was ready after it.
        var flags: WpPresentationFeedbackKind = [.vsync, .hwClock, .hwCompletion]
        flags.insert(variableRefresh ? .variableRate : .fixedRate)
        host.feeder?.outputPresented(outputId)
        host.runtime?.compositor.presentSubmittedFrame(
            outputID: outputId,
            outputGeneration: outputGeneration,
            submissionID: submissionID,
            timestampNs: presentationNs,
            refreshNs: refreshNs,
            sequence: sequence,
            flags: flags.rawValue)
    }

    package func discardSubmitted(
        outputID: UInt64,
        outputGeneration: UInt64,
        submissionID: UInt64
    ) {
        host.runtime?.compositor.discardSubmittedFrames(
            outputID: outputID,
            outputGeneration: outputGeneration,
            submissionID: submissionID)
    }

    /// A renderer-imported client generation is no longer referenced by Vulkan or
    /// KMS. Complete the corresponding wl_buffer and wl_surface.get_release events.
    package func noteSurfaceBufferRetired(_ iosurfaceID: UInt32) {
        host.runtime?.compositor.retireBuffer(iosurfaceID: iosurfaceID)
    }

    // MARK: - Session lock (the security gate)

    /// A page flip completed on `outputId`: advance the session-lock present ack. Once every awaited
    /// output has presented a frame authored *after* the lock began (the begin-time present-id
    /// threshold), the gate emits `locked` — the security invariant confirmed by a real present, not
    /// asserted at author time. No-op unless a lock is active. Called after the DisplayLink ack.
    package func noteSessionLockPresented(_ outputId: UInt64) {
        host.sessionLockGate.noteOutputPresented(outputID: outputId)
    }

    /// The session-lock composition the render core enforces this frame: per output, the layer-context
    /// ids of the mapped ext-session-lock surfaces to composite over the opaque ground. `nil` when no
    /// lock is active (the render core composes normally); a locked output with no lock surface yet
    /// maps to an empty set (fully blank). Recomputed each frame from the authoritative window model.
    package func sessionLockComposition() -> [UInt64: Set<UInt32>]? {
        guard host.sessionLockGate.isActive(), let feeder = host.feeder else { return nil }
        var perOutput: [UInt64: Set<UInt32>] = [:]
        for display in host.server.layout.displays {
            perOutput[display.id] = feeder.lockSurfaceContexts(outputID: display.id)
        }
        return perOutput
    }
}
