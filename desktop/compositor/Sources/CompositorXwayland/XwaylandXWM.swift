// In-process X window manager.
//
// Connects to Xwayland's -wm fd via xcb_connect_to_fd, pumps XCB events from the
// compositor io_uring loop (the xwayland_xwm reactor token), claims _NET_WM_S0 +
// _NET_WM_CM_S0 via a hidden WM window, redirects subwindows through Composite, and
// maintains the X11-window ↔ router-surface pairing (xwayland_shell_v1 serials).
//
// The window driver exposes typed lifecycle operations and policy decisions.
// Protocol serials and EWMH properties stay on this side of the boundary.
//
// Monitor topology (RANDR / Xinerama) is diagnostic-only — never load-bearing,
// since the compositor's own DRM layer owns real output topology — so it is
// intentionally dropped.

@unsafe import Glibc
internal import CompositorServer
package import CompositorServerTypes
package import CompositorWindowManager
@unsafe import CompositorXcbC
import NucleusDiagnostics

private func xwmLog(_ s: String) {
    NucleusLogger(subsystem: "xwm").info(s)
}

@MainActor
@safe package final class XwaylandXWM {
    private let driver: any XwaylandWindowDriver
    let io: XIO
    package var pollFd: Int32 { io.descriptor }
    private var rootWindow: UInt32 = 0
    private var wmWindow: UInt32 = 0
    private var atoms = AtomTable()
    private let dataDevice: any ClipboardSelection & DragExchange

    // XFixes cursor bridge.
    var xfixesEventBase: UInt8 = 0
    var xfixesOK = false
    /// The cursor the X server last showed.
    private var cursor: XCursor?

    // What is shared with Wayland clients, while XFixes reports the owners of
    // X selections.
    package private(set) var transfers: XwaylandSelectionTransfers?
    private var clipboard: XwaylandClipboard?
    package private(set) var drag: XwaylandDrag?

    // X11 window map + pairing maps (xwayland_shell_v1 serial → router surface id).
    var windowMap: [xcb_window_t: XwaylandSurface] = [:]
    private var pairings = SurfacePairings()
    /// The managed clients' windows in the order the X server was told.
    private var stacked: [UInt32] = []

    package var connectedToServer: Bool { rootWindow != 0 }

    /// Take ownership of the WM socket. Only the worker connects to X.
    /// The actor sees setup or disconnection on the delivery descriptor.
    package init?(
        wmFd: Int32, driver: any XwaylandWindowDriver,
        dataDevice: any ClipboardSelection & DragExchange,
        observe: @escaping @Sendable (XwaylandObservation) -> Void
    ) {
        guard let io = XIO(wmFd, observe: observe) else { return nil }
        self.io = io
        self.driver = driver
        self.dataDevice = dataDevice
        io.ready = { [weak self] in self?.connected($0) }
        io.event = { [weak self] event in unsafe self?.dispatch(event.raw) }
    }

    private func connected(_ setup: XSetup) {
        rootWindow = setup.rootWindow
        wmWindow = setup.wmWindow
        atoms = setup.atoms
        if let base = setup.fixes {
            xfixesEventBase = base
            xfixesOK = true
            let transfers = XwaylandSelectionTransfers(
                io: io, atoms: atoms, rootWindow: rootWindow, rootVisual: setup.rootVisual,
                isManaged: { [weak self] in self?.windowMap[$0] != nil })
            self.transfers = transfers
            clipboard = XwaylandClipboard(
                io: io, window: setup.clipboard, atoms: atoms, transfers: transfers,
                dataDevice: dataDevice,
                xWindowFocused: { [weak self] in
                    guard let self else { return false }
                    return self.driver.policy.activeXwaylandXID() != 0
                })
            drag = XwaylandDrag(
                io: io, window: setup.drag, cover: setup.dragCover, atoms: atoms,
                rootWindow: rootWindow, transfers: transfers, exchange: dataDevice,
                driver: driver,
                surface: { [weak self] id in
                    self?.windowMap.values.first { $0.routerWindowID == id }
                })
            fetchCursor(apply: false)
        }
        refreshDesktopState()
        claimSelections()
        xwmLog("ready on root \(rootWindow)")
    }

    /// Xwayland admits its clients once the window manager owns `WM_S0`. A
    /// toolkit reads what the window manager supports, its settings and the
    /// work area as it starts, and keeps what it read, so all of them are
    /// published first.
    private func claimSelections() {
        unsafe io.write { [wmWindow, atoms] conn in
            for selection in [atoms[._NET_WM_CM_S0], atoms[.WM_S0]] {
                _ = unsafe xcb_set_selection_owner(
                    conn, wmWindow, selection, 0 /* XCB_CURRENT_TIME */)
            }
        }
    }

    isolated deinit {
        clipboard?.shutDown()
        drag?.shutDown()
        transfers?.shutDown()
        for surface in windowMap.values {
            destroyPairedWindow(surface)
            dissociate(surface)
        }
    }

    // ── desktop state / DPI ─────────────────────────────────────────────────────

    package func refreshDesktopState() {
        guard rootWindow != 0 else { return }
        publishRootDesktopState()
        publishDpiSettings()
    }

    private func cardinal(_ v: Double) -> UInt32 { UInt32(max(0.0, v.rounded())) }

    private func publishRootDesktopState() {
        let b = driver.desktopBounds()
        let geometry = [cardinal(b.w), cardinal(b.h)]
        let workarea = driver.desktopWorkarea()
        let type = atoms[.CARDINAL]
        writeCardinals(rootWindow, atoms[._NET_NUMBER_OF_DESKTOPS], type, [1])
        writeCardinals(rootWindow, atoms[._NET_CURRENT_DESKTOP], type, [0])
        writeCardinals(rootWindow, atoms[._NET_DESKTOP_GEOMETRY], type, geometry)
        writeCardinals(rootWindow, atoms[._NET_DESKTOP_VIEWPORT], type, [0, 0])
        writeCardinals(
            rootWindow, atoms[._NET_WORKAREA], type,
            [
                cardinal(workarea.x), cardinal(workarea.y), cardinal(workarea.w),
                cardinal(workarea.h),
            ])
    }

    private func publishDpiSettings() {
        let scale = driver.pixelsPerPoint
        io.perform { session in
            unsafe setResourceManager(session.conn, session.rootWindow, session.atoms, scale: scale)
            session.xsettings.publishScale(scale)
        }
    }

    /// Give the managed clients' windows the desktop's order, back to front,
    /// and publish it and the active window. X clients look for the window at
    /// a point by the X server's order, as when one drags something there.
    package func refreshClientLists() {
        guard connectedToServer else { return }
        let clients = driver.policy
            .xwaylandClientXIDs()
        if clients != stacked {
            // From the first that moved on, each goes right above the one
            // before it, and what clients place themselves stays on top.
            let kept = zip(clients, stacked).prefix { $0 == $1 }.count
            let moved = zip(clients, clients.dropFirst()).dropFirst(max(0, kept - 1))
            stacked = clients
            unsafe io.write { conn in
                for (below, window) in moved {
                    var order = [below, XCB_STACK_MODE_ABOVE.rawValue]
                    _ = unsafe xcb_configure_window(
                        conn, window,
                        UInt16(
                            XCB_CONFIG_WINDOW_SIBLING.rawValue
                                | XCB_CONFIG_WINDOW_STACK_MODE.rawValue), &order)
                }
            }
        }
        let windowType = xcb_atom_t(XCB_ATOM_WINDOW.rawValue)
        writeCardinals(rootWindow, atoms[._NET_CLIENT_LIST], windowType, clients)
        writeCardinals(rootWindow, atoms[._NET_CLIENT_LIST_STACKING], windowType, clients)
        writeCardinals(
            rootWindow, atoms[._NET_ACTIVE_WINDOW], windowType,
            [UInt32(truncatingIfNeeded: driver.policy.activeXwaylandXID())])
    }

    private func fetchCursor(apply: Bool) {
        unsafe io.request({ unsafe XCursor.read($0) }) { [weak self] value in
            guard let self, let value else { return }
            self.cursor = value
            if apply, self.driver.pointerIsOverX11Window { self.applyCurrentCursor() }
        }
    }

    /// Show the cursor the X server last showed.
    @discardableResult
    package func applyCurrentCursor() -> Bool {
        guard let cursor else { return false }
        driver.updateCursor(cursor)
        return true
    }

    /// When what has waited longest on another client ends for want of
    /// progress, or nil with nothing waiting.
    package var nextDeadlineNs: UInt64? {
        [transfers?.nextDeadlineNs, drag?.nextDeadlineNs].compactMap { $0 }.min()
    }

    /// End what has waited past its limit.
    package func expire(nowNs: UInt64) {
        transfers?.expire(nowNs: nowNs)
        drag?.expire(nowNs: nowNs)
    }

    // ── event pump ──────────────────────────────────────────────────────────────

    /// Apply one bounded delivery and acknowledge it to the I/O owner.
    package func dispatchReadable() -> Bool { io.dispatch() }

    private func bind<T>(_ raw: UnsafeMutablePointer<xcb_generic_event_t>, _ t: T.Type)
        -> UnsafeMutablePointer<T>
    {
        unsafe UnsafeMutableRawPointer(raw).assumingMemoryBound(to: T.self)
    }

    private func dispatch(_ raw: UnsafeMutablePointer<xcb_generic_event_t>) {
        let kind = unsafe Int32(raw.pointee.response_type & 0x7f)
        if xfixesOK && kind == Int32(xfixesEventBase) + XCB_XFIXES_CURSOR_NOTIFY {
            fetchCursor(apply: true)
            return
        }
        if xfixesOK && kind == Int32(xfixesEventBase) + XCB_XFIXES_SELECTION_NOTIFY {
            let event = unsafe bind(raw, xcb_xfixes_selection_notify_event_t.self).pointee
            if event.selection == atoms[.XdndSelection] {
                drag?.ownerChanged(event)
            } else {
                clipboard?.ownerChanged(event)
            }
            return
        }
        switch kind {
        case XCB_CREATE_NOTIFY: unsafe onCreateNotify(bind(raw, xcb_create_notify_event_t.self))
        case XCB_DESTROY_NOTIFY: unsafe onDestroyNotify(bind(raw, xcb_destroy_notify_event_t.self))
        case XCB_UNMAP_NOTIFY: unsafe onUnmapNotify(bind(raw, xcb_unmap_notify_event_t.self))
        case XCB_MAP_NOTIFY: unsafe onMapNotify(bind(raw, xcb_map_notify_event_t.self))
        case XCB_MAP_REQUEST: unsafe onMapRequest(bind(raw, xcb_map_request_event_t.self))
        case XCB_CONFIGURE_NOTIFY:
            unsafe onConfigureNotify(bind(raw, xcb_configure_notify_event_t.self))
        case XCB_CONFIGURE_REQUEST:
            unsafe onConfigureRequest(bind(raw, xcb_configure_request_event_t.self))
        case XCB_PROPERTY_NOTIFY:
            unsafe transfers?.propertyNotify(bind(raw, xcb_property_notify_event_t.self).pointee)
            unsafe onPropertyNotify(bind(raw, xcb_property_notify_event_t.self))
        case XCB_SELECTION_REQUEST:
            let request = unsafe bind(raw, xcb_selection_request_event_t.self).pointee
            if request.selection == atoms[.XdndSelection] {
                drag?.selectionRequest(request)
            } else {
                clipboard?.selectionRequest(request)
            }
        case XCB_SELECTION_NOTIFY:
            let answer = unsafe bind(raw, xcb_selection_notify_event_t.self).pointee
            if clipboard?.selectionNotify(answer) != true { transfers?.selectionNotify(answer) }
        case XCB_CLIENT_MESSAGE: unsafe onClientMessage(bind(raw, xcb_client_message_event_t.self))
        default: break
        }
    }

    // ── event handlers ──────────────────────────────────────────────────────────

    private func onCreateNotify(_ ev: UnsafeMutablePointer<xcb_create_notify_event_t>) {
        let e = unsafe ev.pointee
        if e.window == wmWindow || clipboard?.owns(e.window) == true
            || drag?.owns(e.window) == true || transfers?.owns(e.window) == true
        {
            return
        }
        let surface = XwaylandSurface(
            windowID: e.window, overrideRedirect: e.override_redirect != 0)
        surface.x = e.x
        surface.y = e.y
        surface.width = e.width
        surface.height = e.height
        windowMap[e.window] = surface
        let window = e.window
        let tracked = trackedPropertyAtoms.map { atoms[$0] }
        unsafe io.request({ conn in
            unsafe subscribeWindow(conn, window)
            return unsafe XProperty.fetch(conn, window, atoms: tracked)
        }) { [weak self, weak surface] values in
            guard let self, let surface, self.windowMap[window] === surface else { return }
            for value in values { value.apply(self.atoms, to: surface) }
        }
    }

    private func onDestroyNotify(_ ev: UnsafeMutablePointer<xcb_destroy_notify_event_t>) {
        let window = unsafe ev.pointee.window
        guard let surface = windowMap.removeValue(forKey: window) else { return }
        drag?.windowDestroyed(window)
        if driver.policy.activeXwaylandXID() == UInt64(window) { clearFocus() }
        destroyPairedWindow(surface)
        dissociate(surface)
        refreshClientLists()
    }

    private func onMapRequest(_ ev: UnsafeMutablePointer<xcb_map_request_event_t>) {
        let window = unsafe ev.pointee.window
        // The window's surface is its border and its content. The desktop
        // draws the frame, so a managed window has no border of its own: its
        // buffer is exactly its content.
        let noBorder: [UInt32] = [0]
        unsafe io.write { conn in
            noBorder.withUnsafeBytes { raw in
                _ = unsafe xcb_configure_window(
                    conn, window, 16 /* BORDER_WIDTH */, raw.baseAddress)
            }
            _ = unsafe xcb_map_window(conn, window)
        }
    }

    private func onMapNotify(_ ev: UnsafeMutablePointer<xcb_map_notify_event_t>) {
        guard let surface = unsafe windowMap[ev.pointee.window] else { return }
        surface.x11Mapped = true
        if !surface.overrideRedirect {
            setWmState(io, atoms, surface, .normal)
        }
        if surface.routerWindowID != 0 { showPaired(surface) }
        syncWindowNetState(surface)
    }

    /// Show a paired window the X server has mapped. The desktop owns a
    /// managed window's position, so one whose user chose none takes the
    /// first placement a native window gets, and one larger than its
    /// output's work area whose user chose no size is fitted to it.
    private func showPaired(_ surface: XwaylandSurface) {
        if !surface.overrideRedirect {
            driver.placeForFirstMap(
                windowID: surface.routerWindowID, positioned: surface.sizeHints.userPosition)
        }
        driver.setMapped(windowID: surface.routerWindowID, mapped: true)
        if !surface.overrideRedirect {
            driver.sizeForFirstMap(windowID: surface.routerWindowID, hints: surface.sizeHints)
        }
    }

    private func onUnmapNotify(_ ev: UnsafeMutablePointer<xcb_unmap_notify_event_t>) {
        guard let surface = unsafe windowMap[ev.pointee.window] else { return }
        surface.x11Mapped = false
        if !surface.overrideRedirect {
            setWmState(io, atoms, surface, .withdrawn)
        }
        if surface.routerWindowID != 0 {
            driver.setMapped(windowID: surface.routerWindowID, mapped: false)
        }
        if unsafe driver.policy.activeXwaylandXID() == UInt64(ev.pointee.window) {
            clearFocus()
        }
        syncWindowNetState(surface)
    }

    private func onConfigureNotify(_ ev: UnsafeMutablePointer<xcb_configure_notify_event_t>) {
        guard let surface = unsafe windowMap[ev.pointee.window] else { return }
        surface.x = unsafe ev.pointee.x
        surface.y = unsafe ev.pointee.y
        surface.width = unsafe ev.pointee.width
        surface.height = unsafe ev.pointee.height
        // The desktop places every other window, and told the X server where.
        if surface.overrideRedirect, surface.routerWindowID != 0 {
            driver.applyGeometry(
                windowID: surface.routerWindowID, x: Int32(surface.x), y: Int32(surface.y),
                w: UInt32(surface.width), h: UInt32(surface.height))
        }
    }

    private func onConfigureRequest(_ ev: UnsafeMutablePointer<xcb_configure_request_event_t>) {
        let e = unsafe ev.pointee
        let surfaceOpt = windowMap[e.window]
        let isPaired =
            (surfaceOpt?.routerWindowID ?? 0) != 0 && !(surfaceOpt?.overrideRedirect ?? true)

        var outX = e.x
        var outY = e.y
        var outW = e.width
        var outH = e.height
        if isPaired, let s = surfaceOpt {
            // Compositor owns position for paired non-OR windows; honor only size.
            outX = s.x
            outY = s.y
            if e.value_mask & 4 /* WIDTH */ == 0 { outW = s.width }
            if e.value_mask & 8 /* HEIGHT */ == 0 { outH = s.height }
        }
        configureWindowRaw(e.window, outX, outY, outW, outH)
        if let s = surfaceOpt {
            s.x = outX
            s.y = outY
            s.width = outW
            s.height = outH
        }
    }

    private func onPropertyNotify(_ ev: UnsafeMutablePointer<xcb_property_notify_event_t>) {
        guard let surface = unsafe windowMap[ev.pointee.window] else { return }
        let atom = unsafe ev.pointee.atom
        guard atom != 0, isTrackedAtom(atoms, atom) else { return }
        let window = surface.windowID
        unsafe io.request({ unsafe XProperty.fetch($0, window, atoms: [atom]) }) {
            [weak self, weak surface] values in
            guard let self, let surface, self.windowMap[window] === surface else { return }
            for value in values { value.apply(self.atoms, to: surface) }
            if surface.routerWindowID != 0 { self.syncMetadata(surface.routerWindowID, surface) }
        }
    }

    private func onClientMessage(_ ev: UnsafeMutablePointer<xcb_client_message_event_t>) {
        let e = unsafe ev.pointee
        if drag?.clientMessage(e) == true { return }
        if e.type == atoms[.WL_SURFACE_SERIAL], e.format == 32 {
            let d = unsafe e.data.data32
            let serial = (UInt64(d.1) << 32) | UInt64(d.0)
            onSurfaceSerial(e.window, serial)
            return
        }
        if e.type == atoms[.WL_SURFACE_ID], e.format == 32 {
            xwmLog(
                "legacy WL_SURFACE_ID ClientMessage win=0x\(String(e.window, radix: 16)) (shell_v1 not bound?)"
            )
            return
        }
        if e.type == atoms[._NET_ACTIVE_WINDOW] {
            handleNetActiveWindow(e.window)
            return
        }
        if e.type == atoms[._NET_CLOSE_WINDOW] {
            handleNetCloseWindow(e.window)
            return
        }
        if e.type == atoms[._NET_WM_STATE] {
            unsafe handleNetWmState(ev)
            return
        }
        if e.type == atoms[._NET_WM_MOVERESIZE], e.format == 32 {
            handleMoveResize(e.window, direction: unsafe e.data.data32.2)
        }
    }

    /// A client whose user pressed the titlebar or edge it draws itself asks
    /// for the window to follow the pointer. The directions by keyboard are
    /// not offered, and a drag ends with its press, not on request.
    private func handleMoveResize(_ window: xcb_window_t, direction: UInt32) {
        guard let surface = windowMap[window], surface.routerWindowID != 0 else { return }
        let edges: [ResizeEdges] = [
            [.top, .left], .top, [.top, .right], .right, [.bottom, .right], .bottom,
            [.bottom, .left], .left, [],
        ]
        guard direction < edges.count else { return }
        driver.beginMoveResize(windowID: surface.routerWindowID, edges: edges[Int(direction)])
    }

    private func onSurfaceSerial(_ window: xcb_window_t, _ serial: UInt64) {
        guard let surface = windowMap[window] else { return }
        if let ticket = pairings.register(surface, serial: serial) {
            associateRouter(surface, ticket)
        }
    }

    private func handleNetActiveWindow(_ window: xcb_window_t) {
        guard let surface = windowMap[window], surface.routerWindowID != 0 else { return }
        driver.activateWindow(windowID: surface.routerWindowID)
    }

    private func handleNetCloseWindow(_ window: xcb_window_t) {
        guard let surface = windowMap[window] else { return }
        closeWindow(surface)
    }

    private func handleNetWmState(_ ev: UnsafeMutablePointer<xcb_client_message_event_t>) {
        guard unsafe ev.pointee.format == 32 else { return }
        guard let surface = unsafe windowMap[ev.pointee.window],
            surface.routerWindowID != 0
        else { return }
        let d = unsafe ev.pointee.data.data32
        let stateMask = netStateMask(for: [d.1, d.2], atoms)
        let plan = driver.policy.xwaylandHandleStateRequest(
            XwaylandStateRequest(
                windowID: surface.routerWindowID, action: d.0,
                stateMask: stateMask.rawValue, sourceIndication: d.3))
        if !plan.handled {
            syncWindowNetState(surface)
            return
        }
        if plan.requestConfigure {
            driver.applyStateConfigure(windowID: surface.routerWindowID, request: nil)
        }
        if plan.raise { driver.raiseWindow(windowID: surface.routerWindowID) }
        if plan.activate {
            driver.activateWindow(windowID: surface.routerWindowID)
        }
        writeNetWmStateMask(io, atoms, surface, plan.netState)
    }

    // ── focus / close / state writeback ──────────────────────────────────────────

    func setFocus(_ surface: XwaylandSurface) {
        guard surface.routerWindowID != 0 else { return }
        applyFocusPlan(
            driver.policy.xwaylandFocusPlan(windowID: surface.routerWindowID))
    }

    func clearFocus() {
        applyFocusPlan(driver.policy.xwaylandClearFocusPlan())
    }

    /// The seat's keyboard focus moved to the model window `windowID`, or to
    /// no window. The X server routes keys by its own input focus, which
    /// follows the seat's: to the X window that took it, and to no window
    /// when another client's surface did.
    package func keyboardFocusMoved(toWindow windowID: UInt64?) {
        if let windowID,
            let surface = windowMap.values.first(where: { $0.routerWindowID == windowID })
        {
            setFocus(surface)
        } else if driver.policy.activeXwaylandXID() != 0 {
            clearFocus()
        }
    }

    private func applyFocusPlan(_ plan: XwaylandFocusPlan) {
        if plan.actions & UInt32(xwaylandFocusDenied) != 0 {
            if plan.focusedX11Window != 0, plan.deniedSyncState != 0,
                let focused = windowMap[xcb_window_t(truncatingIfNeeded: plan.focusedX11Window)]
            {
                writeNetWmStateMask(
                    io, atoms, focused,
                    XwaylandNetState(rawValue: plan.deniedSyncState))
            }
            return
        }
        let inputFocusParent: UInt8 = 2
        if plan.actions & UInt32(xwaylandFocusClear) != 0 {
            unsafe io.write { _ = unsafe xcb_set_input_focus($0, 0, 0, 0) }
        }
        if plan.actions & UInt32(xwaylandFocusSetInput) != 0, plan.focusedX11Window != 0 {
            let window = xcb_window_t(truncatingIfNeeded: plan.focusedX11Window)
            unsafe io.write { _ = unsafe xcb_set_input_focus($0, inputFocusParent, window, 0) }
        }
        if plan.actions & UInt32(xwaylandFocusTakeFocus) != 0, plan.focusedX11Window != 0 {
            sendTakeFocus(xcb_window_t(truncatingIfNeeded: plan.focusedX11Window))
        }
        let active: [UInt32] = [UInt32(truncatingIfNeeded: plan.activeX11Window)]
        writeCardinals(
            rootWindow, atoms[._NET_ACTIVE_WINDOW],
            xcb_atom_t(XCB_ATOM_WINDOW.rawValue), active)
        if plan.previousX11Window != 0, plan.previousX11Window != plan.focusedX11Window,
            let old = windowMap[xcb_window_t(truncatingIfNeeded: plan.previousX11Window)]
        {
            syncWindowNetState(old)
        }
        if plan.focusedX11Window != 0,
            let new = windowMap[xcb_window_t(truncatingIfNeeded: plan.focusedX11Window)]
        {
            syncWindowNetState(new)
        }
        refreshClientLists()
    }

    package func requestClose(windowID: UInt64) {
        guard windowID != 0,
            let surface = windowMap.values.first(where: { $0.routerWindowID == windowID })
        else { return }
        closeWindow(surface)
    }

    /// A desktop action has already passed policy. Configure the same managed
    /// window for `request`, or for the state asked of it, and publish the
    /// resulting EWMH state without requesting focus. Returns whether that
    /// changed anything.
    @discardableResult
    package func configureState(windowID: UInt64, request: ConfigureRequest? = nil) -> Bool {
        guard windowID != 0,
            let surface = windowMap.values.first(where: { $0.routerWindowID == windowID })
        else { return false }
        defer { syncWindowNetState(surface) }
        return driver.applyStateConfigure(windowID: windowID, request: request)
    }

    func closeWindow(_ surface: XwaylandSurface) {
        guard surface.routerWindowID != 0 else { return }
        switch driver.policy.xwaylandClosePlan(windowID: surface.routerWindowID).action
        {
        case UInt32(xwaylandCloseDeleteWindow): sendDeleteWindow(surface.windowID)
        case UInt32(xwaylandCloseDestroy):
            unsafe io.write { [window = surface.windowID] in _ = unsafe xcb_kill_client($0, window)
            }
        default: break
        }
    }

    func syncWindowNetState(_ surface: XwaylandSurface) {
        guard surface.routerWindowID != 0 else { return }
        let mask = driver.policy.xwaylandNetStateSnapshot(
            windowID: surface.routerWindowID)
        writeNetWmStateMask(io, atoms, surface, mask)
    }

    // ── outbound configure (reverse crossing target) ─────────────────────────────

    private func configureWindowRaw(
        _ window: xcb_window_t, _ x: Int16, _ y: Int16, _ w: UInt16, _ h: UInt16
    ) {
        let values: [UInt32] = [
            UInt32(bitPattern: Int32(x)), UInt32(bitPattern: Int32(y)), UInt32(w), UInt32(h),
        ]
        let mask: UInt16 = 1 | 2 | 4 | 8  // X | Y | WIDTH | HEIGHT
        unsafe io.write { conn in
            values.withUnsafeBytes { raw in
                _ = unsafe xcb_configure_window(
                    conn, window, mask, raw.baseAddress)
            }
        }
    }

    /// Tell an X window where and how big to be. Sends a _NET_WM_SYNC_REQUEST
    /// first if its client supports it.
    package func configureWindow(
        _ windowID: UInt32, x: Int, y: Int, width: Int, height: Int
    ) {
        guard let surface = windowMap[windowID] else { return }
        surface.width = UInt16(clamping: max(1, width))
        surface.height = UInt16(clamping: max(1, height))
        if surface.protocols.syncRequest, surface.syncCounter != 0 {
            surface.pendingSyncValue += 1
            sendSyncRequest(surface.windowID, surface.pendingSyncValue)
        }
        moveWindow(windowID, x: x, y: y)
    }

    /// Tell an X window where it is, at the size it has.
    package func moveWindow(_ windowID: UInt32, x: Int, y: Int) {
        guard let surface = windowMap[windowID] else { return }
        surface.x = Int16(clamping: x)
        surface.y = Int16(clamping: y)
        configureWindowRaw(windowID, surface.x, surface.y, surface.width, surface.height)
    }

    /// What `windowID`'s client asks of its size.
    package func sizeHints(of windowID: UInt32) -> SizeHints {
        windowMap[windowID]?.sizeHints ?? SizeHints()
    }

    // ── ClientMessage senders ────────────────────────────────────────────────────

    private func sendClientMessage32(
        _ window: xcb_window_t, type: xcb_atom_t, _ d0: UInt32, _ d1: UInt32, _ d2: UInt32,
        _ d3: UInt32
    ) {
        unsafe io.write { conn in
            var ev = xcb_client_message_event_t()
            ev.response_type = UInt8(XCB_CLIENT_MESSAGE)
            ev.format = 32
            ev.window = window
            ev.type = type
            unsafe ev.data.data32 = (d0, d1, d2, d3, 0)
            withUnsafeBytes(of: &ev) { raw in
                _ = unsafe xcb_send_event(
                    conn, 0, window, 0,
                    raw.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
        }
    }

    private func sendSyncRequest(_ window: xcb_window_t, _ value: Int64) {
        let v = UInt64(bitPattern: value)
        sendClientMessage32(
            window, type: atoms[.WM_PROTOCOLS],
            atoms[._NET_WM_SYNC_REQUEST], 0,
            UInt32(truncatingIfNeeded: v), UInt32(truncatingIfNeeded: v >> 32))
    }

    private func sendTakeFocus(_ window: xcb_window_t) {
        sendClientMessage32(window, type: atoms[.WM_PROTOCOLS], atoms[.WM_TAKE_FOCUS], 0, 0, 0)
    }

    private func sendDeleteWindow(_ window: xcb_window_t) {
        sendClientMessage32(window, type: atoms[.WM_PROTOCOLS], atoms[.WM_DELETE_WINDOW], 0, 0, 0)
    }

    // ── pairing / model lifecycle ────────────────────────────────────────────────

    private func destroyPairedWindow(_ surface: XwaylandSurface) {
        guard surface.routerWindowID != 0 else { return }
        driver.destroy(windowID: surface.routerWindowID)
    }

    /// Promote a paired X11 window + router surface (by object id) to a model Window.
    private func associateRouter(_ surface: XwaylandSurface, _ ticket: SurfaceTicket) {
        let handle =
            driver.createWindow(
                ticket: ticket,
                x11WindowID: UInt64(surface.windowID), overrideRedirect: surface.overrideRedirect,
                x: Int32(surface.x), y: Int32(surface.y),
                w: UInt32(max(1, Int(surface.width))), h: UInt32(max(1, Int(surface.height))))
        guard handle != 0 else {
            xwmLog(
                "router xwayland window creation failed for win=0x\(String(surface.windowID, radix: 16))"
            )
            return
        }
        surface.routerWindowID = handle
        syncMetadata(handle, surface)
        // The X server gives a window its surface once the window is mapped,
        // so the pairing usually follows the map: the window shows from here.
        if surface.x11Mapped {
            showPaired(surface)
            syncWindowNetState(surface)
        }
        refreshClientLists()
    }

    package func register(_ ticket: SurfaceTicket) {
        if let surface = pairings.register(ticket) {
            associateRouter(surface, ticket)
        }
    }

    package func withdraw(_ ticket: SurfaceTicket) {
        guard let surface = pairings.remove(ticket) else { return }
        destroyPairedWindow(surface)
        surface.routerWindowID = 0
        refreshClientLists()
    }

    private func dissociate(_ surface: XwaylandSurface) {
        pairings.remove(surface)
        surface.routerWindowID = 0
    }

    private func syncMetadata(_ windowID: UInt64, _ surface: XwaylandSurface) {
        let wm = driver.policy
        if let title = surface.title { wm.xwaylandSetTitle(windowID: windowID, title: title) }
        if let cls = surface.className {
            wm.xwaylandSetClass(
                windowID: windowID, windowClass: cls, instance: surface.instance ?? "")
        }
        wm.xwaylandApplyMetadata(
            windowID: windowID,
            metadata: XwaylandWindowMetadata(
                x11WindowID: UInt64(surface.windowID),
                transientForX11: UInt64(surface.transientFor ?? 0),
                windowTypeMask: windowTypeMask(for: surface.windowTypes, atoms).rawValue,
                netStateMask: netStateMask(for: surface.states, atoms).rawValue,
                protocolMask: protocolMask(surface.protocols).rawValue,
                pid: surface.pid ?? 0,
                userTime: surface.userTime,
                overrideRedirect: surface.overrideRedirect,
                inputHint: surface.hints.input,
                urgent: surface.hints.urgent,
                decorationsOff: surface.decorationsOff))
    }

    // ── small property helpers ───────────────────────────────────────────────────

    private func writeCardinals(
        _ window: xcb_window_t, _ property: xcb_atom_t, _ type: xcb_atom_t, _ values: [UInt32]
    ) {
        unsafe io.write { conn in
            values.withUnsafeBytes { raw in
                _ = unsafe xcb_change_property(
                    conn, UInt8(XCB_PROP_MODE_REPLACE.rawValue), window, property, type, 32,
                    UInt32(values.count), raw.baseAddress)
            }
        }
    }
}
