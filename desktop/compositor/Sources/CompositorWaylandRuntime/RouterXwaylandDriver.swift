// Bind X11 window lifetimes to live router surfaces. The scene and
// transaction owners are shared with xdg toplevels.

internal import CompositorServer
internal import CompositorWindowManager
import CompositorXwayland
internal import Layers

@MainActor
final class RouterXwaylandDriver {
    private let model: RouterModel
    private var windowManager: WindowManager { model.windowManager }
    private var server: BitmeadowCompositorServer { model.server }
    private let seatDriver: RouterSeatDriver
    private let compositor: WlCompositor
    private let feeder: SceneFeeder?
    private let sceneDriver: RouterSurfaceSceneDriver
    private let windowDriver: RouterWindowDriver
    /// The running Xwayland integration, attached once it is brought up.
    weak var xwaylandHost: XwaylandHost?

    private var coordinates: XwaylandCoordinates { compositor.xwayland }

    /// An X window the desktop shows.
    private struct Peer {
        let id: UInt32
        /// Its client places it, as with a menu.
        let overrideRedirect: Bool
        /// Where the X server was last told its content is; nil before.
        var x: Int?
        var y: Int?
        /// Where on the desktop its client put it, until it is placed.
        var asked: (x: Double, y: Double)?
    }
    /// By model window id.
    private var peers: [UInt64: Peer] = [:]
    /// The open menus that were given a press made off them.
    private var menusPressedOff: Set<UInt64> = []
    /// The scale the X windows were last sized for.
    private var sizedForScale = 1.0

    init(
        seatDriver: RouterSeatDriver,
        compositor: WlCompositor,
        feeder: SceneFeeder? = nil,
        sceneDriver: RouterSurfaceSceneDriver,
        windowDriver: RouterWindowDriver,
        model: RouterModel
    ) {
        self.model = model
        self.windowDriver = windowDriver
        self.seatDriver = seatDriver
        self.compositor = compositor
        self.feeder = feeder
        self.sceneDriver = sceneDriver
    }

    /// Create the model window for a freshly-paired X11 window, bound to its router
    /// surface (`ticket`). Returns the model window id (0 on failure). The
    /// window starts unmapped at the X-requested geometry; `setMapped` authors the
    /// scene and takes focus once the XWM maps it.
    func createWindow(
        ticket: SurfaceTicket, x11WindowID: UInt64, overrideRedirect: Bool,
        x: Int32, y: Int32, w: UInt32, h: UInt32
    ) -> UInt64 {
        let surfaceObjectId = ticket.objectID
        guard surfaceObjectId != 0,
            compositor.surface(id: surfaceObjectId)?.xwaylandAssociation?.ticket === ticket,
            server.windows.window(bySurfaceObjectId: surfaceObjectId) == nil
        else { return 0 }
        let wm = windowManager
        let windowID = wm.xwaylandCreated(
            x11WindowID: x11WindowID, overrideRedirect: overrideRedirect, wantsKeyboardFocus: true)
        guard let window = wm.server.window(id: windowID) else { return 0 }
        window.surfaceObjectId = surfaceObjectId
        // Override-redirect windows (menus, tooltips, DnD) keep client-owned placement
        // and carry no compositor chrome; managed toplevels are server-side decorated.
        window.styleMask = overrideRedirect ? .borderless : .titledResizable
        peers[windowID] = Peer(
            id: UInt32(truncatingIfNeeded: x11WindowID), overrideRedirect: overrideRedirect)
        takeGeometry(window, x: x, y: y, w: w, h: h)
        return windowID
    }

    /// An X client moved or sized a window it places itself. One that shows
    /// takes a new size from the content drawn at it.
    func applyGeometry(windowID: UInt64, x: Int32, y: Int32, w: UInt32, h: UInt32) {
        guard let window = server.window(id: windowID) else { return }
        guard window.mapped else {
            takeGeometry(window, x: x, y: y, w: w, h: h)
            return
        }
        let previous = window.frame
        let origin = (x: coordinates.points(Int(x)), y: coordinates.points(Int(y)))
        guard origin != (previous.x, previous.y) else { return }
        window.setFrame(
            WindowRect(
                x: origin.x, y: origin.y, width: previous.width, height: previous.height),
            motion: .follow)
        assignOutput(window)
        RenderBridge.requestFrame(
            server: server, forWindowID: windowID, includingPreviousRect: previous)
    }

