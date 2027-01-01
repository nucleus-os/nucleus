// Drives the authoritative Swift window model from the Wayland router's shell /
// scene / decoration / activation / foreign delegates. This is the protocol→model
// adapter wired to every shell global by the live router host.
//
// It owns the toplevel→WindowID identity table and turns xdg-shell events into
// BitmeadowCompositorServer / WindowManager operations, reusing the live ConfigurePolicy serial
// machine end to end:
//   configure(initial:false) → WindowManager.planConfigure  (size + states)
//   toplevelConfigureSent     → WindowManager.recordConfigureSent (queue the serial)
//   toplevelDidCommit         → Window.consumeAckedConfigure   (latch the ack)
// The configure-serial handshake is split across configure()/configureSent because
// the router mints and sends the serial between those two calls.
//
// Generated request dispatch enters MainActor before reaching the xdg-shell object
// graph. This driver therefore receives typed protocol objects directly and uses a
// nominal XdgToplevelID only for persistent model correlation.

import Glibc
internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowManager
import BitmeadowDiagnostics
internal import Layers
import RenderModel
import WaylandProtocolTypes
import WaylandServer

struct XdgCommittedContentSize: Equatable {
    var width: UInt32
    var height: UInt32
}

func xdgCommittedContentSize(
    windowGeometry: WlRect?,
    surfaceLogicalWidth: Double,
    surfaceLogicalHeight: Double
) -> XdgCommittedContentSize {
    func positiveExtent(_ value: Double) -> UInt32 {
        guard value.isFinite else { return 1 }
        return UInt32(clamping: Int(max(1, value.rounded(.up))))
    }

    return XdgCommittedContentSize(
        width: windowGeometry.map { UInt32(max(1, $0.width)) }
            ?? positiveExtent(surfaceLogicalWidth),
        height: windowGeometry.map { UInt32(max(1, $0.height)) }
            ?? positiveExtent(surfaceLogicalHeight))
}

@MainActor
final class RouterWindowDriver {
    private let model: RouterModel
    private var windowManager: WindowManager { model.windowManager }
    private var server: BitmeadowCompositorServer { model.server }
    private let seatDriver: RouterSeatDriver
    /// Re-resolves surfaces by nominal ID at the model/indexing boundary.
    private let compositor: WlCompositor
    /// Feeds the authoritative window model into the scene author (window map/unmap
    /// + per-commit content publish). Protocol-only fixtures pass nil, so their
    /// protocol→model assertions do not require a render scene.
    private let feeder: SceneFeeder?

    /// Per-toplevel record, keyed by nominal lifetime identity. `pendingPlan` is
    /// stashed between `configure(for:)` and the matching `toplevelConfigureSent`
    /// (the router mints the serial between them). All Sendable.
    private struct ToplevelEntry {
        let windowID: WindowID
        var pendingPlan: ConfigurePlan?
    }
    private var toplevelState: [XdgToplevelID: ToplevelEntry] = [:]

    /// The surface-import / scene-publish half (owned): the SurfaceSceneDelegate thunks
    /// forward to it, and it shares this driver's `compositor` + `feeder`. Keeping it a
    /// composed helper (rather than reassigning `compositor.sceneDelegate`) lets the
    /// coupled `surfaceDestroyed` (scene teardown + seat unmap) stay coherent here.
    let sceneDriver: RouterSurfaceSceneDriver
    /// Input routing, attached once input is configured: interactive moves,
    /// resizes, and window menus start there.
    weak var input: InputDispatch?
    /// The running Xwayland integration, attached once it is brought up.
    private weak var xwaylandHost: XwaylandHost?
    /// Sizes the windows that have no toplevel to configure.
    weak var xwaylandDriver: RouterXwaylandDriver?

    init(
        seatDriver: RouterSeatDriver,
        compositor: WlCompositor,
        feeder: SceneFeeder? = nil,
        model: RouterModel
    ) {
        self.model = model
        self.seatDriver = seatDriver
        self.compositor = compositor
        self.feeder = feeder
        self.sceneDriver = RouterSurfaceSceneDriver(
            compositor: compositor, feeder: feeder, seatDriver: seatDriver, model: model)
    }

    /// Scale Xwayland's outputs through the running integration, or stop with
    /// nil.
    func attach(xwayland: XwaylandHost?) {
        xwaylandHost = xwayland
        sceneDriver.xwaylandHost = xwayland
    }

    // MARK: - configure helpers

    /// Ensure a Window + XdgRole exist for the toplevel, creating them on first
    /// sight and seeding the surface link + server-side-decoration style.
    @discardableResult
    private func ensureWindow(for toplevel: XdgToplevel) -> WindowID? {
        if let entry = toplevelState[toplevel.id] { return entry.windowID }
        let surfaceID = toplevel.xdgSurface?.surface?.objectId ?? 0
        let wm = windowManager
        let windowID = wm.xdgCreated(xdgToplevelID: toplevel.id)
        if let window = wm.server.window(id: windowID) {
            window.surfaceObjectId = surfaceID
            // Managed xdg toplevels are server-side decorated (see Window.styleMask).
            window.styleMask = .titledResizable
        }
        toplevelState[toplevel.id] = ToplevelEntry(windowID: windowID)
        return windowID
    }

    private func windowID(forSurfaceId id: UInt32) -> WindowID? {
        guard id != 0 else { return nil }
        // Route through the O(1) surfaceObjectId index rather than an O(n) scan: this
        // resolves the surface's window on every commit/configure/parent path.
        return server.windows.window(bySurfaceObjectId: id)?.id
    }

    /// The tiled-edge states a server-side-decorated window carries so the client
    /// renders rectangular (no client-side rounding). Mirrors the legacy
    /// `rectangularStateMask`; empty for a borderless window.
    private func rectangularStateMask(_ window: Window) -> XdgStateMask {
        window.styleMask == .titledResizable
            ? [.tiledLeft, .tiledRight, .tiledTop, .tiledBottom] : []
    }

    /// Serialize an XdgStateMask into the wire xdg_toplevel.state values in canonical
    /// order (mirrors the legacy `stateBytes`): 1=maximized 2=fullscreen 3=resizing
    /// 4=activated 5..8=tiled left/right/top/bottom. Fullscreen suppresses the tiled
    /// and maximized states.
    private func wireStates(_ mask: XdgStateMask) -> [UInt32] {
        var states: [UInt32] = []
        if mask.contains(.activated) { states.append(4) }
        if mask.contains(.fullscreen) {
            states.append(2)
        } else {
            if mask.contains(.maximized) { states.append(1) }
            if mask.contains(.tiledLeft) { states.append(5) }
            if mask.contains(.tiledRight) { states.append(6) }
            if mask.contains(.tiledTop) { states.append(7) }
            if mask.contains(.tiledBottom) { states.append(8) }
        }
        if mask.contains(.resizing) { states.append(3) }
        return states
    }

    private func isFocused(_ windowID: WindowID) -> Bool {
        server.windows.focusedWindow?.id == windowID
    }

    func configure(
        for toplevel: XdgToplevel,
        initial: Bool
    ) -> XdgToplevelConfigure {
        let wm = windowManager
        guard let windowID = ensureWindow(for: toplevel),
            let window = wm.server.window(id: windowID)
        else { return XdgToplevelConfigure() }
        if initial, !window.requestedMaximized, !window.requestedFullscreen {
            // First configure: 0×0 (the client self-sizes) carrying the rectangular
            // states, and the bounds a self-sized window fits its output's work area
            // within. The empty pending configure is queued in toplevelConfigureSent.
            // A window its client asked to open maximized or fullscreen is
            // configured to that at once, and never shows at another size.
            let bounds = wm.contentBounds(windowID: windowID)
            return XdgToplevelConfigure(
                width: 0, height: 0, states: wireStates(rectangularStateMask(window)),
                boundsWidth: bounds?.width ?? 0, boundsHeight: bounds?.height ?? 0)
        }
        if let plan = toplevelState[toplevel.id]?.pendingPlan {
            let content = window.contentRect(
                forFrameRect: plan.targetRect, fullscreen: plan.activeFullscreen)
            var mask = plan.stateMask
            mask.formUnion(rectangularStateMask(window))
            return XdgToplevelConfigure(
                width: Int32(content.width), height: Int32(content.height), states: wireStates(mask)
            )
        }
        // A change of focus alone leaves the window where it is headed.
        let keepsMode =
            !window.requestedMaximized && !window.requestedFullscreen && !window.leavesSpecialMode
        let request = ConfigureRequest(
            windowID: windowID, reason: .stateChange,
            targetRect: keepsMode ? model.transactions.target(of: windowID) : nil,
            targetOutputID: nil,
            activated: isFocused(windowID), resizing: false, tileEdges: window.tileEdges)
        guard let plan = wm.planConfigure(request) else {
            return XdgToplevelConfigure(
                width: 0, height: 0, states: wireStates(rectangularStateMask(window)))
        }
        toplevelState[toplevel.id]?.pendingPlan = plan
        // The client owns only its content: configure to the content rect (the frame
        // minus the chrome insets of the state it configures); the compositor
        // draws the chrome band.
        let content = window.contentRect(
            forFrameRect: plan.targetRect, fullscreen: plan.activeFullscreen)
        var mask = plan.stateMask
        mask.formUnion(rectangularStateMask(window))
        return XdgToplevelConfigure(
            width: Int32(content.width), height: Int32(content.height), states: wireStates(mask))
    }

    func toplevelConfigureSent(
        _ toplevel: XdgToplevel,
        serial: XdgConfigureSerial,
        initial: Bool
    ) {
        let wm = windowManager
        guard let entry = toplevelState[toplevel.id],
            let window = wm.server.window(id: entry.windowID)
        else { return }
        if let plan = entry.pendingPlan {
            wm.recordConfigureSent(windowID: entry.windowID, serial: serial.rawValue, plan: plan)
            if window.mapped {
                recordTransaction(
                    window: window, target: plan.targetRect, animated: plan.animates,
                    wait: .configure(serial: serial.rawValue),
                    interactive: plan.stateMask.contains(.resizing))
            }
            toplevelState[toplevel.id]?.pendingPlan = nil
        } else if initial {
            window.protocolState.queueConfigure(
                WindowPendingConfigure(
                    serial: serial.rawValue, rect: WindowRect(), activeMaximized: false,
                    activeFullscreen: false, resizing: false, specialOutputID: nil))
        }
    }

    /// Record the window's move to `target` in the open layout transaction. A
    /// size change waits for the client's answer to `wait`, or its timeout,
    /// with a snapshot covering the content when it animates; a step of an
    /// interactive resize waits for the client with no timeout; a move is
    /// ready at once. A configure that leaves the frame as it is changes
    /// nothing.
    func recordTransaction(
        window: Window, target: WindowRect, animated: Bool,
        wait: WindowTransactions.Wait, interactive: Bool = false
    ) {
        let transactions = model.transactions
        guard target != window.frame || transactions.hasEntry(window.id) else { return }
        let frame = window.frame
        let resizes = target.width != frame.width || target.height != frame.height
        let nowNs = server.layout.now()
        let deadlineNs = interactive ? nil : nowNs + WindowTransactions.clientTimeoutNs
        if resizes, animated { feeder?.captureForResize(window) }
        var entry = WindowTransactions.Entry(
            windowID: window.id, target: target, animated: animated,
            wait: resizes ? wait : .none, deadlineNs: deadlineNs)
        entry.anchorsMaxX =
            target.x != frame.x
            && abs(target.x + target.width - frame.x - frame.width)
                <= XwaylandCoordinates.tolerance
        entry.anchorsMaxY =
            target.y != frame.y
            && abs(target.y + target.height - frame.y - frame.height)
                <= XwaylandCoordinates.tolerance
        transactions.add(entry)
        // The latch that applies the transaction comes at the next frame of
        // each output the window covers; a waiting one's timeout arms every
        // output from the transactions' state.
        for display in server.layout.displays
        where intersects(target, display.logicalRect)
            || intersects(frame, display.logicalRect)
        {
            display.requestRedraw(.surfaceDamage)
        }
    }