    /// Put the frame's corner where the X client put its window's, around
    /// content of the size it asked for.
    private func takeGeometry(_ window: Window, x: Int32, y: Int32, w: UInt32, h: UInt32) {
        let asked = coordinates.points(
            XPixelRect(x: Int(x), y: Int(y), width: Int(max(1, w)), height: Int(max(1, h))))
        peers[window.id]?.asked = (asked.x, asked.y)
        window.committedLogicalSize = RenderSize(w: asked.width, h: asked.height)
        let insets = window.chromeInsets
        window.setFrame(
            WindowRect(
                x: asked.x, y: asked.y, width: asked.width + insets.horizontal,
                height: asked.height + insets.vertical),
            motion: .follow)
        assignOutput(window)
    }

    /// The whole X pixels nearest to the content of `window` in `frame`.
    private func pixels(
        of window: Window, in frame: WindowRect, fullscreen: Bool? = nil
    ) -> XPixelRect {
        coordinates.pixels(
            window.contentRect(
                forFrameRect: frame, fullscreen: fullscreen ?? window.activeFullscreen))
    }

    /// The frame of `window` around content at `pixels`.
    private func frame(
        of window: Window, around pixels: XPixelRect, fullscreen: Bool? = nil
    ) -> WindowRect {
        let content = coordinates.points(pixels)
        let insets = WindowFrameView(
            styleMask: window.styleMask, fullscreen: fullscreen ?? window.activeFullscreen
        ).contentInsets
        return WindowRect(
            x: content.x - insets.left, y: content.y - insets.top,
            width: content.width + insets.horizontal, height: content.height + insets.vertical)
    }

    /// Put each window the desktop places on whole X pixels, and tell the X
    /// server where it is. X clients place their menus by that, and an X
    /// pixel is where such a menu meets its window.
    func placeWindows() {
        for (windowID, peer) in peers where !peer.overrideRedirect {
            guard let window = server.window(id: windowID), window.mapped,
                !model.transactions.hasEntry(windowID)
            else { continue }
            place(window)
        }
    }

    private func place(_ window: Window) {
        guard var peer = peers[window.id] else { return }
        let content = pixels(of: window, in: window.frame)
        let aligned = frame(of: window, around: content)
        if abs(aligned.x - window.frame.x) > XwaylandCoordinates.tolerance
            || abs(aligned.y - window.frame.y) > XwaylandCoordinates.tolerance
        {
            window.setFrame(
                WindowRect(
                    x: aligned.x, y: aligned.y, width: window.frame.width,
                    height: window.frame.height),
                motion: .follow)
        }
        guard peer.x != content.x || peer.y != content.y, let xwm = xwaylandHost?.xwm else {
            return
        }
        peer.x = content.x
        peer.y = content.y
        peers[window.id] = peer
        xwm.moveWindow(peer.id, x: content.x, y: content.y)
    }

    /// Ask for `window`'s content at `pixels`, in a layout transaction that
    /// its commit at that size completes.
    private func configure(
        _ window: Window, to pixels: XPixelRect, frame: WindowRect, animated: Bool = false,
        interactive: Bool = false
    ) {
        windowDriver.recordTransaction(
            window: window, target: frame, animated: animated,
            wait: .x11(width: UInt32(pixels.width), height: UInt32(pixels.height)),
            interactive: interactive)
        tell(window, pixels)
    }

    private func tell(_ window: Window, _ pixels: XPixelRect) {
        guard let peer = peers[window.id] else { return }
        peers[window.id]?.x = pixels.x
        peers[window.id]?.y = pixels.y
        xwaylandHost?.xwm?.configureWindow(
            peer.id, x: pixels.x, y: pixels.y, width: pixels.width, height: pixels.height)
    }

    /// Size `window` toward the frame `target`, as its edges are dragged, to
    /// the nearest size its client draws at. An edge that stays where it is
    /// keeps its place.
    func resize(windowID: UInt64, to target: WindowRect, interactive: Bool) {
        guard let window = server.window(id: windowID), window.mapped,
            let peer = peers[windowID], !peer.overrideRedirect, let xwm = xwaylandHost?.xwm
        else { return }
        var content = pixels(of: window, in: target)
        let now = pixels(of: window, in: window.frame)
        // Where the near edge is dragged, the far one is the window's own.
        let maxX = content.x != now.x ? now.x + now.width : nil
        let maxY = content.y != now.y ? now.y + now.height : nil
        let size = xwm.sizeHints(of: peer.id).nearestSize(
            maxX.map { $0 - content.x } ?? content.width,
            maxY.map { $0 - content.y } ?? content.height)
        content.width = size.width
        content.height = size.height
        if let maxX { content.x = maxX - content.width }
        if let maxY { content.y = maxY - content.height }
        guard content != now || model.transactions.hasEntry(windowID) else { return }
        configure(
            window, to: content, frame: frame(of: window, around: content),
            interactive: interactive)
    }