    private func intersects(_ rect: WindowRect, _ output: CompositorServer.LogicalRect) -> Bool {
        rect.x < output.x + output.width && rect.x + rect.width > output.x
            && rect.y < output.y + output.height && rect.y + rect.height > output.y
    }

    func toplevelDidCommit(
        _ toplevel: XdgToplevel,
        ackedSerial: XdgConfigureSerial,
        hasBuffer: Bool
    ) {
        let surface = toplevel.xdgSurface?.surface
        let surfaceID = surface?.objectId ?? 0
        let geometry = toplevel.windowGeometry
        let surfaceLogicalWidth = surface?.committedLogicalWidth ?? 0
        let surfaceLogicalHeight = surface?.committedLogicalHeight ?? 0
        let wm = windowManager
        guard let entry = toplevelState[toplevel.id],
            let window = wm.server.window(id: entry.windowID)
        else { return }
        guard hasBuffer else {
            window.protocolState = WindowProtocolState()
            if window.mapped {
                // The scene departed when the null buffer's commit imported;
                // without a departure it tears down here.
                window.mapped = false
                // Mapped again, it opens as its client asks then.
                window.requestedMaximized = false
                window.requestedFullscreen = false
                toplevelState[toplevel.id]?.pendingPlan = nil
                model.transactions.cancel(window.id)
                seatDriver.surfaceUnmapped(surfaceId: surfaceID)
                feeder?.windowUnmapped(surfaceID: surfaceID)
            }
            return
        }
        // Latch the states of the configure the client acked.
        let acceptedConfigure = window.consumeAckedConfigure(
            serial: ackedSerial.rawValue)
        // Visible content is the declared window geometry (a sub-rect of the buffer);
        // absent a geometry, the last committed logical size stands.
        let contentSize = xdgCommittedContentSize(
            windowGeometry: geometry,
            surfaceLogicalWidth: surfaceLogicalWidth,
            surfaceLogicalHeight: surfaceLogicalHeight)
        let contentW = contentSize.width
        let contentH = contentSize.height
        window.committedLogicalSize = RenderSize(w: Double(contentW), h: Double(contentH))
        // The visible content sits at the negated xdg window-geometry origin within
        // the buffer (clients wrap the window in invisible margins); the scene feeder
        // shifts the backing by this so the geometry sub-rect aligns with the content
        // viewport. Absent a geometry the whole buffer is the content.
        window.contentOffsetInSlot =
            geometry.map {
                WindowContentOffset(x: -Double($0.x), y: -Double($0.y))
            } ?? .init()
        // The frame is the outer rectangle: visible content expanded by the
        // chrome insets.
        let committed = window.committedFrameSize()
        let frameSize = RenderSize(
            w: committed.w.rounded(.up), h: committed.h.rounded(.up))

        guard window.mapped else {
            // First map: floating windows center over a mapped parent, else on
            // the output; special modes keep the configured origin.
            var x = acceptedConfigure?.rect.x ?? window.frame.x
            var y = acceptedConfigure?.rect.y ?? window.frame.y
            if let rect = wm.centeredFirstMapRect(
                windowID: entry.windowID, contentWidth: Double(contentW),
                contentHeight: Double(contentH))
            {
                x = rect.x
                y = rect.y
            }
            model.transactions.cancel(window.id)
            window.mapped = true
            window.setFrame(WindowRect(x: x, y: y, width: frameSize.w, height: frameSize.h))
            // A freshly-mapped toplevel takes keyboard focus.
            seatDriver.setKeyboardFocus(toSurfaceId: surfaceID)
            BitmeadowLogger(subsystem: "xdg-window").info(
                "map surface=\(surfaceID) content=\(contentW)x\(contentH) "
                    + "surface=\(surfaceLogicalWidth)x\(surfaceLogicalHeight) "
                    + "frame=\(frameSize.w)x\(frameSize.h) "
                    + "geometry=\(geometry == nil ? "implicit" : "explicit")")
            // The scene author allocates the window's scene tree and hosts it
            // beneath the compositor root at the window's frame; the window
            // opens with a fade.
            sceneDriver.mapRootSurface(
                surfaceID: surfaceID,
                x: x,
                y: y,
                width: frameSize.w,
                height: frameSize.h)
            // A window that opened larger than its output's work area, having
            // sized itself without its bounds, is sized to fit it.
            if let fitted = wm.fittedFirstMapRect(windowID: entry.windowID) {
                let request = ConfigureRequest(
                    windowID: entry.windowID, reason: .resize, targetRect: fitted,
                    targetOutputID: nil, activated: isFocused(entry.windowID), resizing: false,
                    tileEdges: TileEdges())
                if let plan = wm.planConfigure(request), plan.shouldConfigure {
                    toplevelState[toplevel.id]?.pendingPlan = plan
                    toplevel.xdgSurface?.configureToplevel(initial: false)
                }
            }
            return
        }
        let answer = model.transactions.clientCommitted(
            window.id, ackedSerial: ackedSerial.rawValue, x11Size: nil, frameSize: frameSize)
        switch answer {
        case .answered:
            // The window's transaction may now be ready: latch at the next frame.
            RenderBridge.requestFrame(server: server, forWindowID: window.id)
        case .landedLate:
            feeder?.contentLanded(window)
            adoptCommittedSize(window, frameSize)
        case .none:
            // Between transactions the frame follows the client's own size.
            if !model.transactions.hasEntry(window.id) {
                adoptCommittedSize(window, frameSize)
            }
        }
    }

    /// The window's frame takes the size its client committed, at its origin.
    private func adoptCommittedSize(_ window: Window, _ size: RenderSize) {
        let frame = window.frame
        guard frame.width != size.w || frame.height != size.h else { return }
        window.setFrame(
            WindowRect(x: frame.x, y: frame.y, width: size.w, height: size.h), motion: .follow)
        RenderBridge.requestFrame(server: server, forWindowID: window.id)
    }

    /// A client names its toplevel before the first commit, so naming it
    /// creates its window.
    private func setTitle(_ title: String, for toplevel: XdgToplevel) {
        server.window(id: ensureWindow(for: toplevel) ?? 0)?.title = title
    }

    private func setAppID(_ appID: String, for toplevel: XdgToplevel) {
        server.window(id: ensureWindow(for: toplevel) ?? 0)?.appId = appID
    }

    private func setParent(
        of toplevel: XdgToplevel,
        to parent: XdgToplevel?
    ) {
        guard let windowID = toplevelState[toplevel.id]?.windowID else { return }
        let parentID = parent.flatMap { toplevelState[$0.id]?.windowID }
        windowManager.xdgSetParent(windowID: windowID, parentWindowID: parentID)
    }

    private func setMaximized(_ on: Bool, for toplevel: XdgToplevel) {
        guard let windowID = ensureWindow(for: toplevel) else { return }
        _ = windowManager.requestMaximize(windowID: windowID, requested: on, from: .xdg)
    }

    private func setFullscreen(
        _ on: Bool,
        for toplevel: XdgToplevel,
        outputID: UInt64?
    ) {
        let wm = windowManager
        guard let windowID = ensureWindow(for: toplevel) else { return }
        if on {
            wm.requestFullscreen(windowID: windowID, target: outputID)
        } else {
            wm.unsetFullscreen(windowID: windowID)
        }
    }

    func toplevelWillDestroy(_ toplevel: XdgToplevel) {
        let surfaceID = toplevel.xdgSurface?.surface?.objectId ?? 0
        let wm = windowManager
        guard let entry = toplevelState.removeValue(forKey: toplevel.id) else { return }
        // The keyboard goes to another window once this one is gone.
        defer { seatDriver.surfaceUnmapped(surfaceId: surfaceID) }
        wm.xdgDestroyed(windowID: entry.windowID)
        guard let window = wm.server.window(id: entry.windowID) else { return }
        // The window leaves the model at once; its scene departs.
        if feeder?.windowClosed(window) != true {
            feeder?.windowUnmapped(surfaceID: surfaceID)
        }
        model.transactions.cancel(window.id)
        window.mapped = false
        wm.server.destroyWindow(id: entry.windowID)
    }

    /// Raise the window owning `surfaceId` and give it the keyboard, showing
    /// the workspace it is on.
    func activateSurfaceImpl(surfaceId: UInt32) {
        guard let windowID = windowID(forSurfaceId: surfaceId),
            !model.sessionLockGate.blocksSurface(surfaceID: UInt64(surfaceId)),
            windowManager.canActivate(windowID: windowID)
        else { return }
        server.windows.raise(id: windowID)
        if let outputID = server.spaces.activateSpace(ofWindow: windowID) {
            RenderBridge.requestFrame(server: server, outputId: outputID)
        }
        seatDriver.setKeyboardFocus(toSurfaceId: surfaceId)
    }

    /// Pointer press activation from the hit-test path. The
    /// router-owned model raises/focuses the window family; the input path remains the sole
    /// wl_keyboard enter/leave sender until the seat focus resolver moves fully
    /// into the router, so this returns whether the caller should move keyboard focus.
    func focusSurfaceForPress(surfaceId: UInt32) -> Bool {
        guard let windowID = windowID(forSurfaceId: surfaceId),
            let window = server.window(id: windowID)
        else { return false }
        // A bar, which asks for no keyboard, and an X client's menu leave focus
        // where it is. So does an application window that takes no keyboard,
        // though a press raises it.
        guard window.managedAppWindow || window.wantsKeyboardFocus else { return false }
        server.windows.raise(id: windowID)
        guard window.wantsKeyboardFocus else { return false }
        server.windows.focus(id: windowID)
        return true
    }

    func setForeignParentImpl(childSurfaceId: UInt32, parentSurfaceId: UInt32?) {
        guard let childID = windowID(forSurfaceId: childSurfaceId) else { return }
        windowManager.xdgSetParent(
            windowID: childID,
            parentWindowID: parentSurfaceId.flatMap { windowID(forSurfaceId: $0) })
    }

    func surfaceDestroyedImpl(surfaceId: UInt32) {
        seatDriver.surfaceUnmapped(surfaceId: surfaceId)
    }

    func defaultLayerOutputRectImpl() -> WlRect? {
        let layout = server.layout
        guard let id = layout.primaryDisplayID() ?? layout.displays.first?.id,
            let display = layout.display(id: id)
        else { return nil }
        let r = display.logicalRect
        return WlRect(
            x: Int32(r.x), y: Int32(r.y),
            width: Int32(max(1, r.width)), height: Int32(max(1, r.height)))
    }

    // MARK: - imperative window commands (driven from the input feed by surface id)
    //
    // The input/shortcut path resolves the acted-on surface (the
    // focused surface, the hit-tested surface) and crosses its wire id here. These
    // replace the deleted `roleX-for-Window` dispatch bridge: they resolve the
    // surface to its xdg-toplevel (the surface's assigned role) and the model window,
    // apply the state change, and re-drive the live configure cycle.

    /// The xdg-toplevel role bound to a surface wire id, or nil if the surface is not
    /// a mapped toplevel (a layer/lock/popup surface, or no surface).
    private func toplevel(forSurfaceId id: UInt32) -> XdgToplevel? {
        guard id != 0, let surface = compositor.surface(id: id) else { return nil }
        return (surface.role as? XdgSurface)?.toplevel
    }

    /// The window-source kind owning a surface (the wire `WindowSource` rawValue:
    /// 1=xdg 2=xwayland 3=layerShell 4=lock), or 0 if no window owns it. The
    /// session-lock + input gates read this in place of the deleted `findWindowForSurface`.
    func windowSource(forSurfaceId id: UInt32) -> UInt32 {
        server.windows.window(bySurfaceObjectId: id)?.source.rawValue ?? 0
    }

    func windowId(forSurfaceId id: UInt32) -> UInt64 {
        windowID(forSurfaceId: id) ?? 0
    }

    func windowOutput(forSurfaceId id: UInt32) -> UInt64 {
        guard let windowID = windowID(forSurfaceId: id),
            let window = server.window(id: windowID)
        else { return 0 }
        return window.currentOutputID ?? 0
    }

    /// Focus + raise the window owning `surfaceId` (click-to-focus / activation).
    func activate(surfaceId: UInt32) {
        activateSurfaceImpl(surfaceId: surfaceId)
    }