    /// Give a managed window that is about to map its first place on the
    /// desktop, as a native toplevel gets at its first map: centered over its
    /// mapped parent, or on its output's usable area. One its client
    /// `positioned` opens there, by that gravity and within reach. The X
    /// window is told where its content now is.
    func placeForFirstMap(windowID: UInt64, positioned: WindowGravity?) {
        guard let window = server.window(id: windowID), !window.mapped else { return }
        let content = window.committedLogicalSize
        if let asked = peers[windowID]?.asked, let positioned {
            let insets = window.chromeInsets
            let offset = positioned.frameOffset(
                top: insets.top, left: insets.left, bottom: insets.bottom, right: insets.right)
            window.setFrame(
                WindowRect(
                    x: asked.x + offset.x, y: asked.y + offset.y, width: window.frame.width,
                    height: window.frame.height))
        }
        peers[windowID]?.asked = nil
        guard
            let rect = positioned != nil
                ? windowManager.constrainedFirstMapRect(windowID: windowID)
                : windowManager.centeredFirstMapRect(
                    windowID: windowID, contentWidth: content.w, contentHeight: content.h,
                    returns: true)
        else { return }
        let frame = window.frame
        window.setFrame(WindowRect(x: rect.x, y: rect.y, width: frame.width, height: frame.height))
        assignOutput(window)
        place(window)
    }

    /// Size a managed window that just mapped as a native toplevel is at its
    /// first map: to the fullscreen or maximized state its client asked for
    /// beforehand, or, larger than its output's work area, to fit that unless
    /// its user chose the size. An X client learns no bounds before it sizes
    /// itself, so the fit is the window manager's configure: to the largest
    /// size within the work area that `hints` allow, in a layout transaction
    /// the client's commit at that size completes.
    func sizeForFirstMap(windowID: UInt64, hints: SizeHints) {
        let wm = windowManager
        guard let window = server.window(id: windowID), window.mapped else { return }
        if window.requestedFullscreen || window.requestedMaximized {
            applyStateConfigure(windowID: windowID, request: nil, animated: false)
            return
        }
        guard !hints.userSize, let fitted = wm.fittedFirstMapRect(windowID: windowID)
        else { return }
        let bounds = window.contentRect(forFrameRect: fitted)
        let now = pixels(of: window, in: window.frame)
        // Whole X pixels within the work area, not the nearest to it.
        let size = hints.largestSize(
            within: coordinates.pixelsWithin(bounds.width),
            coordinates.pixelsWithin(bounds.height))
        var content = coordinates.pixels(bounds)
        content.width = size.width
        content.height = size.height
        guard content.width != now.width || content.height != now.height else { return }
        configure(window, to: content, frame: frame(of: window, around: content))
    }

    /// Map or unmap the model window. On map: author the scene at the current frame,
    /// flip `mapped`, and take keyboard focus. On unmap: hide it (`mapped` false) and
    /// tear the scene down. The X-side MapNotify/UnmapNotify drives this.
    func setMapped(windowID: UInt64, mapped: Bool) {
        let wm = windowManager
        guard let window = wm.server.window(id: windowID), window.surfaceObjectId != 0 else {
            return
        }
        let surfaceId = UInt32(window.surfaceObjectId)
        if mapped {
            guard !window.mapped else { return }
            window.mapped = true
            let rect = window.frame
            sceneDriver.mapRootSurface(
                surfaceID: surfaceId,
                x: rect.x,
                y: rect.y,
                width: rect.width,
                height: rect.height)
            if wm.canActivate(windowID: windowID), wm.shouldFocusOnMap(windowID: windowID) {
                seatDriver.setKeyboardFocus(toSurfaceId: surfaceId)
            } else if !keyWindowIsX11,
                wm.xwaylandRole(windowID: windowID)?.needsKeyboardToGrab == true
            {
                seatDriver.setKeyboardFocus(toSurfaceId: surfaceId)
            }
            RenderBridge.requestFrame(
                server: server,
                forWindowID: windowID)
        } else {
            guard window.mapped else { return }
            if feeder?.windowClosed(window) != true {
                feeder?.windowUnmapped(surfaceID: surfaceId)
            }
            model.transactions.cancel(windowID)
            window.mapped = false
            menusPressedOff.remove(windowID)
            seatDriver.surfaceUnmapped(surfaceId: surfaceId)
            RenderBridge.requestFrame(
                server: server,
                forWindowID: windowID)
        }
    }