    /// Make the model's focused window follow a keyboard-focus change the seat
    /// driver made, and reconfigure the toplevels whose `activated` state changed.
    func publishKeyboardFocus(oldSurfaceId: UInt32, newSurfaceId: UInt32) {
        let oldToplevel = toplevel(forSurfaceId: oldSurfaceId)
        let newToplevel = toplevel(forSurfaceId: newSurfaceId)
        let newWindowID = windowID(forSurfaceId: newSurfaceId)
        if let newWindowID {
            server.windows.focus(id: newWindowID)
        } else if newSurfaceId == 0 {
            server.windows.clearFocus()
        }
        xwaylandHost?.xwm?.keyboardFocusMoved(toWindow: newWindowID)
        if oldSurfaceId != newSurfaceId {
            oldToplevel?.xdgSurface?.configureToplevel(initial: false)
        }
        newToplevel?.xdgSurface?.configureToplevel(initial: false)
    }

    func toggleMaximize(surfaceId: UInt32) {
        guard let windowID = windowID(forSurfaceId: surfaceId),
            let window = server.window(id: windowID)
        else { return }
        foreignSetMaximized(windowID: windowID, !window.requestedMaximized)
    }

    /// Toggle the fullscreen state of the window owning `surfaceId`.
    func toggleFullscreen(surfaceId: UInt32) {
        guard let windowID = windowID(forSurfaceId: surfaceId),
            let window = server.window(id: windowID)
        else { return }
        foreignSetFullscreen(windowID: windowID, !window.requestedFullscreen, outputID: nil)
    }

    /// Ask the toplevel owning `surfaceId` to close (xdg_toplevel.close).
    func close(surfaceId: UInt32) {
        if let id = windowID(forSurfaceId: surfaceId) { foreignClose(windowID: id) }
    }

    /// Keybind-driven layout changes use the same authority as desktop controls.
    func tile(surfaceId: UInt32, command: UInt32) -> Bool {
        let wm = windowManager
        guard let windowID = windowID(forSurfaceId: surfaceId),
            permitsDesktopControl(windowID),
            let window = wm.server.window(id: windowID),
            let cmd = TileCommand(rawValue: command)
        else { return false }

        let layout = server.layout
        let outputID =
            window.currentOutputID ?? layout.primaryDisplayID() ?? layout.displays.first?.id ?? 0
        guard outputID != 0, let output = layout.display(id: outputID) else { return false }
        let r = output.logicalRect
        let zones = wm.layerShellPolicy.recalcZones(outputID: outputID) ?? LayerExclusiveZones()
        let usable = CompositorServer.LogicalRect(
            x: r.x + Double(zones.left),
            y: r.y + Double(zones.top),
            width: max(1, r.width - Double(zones.left) - Double(zones.right)),
            height: max(1, r.height - Double(zones.top) - Double(zones.bottom)))
        let tilePlan = wm.tileRegion(command: cmd, output: usable)

        switch tilePlan.action {
        case .none:
            return false
        case .maximize:
            return maximizeFromDesktop(windowID: windowID, true)
        case .tile:
            let request = ConfigureRequest(
                windowID: windowID,
                reason: .tile,
                targetRect: tilePlan.rect,
                targetOutputID: outputID,
                activated: isFocused(windowID),
                resizing: false,
                tileEdges: tilePlan.edges)
            guard let toplevel = toplevel(forSurfaceId: surfaceId) else {
                guard let xwm = xwaylandHost?.xwm else { return false }
                return xwm.configureState(windowID: windowID, request: request)
            }
            guard let plan = wm.planConfigure(request), plan.shouldConfigure else { return false }
            toplevelState[toplevel.id]?.pendingPlan = plan
            toplevel.xdgSurface?.configureToplevel(initial: false)
            return true
        }
    }

    // MARK: - chrome / interaction crossings (driven from the input feed by window id)
    //
    // The chrome-press + interactive-move/resize path keys on the
    // model window id. These resolve
    // the model window and its xdg-toplevel and apply the presentation/configure
    // effects.

    /// The xdg-toplevel role bound to a model window id, via its root surface.
    private func toplevel(forWindowId id: UInt64) -> XdgToplevel? {
        guard let window = server.window(id: id), window.surfaceObjectId != 0
        else { return nil }
        return toplevel(forSurfaceId: window.surfaceObjectId)
    }

    /// The root (xdg) surface wire id of a model window, or 0. Backs the chrome
    /// path's surface-keyed verb crossings (close / maximize) and the traffic-light
    /// visual (router scenes are keyed by the root surface object id).
    func rootSurface(forWindowId id: UInt64) -> UInt64 {
        UInt64(server.window(id: id)?.surfaceObjectId ?? 0)
    }

    /// Minimize the model window, with every consequence: it leaves the scene
    /// and input on the next frame, and when it held keyboard focus the
    /// frontmost window that can take focus gets it. Every minimize — the
    /// traffic light, the window menu, the client's own request, a taskbar —
    /// comes here. Returns whether the state changed. xdg has no minimized
    /// configure, so the client is not told.
    @discardableResult
    func minimize(windowId id: UInt64) -> Bool {
        guard let window = server.window(id: id),
            window.mapped, !window.minimized
        else { return false }
        window.minimized = true
        if seatDriver.focusedSurfaceId != 0,
            windowID(forSurfaceId: seatDriver.focusedSurfaceId) == id
        {
            seatDriver.setKeyboardFocus(toSurfaceId: nextFocusSurface())
        }
        input?.retargetPointer()
        xwaylandHost?.xwm?.refreshClientLists()
        RenderBridge.requestFrame(server: server, forWindowID: id)
        return true
    }

    /// Restore a minimized window to the scene and to input on the next frame.
    /// Returns whether the state changed.
    @discardableResult
    func unminimize(windowId id: UInt64) -> Bool {
        guard let window = server.window(id: id), window.minimized
        else { return false }
        window.minimized = false
        xwaylandHost?.xwm?.refreshClientLists()
        RenderBridge.requestFrame(server: server, forWindowID: id)
        return true
    }

    /// Move the keyboard and the pointer to what `outputID` shows, after it
    /// switched workspaces or its focused window went to a hidden one. The
    /// frontmost window there that can take the keyboard gets it. With none, a
    /// window on another output keeps it, and a window that no longer shows
    /// never does.
    func shownWorkspaceChanged(on outputID: DisplayID) {
        guard let shown = server.spaces.activeSpace(forDisplay: outputID) else { return }
        let focused = server.windows.window(bySurfaceObjectId: seatDriver.focusedSurfaceId)
        if focused.flatMap({ server.spaces.assignedSpace(forWindow: $0.id) }) != shown {
            let next = nextFocusSurface(on: shown)
            if next != 0 || focused?.spaceHidden == true {
                seatDriver.setKeyboardFocus(toSurfaceId: next)
            }
        }
        input?.retargetPointer()
        xwaylandHost?.xwm?.refreshClientLists()
    }

    /// The root surface of the frontmost application window that can take
    /// keyboard focus, on the workspace `space` when it names one, or 0.
    func nextFocusSurface(on space: SpaceID? = nil) -> UInt32 {
        for window in server.windows.windowsFrontToBack
        where (window.source == .xdg || window.source == .xwayland)
            && window.eligibleForInput() && window.wantsKeyboardFocus
            && window.surfaceObjectId != 0
            && (space == nil || server.spaces.assignedSpace(forWindow: window.id) == space)
        {
            return window.surfaceObjectId
        }
        return 0
    }

    /// Whether a drag can move the window: any but a fullscreen one.
    func canMove(windowId id: UInt64) -> Bool {
        guard let window = server.window(id: id) else { return false }
        return window.mapped && !window.requestedFullscreen && !window.activeFullscreen
    }

    /// Whether a drag can resize the window: one it can move that is not
    /// maximized.
    func canResize(windowId id: UInt64) -> Bool {
        guard let window = server.window(id: id), canMove(windowId: id) else { return false }
        return !window.requestedMaximized && !window.activeMaximized
    }

    /// Where the window shows, which is on its way to its frame while it moves.
    func presentedFrame(of window: Window) -> WindowRect {
        feeder?.presentedFrame(of: window) ?? window.frame
    }

    /// Begin direct manipulation of `windowId`: its frame motion stops at the
    /// frame it presents, which becomes its frame, and a layout change waiting
    /// on its client is dropped. Returns that frame, the grab's start.
    func beginDirectManipulation(windowId id: UInt64) -> (
        x: Double, y: Double, w: Double, h: Double
    )? {
        guard let window = server.window(id: id) else { return nil }
        let rect = presentedFrame(of: window)
        model.transactions.cancel(id)
        feeder?.endMotion(window, at: rect)
        window.setFrame(rect)
        return (rect.x, rect.y, rect.width, rect.height)
    }

    /// Move `windowId` with the pointer: its frame follows at once, with no
    /// motion. One whose client still draws the size the drag gave it back
    /// follows too, with the pointer as far along its titlebar as it will be
    /// at that size.
    func moveInteractively(windowId id: UInt64, x: Double, y: Double, pointerX: Double) {
        guard let window = server.window(id: id) else { return }
        var frame = WindowRect(
            x: x, y: y, width: window.frame.width, height: window.frame.height)
        if model.transactions.moveTarget(of: id, toX: x, y: y),
            let target = model.transactions.target(of: id), target.width != frame.width
        {
            frame.x = (pointerX - (pointerX - x) / target.width * frame.width).rounded()
        }
        window.setFrame(frame)
    }

    /// A drag took `windowId` off its tile or out of maximized: it goes to
    /// `rect` once its client drew that size.
    func takeOffLayout(windowId id: UInt64, to rect: WindowRect) {
        guard let window = server.window(id: id) else { return }
        window.requestedMaximized = false
        window.restoreRect = rect
        if toplevel(forWindowId: id) != nil {
            configureInteractive(windowId: id, resizing: false, targetRect: rect.wireValue)
        } else {
            _ = xwaylandHost?.xwm?.configureState(
                windowID: id,
                request: ConfigureRequest(
                    windowID: id, reason: .move, targetRect: rect,
                    targetOutputID: window.currentOutputID, activated: isFocused(id),
                    resizing: false, tileEdges: TileEdges()))
        }
    }

    /// Drive an interactive-grab configure for `windowId`'s toplevel at its current
    /// model rect: a move-reason configure (untile) when `resizing` is false, a
    /// resize-reason configure (the dragged size) when true. Mirrors the retired
    /// `WaylandSwiftDispatch.roleConfigureForWindow` for the router path.
    func configureInteractive(
        windowId id: UInt64, resizing: Bool, targetRect: WireWindowRect? = nil
    ) {
        let wm = windowManager
        guard let window = wm.server.window(id: id) else { return }
        let rect = targetRect.map(WindowRect.init(wireValue:)) ?? window.frame
        guard let toplevel = toplevel(forWindowId: id) else {
            if targetRect != nil {
                xwaylandDriver?.resize(windowID: id, to: rect, interactive: resizing)
            }
            return
        }
        let request = ConfigureRequest(
            windowID: id,
            reason: resizing ? .resize : .move,
            targetRect: rect,
            targetOutputID: window.currentOutputID,
            activated: isFocused(id),
            resizing: resizing,
            tileEdges: TileEdges())
        guard let plan = wm.planConfigure(request), plan.shouldConfigure else { return }
        toplevelState[toplevel.id]?.pendingPlan = plan
        toplevel.xdgSurface?.configureToplevel(initial: false)
    }

    // MARK: - taskbar actions (foreign-toplevel control verbs, by model window id)
    //
    private func permitsDesktopControl(_ windowID: UInt64) -> Bool {
        !model.sessionLockGate.isActive()
            && windowManager.allowsWindowRequest(windowID, from: .desktop)
    }

    func foreignActivate(windowID: UInt64) {
        guard permitsDesktopControl(windowID) else { return }
        guard let window = server.window(id: windowID), window.surfaceObjectId != 0
        else { return }
        // Activating a minimized window restores it first — a taskbar `activate` on a
        // minimized entry is the standard "un-minimize and focus" gesture, and
        // focusing an invisible, input-ineligible window would otherwise be a no-op.
        unminimize(windowId: windowID)
        activateSurfaceImpl(surfaceId: UInt32(window.surfaceObjectId))
    }