    private var keyWindowIsX11: Bool {
        server.windows.window(bySurfaceObjectId: seatDriver.focusedSurfaceId)?.source == .xwayland
    }

    /// The surface of the menu an X client has open that takes a press made on
    /// none of the X windows. The X server reports to a menu's grab only what
    /// the seat reports to an X window, so the menu's own surface is given the
    /// press, off its edge, and its client closes it. One that stays open after
    /// that is no menu in the way of the desktop.
    func menuTakingPress() -> UInt64? {
        guard keyWindowIsX11,
            let menu = server.windows.windowsFrontToBack.first(where: {
                $0.eligibleForInput() && $0.surfaceObjectId != 0
                    && windowManager.xwaylandRole(windowID: $0.id)?.isMenu == true
                    && !menusPressedOff.contains($0.id)
            })
        else { return nil }
        menusPressedOff.insert(menu.id)
        return UInt64(menu.surfaceObjectId)
    }

    /// Tear the model window + scene down on X11 DestroyNotify / surface destruction.
    func destroy(windowID: UInt64) {
        let wm = windowManager
        guard let window = wm.server.window(id: windowID) else { return }
        // The window leaves the model at once; its scene departs.
        if window.surfaceObjectId != 0 {
            let surfaceId = UInt32(window.surfaceObjectId)
            if feeder?.windowClosed(window) != true {
                feeder?.windowUnmapped(surfaceID: surfaceId)
            }
            window.mapped = false
            seatDriver.surfaceUnmapped(surfaceId: surfaceId)
        }
        model.transactions.cancel(windowID)
        peers[windowID] = nil
        menusPressedOff.remove(windowID)
        wm.xwaylandDestroyed(windowID: windowID)
        wm.server.destroyWindow(id: windowID)
    }

    /// Apply `request`, such as a tile, or an EWMH fullscreen/maximize
    /// transition to the shared window model and immediately issue the
    /// corresponding X ConfigureWindow. X11 has no xdg-style configure
    /// serial/ack; the WM configure is authoritative.
    @discardableResult
    func applyStateConfigure(windowID: UInt64, request: ConfigureRequest?) -> Bool {
        applyStateConfigure(windowID: windowID, request: request, animated: true)
    }

    @discardableResult
    private func applyStateConfigure(
        windowID: UInt64, request: ConfigureRequest?, animated: Bool
    ) -> Bool {
        let wm = windowManager
        guard let window = wm.server.window(id: windowID),
            let plan = wm.planConfigure(
                request
                    ?? ConfigureRequest(
                        windowID: windowID, reason: .xwaylandStateRequest,
                        activated: wm.server.windows.focusedWindow?.id == windowID,
                        tileEdges: window.tileEdges)),
            plan.shouldConfigure
        else { return false }
        window.activeMaximized = plan.activeMaximized
        window.activeFullscreen = plan.activeFullscreen
        window.specialOutputID = plan.specialOutputID
        if let outputID = plan.layoutOutputID {
            window.currentOutputID = outputID
            window.preferredOutputID = outputID
        }
        var target = plan.targetRect
        // Planned in whole points, which can reach a pixel past an output's
        // edge. An X client can end exactly on it.
        if plan.activeFullscreen || plan.activeMaximized,
            let output = window.currentOutputID.flatMap({ server.layout.display(id: $0) })
        {
            target.width = min(target.width, output.logicalRect.maxX - target.x)
            target.height = min(target.height, output.logicalRect.maxY - target.y)
        }
        let content = pixels(of: window, in: target)
        target = frame(of: window, around: content)
        // The same layout transaction as a Wayland window's: it is ready at the
        // X client's first commit at the new size.
        if window.mapped {
            configure(
                window, to: content, frame: target,
                animated: animated && plan.shouldPresent && plan.animates)
        } else {
            window.setFrame(target)
            tell(window, content)
        }
        RenderBridge.requestFrame(
            server: server,
            forWindowID: windowID)
        return true
    }