    func foreignClose(windowID: UInt64) {
        guard permitsDesktopControl(windowID) else { return }
        if let toplevel = toplevel(forWindowId: windowID) {
            toplevel.sendClose()
        } else {
            xwaylandHost?.xwm?.requestClose(windowID: windowID)
        }
    }

    func foreignSetMaximized(windowID: UInt64, _ on: Bool) {
        _ = maximizeFromDesktop(windowID: windowID, on)
    }

    private func maximizeFromDesktop(windowID: UInt64, _ on: Bool) -> Bool {
        guard permitsDesktopControl(windowID) else { return false }
        if let toplevel = toplevel(forWindowId: windowID) {
            guard toplevelState[toplevel.id]?.windowID == windowID,
                windowManager.requestMaximize(windowID: windowID, requested: on, from: .desktop)
            else { return false }
            toplevel.xdgSurface?.configureToplevel(initial: false)
        } else {
            guard let xwm = xwaylandHost?.xwm,
                windowManager.xwaylandRole(windowID: windowID) != nil,
                windowManager.requestMaximize(windowID: windowID, requested: on, from: .desktop)
            else { return false }
            xwm.configureState(windowID: windowID)
        }
        return true
    }

    func foreignSetFullscreen(
        windowID: UInt64, _ on: Bool, outputID: UInt64?
    ) {
        guard permitsDesktopControl(windowID) else { return }
        if let toplevel = toplevel(forWindowId: windowID) {
            setFullscreen(on, for: toplevel, outputID: outputID)
            toplevel.xdgSurface?.configureToplevel(initial: false)
        } else if let xwm = xwaylandHost?.xwm {
            if on {
                windowManager.requestFullscreen(windowID: windowID, target: outputID)
            } else {
                windowManager.unsetFullscreen(windowID: windowID)
            }
            xwm.configureState(windowID: windowID)
        }
    }

    func foreignSetMinimized(windowID: UInt64, _ on: Bool) {
        guard permitsDesktopControl(windowID) else { return }
        if on { minimize(windowId: windowID) } else { unminimize(windowId: windowID) }
    }

    func foreignSetRectangle(windowID: UInt64, _ rectangle: WindowIconRectangle?) {
        server.window(id: windowID)?.minimizeRectangle = rectangle
    }
}

extension RouterWindowDriver: ForeignToplevelActions {}

// MARK: - delegate conformances

extension RouterWindowDriver: XdgShellDelegate {
    func toplevelDidRequest(
        _ toplevel: XdgToplevel,
        _ request: XdgToplevelRequest
    ) {
        switch request {
        case .setTitle(let title):
            setTitle(title, for: toplevel)
        case .setAppId(let appID):
            setAppID(appID, for: toplevel)
        case .setParent(let parent):
            setParent(of: toplevel, to: parent)
        case .setMaximized(let on):
            setMaximized(on, for: toplevel)
        case .setFullscreen(let on, let outputID):
            setFullscreen(on, for: toplevel, outputID: outputID)
        case .setMinimized:
            guard let id = toplevelState[toplevel.id]?.windowID else { return }
            minimize(windowId: id)
        case .setMinSize, .setMaxSize:
            // XDG size hints constrain future client-chosen sizes. They are
            // validated and retained by XdgToplevel; server configure policy does
            // not synthesize a client size from those hints.
            break
        case .move:
            guard let id = toplevelState[toplevel.id]?.windowID else { return }
            input?.beginInteractiveMove(windowID: id)
        case .resize(_, let edges):
            guard let id = toplevelState[toplevel.id]?.windowID else { return }
            input?.beginInteractiveResize(
                windowID: id, edges: edges)
        case .showWindowMenu:
            guard let id = toplevelState[toplevel.id]?.windowID else { return }
            input?.showWindowMenu(windowID: id)
        }
    }

    func authorizeInteractiveRequest(
        _ toplevel: XdgToplevel,
        seat: WlSeat,
        seatClientID: WaylandClientID,
        serial: UInt32
    ) -> Bool {
        let surfaceID = toplevel.xdgSurface?.surface?.objectId ?? 0
        return seatDriver.authorizeUserIntent(
            serial: serial,
            seat: seat,
            clientID: seatClientID,
            surfaceID: surfaceID)
    }

    func resolvePopup(
        _ popup: XdgPopup,
        positioner: XdgPositionerSnapshot,
        base: WlRect
    ) -> WlRect {
        guard let parent = popup.parentSurface else { return base }
        var wire = WirePopupPositioner()
        wire.sizeW = positioner.sizeW
        wire.sizeH = positioner.sizeH
        wire.anchorRectX = positioner.anchorRect.x
        wire.anchorRectY = positioner.anchorRect.y
        wire.anchorRectW = positioner.anchorRect.width
        wire.anchorRectH = positioner.anchorRect.height
        wire.anchor = positioner.anchor
        wire.gravity = positioner.gravity
        wire.constraintAdjustment = positioner.constraintAdjustment
        wire.offsetX = positioner.offsetX
        wire.offsetY = positioner.offsetY
        return resolvePopup(over: parent, wire) ?? base
    }

    /// Where `positioner` puts a popup over `parent`, kept on its display.
    private func resolvePopup(over parent: WlSurface, _ positioner: WirePopupPositioner) -> WlRect?
    {
        let windowID = windowId(forSurfaceId: compositor.rootSurface(of: parent).objectId)
        guard windowID != 0 else { return nil }
        let (place, start) = (parent.placeInWindow.origin, parent.contentStart)
        return windowManager.resolvePopup(
            windowID: windowID, parentX: place.x + start.x, parentY: place.y + start.y,
            positioner: positioner
        ).map { WlRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h) }
    }

    func authorizePopupGrab(
        _ popup: XdgPopup,
        seat: WlSeat,
        seatClientID: WaylandClientID,
        serial: UInt32
    ) -> Bool {
        seatDriver.authorizePopupGrab(
            popup, serial: serial, seat: seat, clientID: seatClientID)
    }
}

extension RouterWindowDriver: InputPopupDelegate {
    /// Below the text and starting where it does, else above it, moved along
    /// it to stay on the display.
    func placeInputPopup(
        width: Int32, height: Int32, at text: WlRect, over parent: WlSurface
    ) -> (x: Int32, y: Int32) {
        let positioner = WirePopupPositioner(
            sizeW: width, sizeH: height, anchorRectX: text.x, anchorRectY: text.y,
            anchorRectW: text.width, anchorRectH: text.height,
            anchor: XdgPositionerAnchor.bottomLeft.rawValue,
            gravity: XdgPositionerGravity.bottomRight.rawValue,
            constraintAdjustment: XdgPositionerConstraintAdjustment(
                [.slideX, .slideY, .flipY]
            ).rawValue)
        let place = resolvePopup(over: parent, positioner)
        return (place?.x ?? text.x, place?.y ?? text.y &+ text.height)
    }

    func inputPopupShown(_ surface: WlSurface) { sceneDriver.popupShown(surface) }

    func inputPopupHidden(_ surface: WlSurface, over parent: WlSurface) {
        sceneDriver.popupHidden(surface, over: parent)
    }
}

extension RouterWindowDriver: SurfaceSceneDelegate {
    func surfaceCommitted(_ commit: SurfaceCommit) {
        sceneDriver.importCommit(commit)
    }
    func surfaceDestroyed(surfaceID: WlSurfaceID, clientSurfaceID: UInt32) {
        // Scene teardown (release client surface, child-surface + layer-surface scene) is
        // the scene driver's; the seat/model unmap stays on this model adapter.
        sceneDriver.surfaceDestroyed(
            surfaceId: surfaceID.rawValue, clientSurfaceID: clientSurfaceID)
        surfaceDestroyedImpl(surfaceId: surfaceID.rawValue)
    }
    func surfaceOutputsChanged(_ surface: WlSurface) {
        sceneDriver.carryContent(of: surface)
    }
    func surfaceChildrenMoved(_ surface: WlSurface) {
        sceneDriver.layoutChildren(of: surface)
    }
}

extension RouterWindowDriver: XdgActivationDelegate {
    func activateSurface(_ surface: WlSurface?, token: String) {
        guard let surfaceId = surface?.objectId, surfaceId != 0 else { return }
        activateSurfaceImpl(surfaceId: surfaceId)
    }
}

extension RouterWindowDriver: XdgForeignDelegate {
    func setForeignParent(child: WlSurface, parent: WlSurface?) {
        let childId = child.objectId
        let parentId = parent?.objectId
        setForeignParentImpl(
            childSurfaceId: childId, parentSurfaceId: parentId)
    }
}

extension RouterWindowDriver: DecorationDelegate {
    func resolveDecorationMode(
        for toplevel: XdgToplevel?,
        clientRequested: UInt32?
    ) -> UInt32 {
        2  // server_side — the compositor draws the chrome for managed toplevels.
    }
}

extension RouterWindowDriver: CursorShapeDelegate {
    /// A client requested a named cursor shape (wp_cursor_shape_v1). Map it to the
    /// theme name and realize it through the shell's cursor path (which loads the
    /// theme pixels into the cursor model), then show it on the outputs under the
    /// pointer. Returns false only for an out-of-range shape, which the router reports
    /// as `invalid_shape`.
    func applyCursorShape(
        _ shape: WpCursorShapeDeviceV1Shape, for client: WaylandClientID?
    ) -> Bool {
        guard let name = cursorShapeName(shape) else { return false }
        model.pointerCursorSurface.choose(.shape(name), by: client)
        server.policy?.cursorApplyNamed(name)
        server.updateCursor()
        return true
    }
}

extension RouterWindowDriver: LayerShellDelegate {
    func defaultLayerOutputID() -> UInt64 {
        server.layout.primaryDisplayID()
            ?? server.layout.displays.first?.id
            ?? 0
    }
    func defaultLayerOutputRect() -> WlRect? {
        defaultLayerOutputRectImpl()
    }
    func layerSurfaceMapped(_ surface: ZwlrLayerSurface) {
        // The window + scene are authored from the content path (publishLayerSurfaceContent,
        // which runs on the map commit before this fires); here the surface's exclusive
        // zone is published to the layout policy so toplevels avoid the panel band, and
        // the keyboard is given as the surface asks for it: never to one that asks for
        // none, on a press to one that asks on demand, at once to one that asks for it
        // exclusively.
        guard let surfaceId = surface.surface?.objectId else { return }
        let arrangement = surface.arrangement
        registerLayerExclusiveZone(
            surfaceId: surfaceId, arrangement: arrangement)
        server.windows.window(bySurfaceObjectId: surfaceId)?.wantsKeyboardFocus =
            arrangement.keyboardInteractivity != 0
        seatDriver.layerSurfacesChanged()
    }
    func layerSurfaceUnmapped(surfaceID: UInt32) {
        // The role object was destroyed (or a null buffer committed) while the
        // wl_surface persists — `surfaceDestroyed` won't fire, so tear the model
        // window + exclusive zone down here. Idempotent: `destroyLayerSurface` no-ops
        // if the window is already gone.
        sceneDriver.destroyLayerSurface(surfaceId: surfaceID)
    }

    private func registerLayerExclusiveZone(
        surfaceId: UInt32, arrangement: ZwlrLayerSurface.LayerArrangement
    ) {
        let record = LayerSurfaceRecord(
            id: UInt64(surfaceId),
            layer: arrangement.layer,
            anchor: arrangement.anchor,
            exclusiveZone: arrangement.exclusiveZone,
            margin: LayerMargin(
                top: arrangement.marginTop, right: arrangement.marginRight,
                bottom: arrangement.marginBottom, left: arrangement.marginLeft),
            outputID: arrangement.outputID,
            namespace: arrangement.namespace,
            keyboardInteractivity: Int32(arrangement.keyboardInteractivity),
            mapped: true)
        windowManager.layerShellPolicy.register(record)
        xwaylandHost?.updateScale()
    }
}