    /// Only a press the window's client holds moves or sizes it, as a native
    /// client's request quotes the press it answers.
    func beginMoveResize(windowID: UInt64, edges: ResizeEdges) {
        guard windowManager.allowsWindowRequest(windowID, from: .xwayland),
            !model.sessionLockGate.isActive(),
            let window = server.window(id: windowID), window.surfaceObjectId != 0,
            server.seatFocus.buttonCount > 0
                && server.seatFocus.pointerSurfaceID == UInt64(window.surfaceObjectId)
                || windowDriver.input?.contact(inWindow: windowID) != nil
        else { return }
        if edges.isEmpty {
            windowDriver.input?.beginInteractiveMove(windowID: windowID)
        } else {
            windowDriver.input?.beginInteractiveResize(windowID: windowID, edges: edges.rawValue)
        }
    }

    /// EWMH activation uses the same family raise, model focus, and wl_keyboard
    /// focus transition as native click-to-focus. Any X client can ask, with
    /// nothing to show that its user did, so a window that does not show stays
    /// where it is and the request switches no workspace.
    func activateWindow(windowID: UInt64) {
        guard let window = server.window(id: windowID), window.source == .xwayland,
            window.eligibleForInput()
        else { return }
        windowDriver.activate(surfaceId: window.surfaceObjectId)
        RenderBridge.requestFrame(
            server: server,
            forWindowID: windowID)
    }

    func raiseWindow(windowID: UInt64) {
        guard !model.sessionLockGate.isActive(), server.windows.raise(id: windowID) else { return }
        RenderBridge.requestFrame(
            server: server,
            forWindowID: windowID)
    }

    /// Replan X11 windows whose geometry is output-relative after a mode, scale,
    /// placement, or membership change. Where the X scale changed, every other
    /// window keeps its size in points, which is another number of X pixels.
    func outputTopologyChanged() {
        let rescaled = coordinates.scale != sizedForScale
        sizedForScale = coordinates.scale
        for window in server.windows.windows where window.source == .xwayland && window.mapped {
            if window.requestedFullscreen || window.activeFullscreen
                || window.requestedMaximized || window.activeMaximized
            {
                applyStateConfigure(windowID: window.id, request: nil)
            } else if rescaled {
                tell(window, pixels(of: window, in: window.frame))
            }
        }
    }

    private func assignOutput(_ window: Window) {
        let frame = window.frame
        let outputID = server.displayOutputForPoint(
            x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
        guard outputID != 0,
            window.currentOutputID != outputID
        else { return }
        window.currentOutputID = outputID
        window.preferredOutputID = outputID
    }
}

extension RouterXwaylandDriver: XwaylandWindowDriver {
    var policy: any XwaylandPolicy { windowManager }

    var pointerIsOverX11Window: Bool {
        server.windows.window(
            bySurfaceObjectId: UInt32(truncatingIfNeeded: server.seatFocus.pointerSurfaceID))?
            .source == .xwayland
    }

    var pressIsOnX11Window: Bool {
        server.seatFocus.buttonCount > 0 && pointerIsOverX11Window
    }

    func updateCursor(_ cursor: XCursor) {
        // X clients are told to draw cursors at this scale (`Xcursor.size`).
        server.cursor.setImage(
            CursorImage(
                pixels: cursor.pixels, width: UInt32(cursor.width), height: UInt32(cursor.height),
                hotPixelX: UInt32(cursor.hotX), hotPixelY: UInt32(cursor.hotY),
                scale: coordinates.scale))
        server.updateCursor()
    }

    var pixelsPerPoint: Double { coordinates.scale }

    func desktopBounds() -> (x: Double, y: Double, w: Double, h: Double) {
        guard let bounds = server.layout.desktopBounds() else { return (0, 0, 0, 0) }
        let scale = coordinates.scale
        return (bounds.x * scale, bounds.y * scale, bounds.width * scale, bounds.height * scale)
    }

    func desktopWorkarea() -> (
        x: Double, y: Double, w: Double, h: Double
    ) {
        let layout = server.layout
        guard !layout.displays.isEmpty else {
            return desktopBounds()
        }
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        for display in layout.displays {
            let frame = display.logicalRect
            let zones =
                windowManager.layerShellPolicy
                .recalcZones(outputID: display.id)
                ?? LayerExclusiveZones()
            let x = frame.x + Double(zones.left)
            let y = frame.y + Double(zones.top)
            let right = frame.maxX - Double(zones.right)
            let bottom = frame.maxY - Double(zones.bottom)
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, right)
            maxY = max(maxY, bottom)
        }
        let scale = coordinates.scale
        return (
            minX * scale, minY * scale,
            max(0, maxX - minX) * scale,
            max(0, maxY - minY) * scale
        )
    }
}
