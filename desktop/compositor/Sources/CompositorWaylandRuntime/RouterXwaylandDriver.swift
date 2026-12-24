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
    private var server: NucleusCompositorServer { model.server }
    private let seatDriver: RouterSeatDriver
    private let compositor: WlCompositor
    private let feeder: SceneFeeder?
    private let sceneDriver: RouterSurfaceSceneDriver
    private let windowDriver: RouterWindowDriver
    /// The running Xwayland integration, attached once it is brought up.
    weak var xwaylandHost: XwaylandHost?

    /// model window id → X11 window id, for the reverse configure crossing.
    private var x11ByWindow: [UInt64: UInt64] = [:]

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
        let cw = UInt32(max(1, w))
        let ch = UInt32(max(1, h))
        window.committedLogicalSize = RenderSize(w: Double(cw), h: Double(ch))
        let insets = window.chromeInsets
        let fw = UInt32(max(1, Double(cw) + insets.horizontal))
        let fh = UInt32(max(1, Double(ch) + insets.vertical))
        window.setFrame(WindowRect(x: Double(x), y: Double(y), width: fw, height: fh))
        assignOutput(
            window,
            centerX: Double(x) + Double(fw) * 0.5,
            centerY: Double(y) + Double(fh) * 0.5)
        x11ByWindow[windowID] = x11WindowID
        return windowID
    }

    /// Apply an X-imposed geometry (client-requested for override-redirect; the
    /// XWM's authoritative rect for managed windows) to the model window. A
    /// window with a layout transaction keeps its frame until the transaction
    /// applies, when the X client commits at the new size; any other takes
    /// the geometry as its frame.
    func applyGeometry(windowID: UInt64, x: Int32, y: Int32, w: UInt32, h: UInt32) {
        guard let window = server.window(id: windowID) else { return }
        let previousRect = window.frame
        let cw = UInt32(max(1, w))
        let ch = UInt32(max(1, h))
        window.committedLogicalSize = RenderSize(w: Double(cw), h: Double(ch))
        guard !model.transactions.hasEntry(windowID) else { return }
        let insets = window.chromeInsets
        let fw = UInt32(max(1, Double(cw) + insets.horizontal))
        let fh = UInt32(max(1, Double(ch) + insets.vertical))
        window.setFrame(
            WindowRect(x: Double(x), y: Double(y), width: fw, height: fh), motion: .follow)
        assignOutput(
            window,
            centerX: Double(x) + Double(fw) * 0.5,
            centerY: Double(y) + Double(fh) * 0.5)
        if window.mapped {
            RenderBridge.requestFrame(
                server: server,
                forWindowID: windowID,
                includingPreviousRect: previousRect)
        }
    }

    /// Give a managed window that is about to map its first place on the
    /// desktop, as a native toplevel gets at its first map: centered over its
    /// mapped parent, or on its output's usable area. The X window is told
    /// where its content now is.
    func placeForFirstMap(windowID: UInt64) {
        guard let window = server.window(id: windowID), !window.mapped else { return }
        let content = window.committedLogicalSize
        guard
            let rect = windowManager.centeredFirstMapRect(
                windowID: windowID,
                contentWidth: UInt32(max(1, content.w.rounded())),
                contentHeight: UInt32(max(1, content.h.rounded())))
        else { return }
        let frame = window.frame
        window.setFrame(WindowRect(x: rect.x, y: rect.y, width: frame.width, height: frame.height))
        assignOutput(
            window,
            centerX: rect.x + Double(frame.width) * 0.5,
            centerY: rect.y + Double(frame.height) * 0.5)
        configureToX(windowID: windowID)
    }

    /// Size a managed window that mapped larger than its output's work area
    /// to fit it, as a native toplevel is at its first map. An X client
    /// learns no bounds before it sizes itself, so the fit is the window
    /// manager's configure: to the largest size within the work area that
    /// `hints` allow, in a layout transaction the client's commit at that
    /// size completes.
    func fitToWorkArea(windowID: UInt64, hints: SizeHints) {
        let wm = windowManager
        guard let window = server.window(id: windowID), window.mapped,
            let fitted = wm.fittedFirstMapRect(windowID: windowID)
        else { return }
        let content = window.contentRect(forFrameRect: fitted)
        let size = hints.largestSize(within: content.width, content.height)
        let target = window.frameRect(
            forContentRect: WindowRect(
                x: content.x, y: content.y, width: size.width, height: size.height))
        let frame = window.frame
        guard target.width != frame.width || target.height != frame.height,
            let plan = wm.planConfigure(
                ConfigureRequest(
                    windowID: windowID, reason: .resize, targetRect: target,
                    targetOutputID: nil,
                    activated: wm.server.windows.focusedWindow?.id == windowID,
                    resizing: false, tileEdges: TileEdges()))
        else { return }
        windowDriver.recordTransaction(
            window: window, target: plan.targetRect, animated: false,
            wait: .x11(width: size.width, height: size.height))
        configureToX(windowID: windowID, frame: plan.targetRect)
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
                width: Double(rect.width),
                height: Double(rect.height))
            if wm.canActivate(windowID: windowID), wm.shouldFocusOnMap(windowID: windowID) {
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
            seatDriver.surfaceUnmapped(surfaceId: surfaceId)
            RenderBridge.requestFrame(
                server: server,
                forWindowID: windowID)
        }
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
        x11ByWindow[windowID] = nil
        wm.xwaylandDestroyed(windowID: windowID)
        wm.server.destroyWindow(id: windowID)
    }

    /// Emit an X11 configure for `frame`, else the model window's frame
    /// (interactive move/resize of a managed X window). The XWM owns the
    /// X-side ConfigureNotify.
    func configureToX(windowID: UInt64, frame: WindowRect? = nil) {
        guard let window = server.window(id: windowID),
            let x11WindowID = x11ByWindow[windowID]
        else { return }
        let content = window.contentRect(forFrameRect: frame ?? window.frame)
        // The Swift XWM owns the X-side ConfigureNotify emission, keyed by X11 id.
        xwaylandHost?.xwm?.configureWindowById(
            UInt32(truncatingIfNeeded: x11WindowID),
            Int16(clamping: Int(content.x.rounded())), Int16(clamping: Int(content.y.rounded())),
            UInt16(clamping: Int(max(1, content.width))),
            UInt16(clamping: Int(max(1, content.height))))
    }

    /// Apply an EWMH fullscreen/maximize transition to the shared window model
    /// and immediately issue the corresponding X ConfigureWindow. X11 has no
    /// xdg-style configure serial/ack; the WM configure is authoritative.
    func applyStateConfigure(windowID: UInt64) {
        let wm = windowManager
        guard let window = wm.server.window(id: windowID),
            let plan = wm.planConfigure(
                ConfigureRequest(
                    windowID: windowID, reason: .xwaylandStateRequest,
                    activated: wm.server.windows.focusedWindow?.id == windowID,
                    tileEdges: window.tileEdges))
        else { return }
        window.activeMaximized = plan.activeMaximized
        window.activeFullscreen = plan.activeFullscreen
        window.specialOutputID = plan.specialOutputID
        if let outputID = plan.layoutOutputID {
            window.currentOutputID = outputID
            window.preferredOutputID = outputID
        }
        // The same layout transaction as a Wayland window's: it is ready at the
        // X client's first commit at the new size.
        if window.mapped {
            let content = window.contentRect(
                forFrameRect: plan.targetRect, fullscreen: plan.activeFullscreen)
            windowDriver.recordTransaction(
                window: window, target: plan.targetRect,
                animated: plan.shouldPresent && plan.animates,
                wait: .x11(width: content.width, height: content.height))
        } else {
            window.setFrame(plan.targetRect)
        }
        configureToX(windowID: windowID, frame: plan.targetRect)
        RenderBridge.requestFrame(
            server: server,
            forWindowID: windowID)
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
    /// placement, or membership change. Normal floating windows retain their
    /// client-owned geometry; fullscreen/maximized windows receive a fresh X
    /// ConfigureNotify against the updated work area.
    func outputTopologyChanged() {
        for window in server.windows.windows
        where window.source == .xwayland
            && window.mapped
            && (window.requestedFullscreen
                || window.activeFullscreen
                || window.requestedMaximized
                || window.activeMaximized)
        {
            applyStateConfigure(windowID: window.id)
        }
    }

    private func assignOutput(
        _ window: Window,
        centerX: Double,
        centerY: Double
    ) {
        let outputID = server.displayOutputForPoint(
            x: centerX, y: centerY)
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

    func updateCursor(_ cursor: XCursor) {
        // X clients are told to draw cursors at this scale (`Xcursor.size`).
        server.cursor.setImage(
            CursorImage(
                pixels: cursor.pixels, width: UInt32(cursor.width), height: UInt32(cursor.height),
                hotPixelX: UInt32(cursor.hotX), hotPixelY: UInt32(cursor.hotY),
                scale: shellFractionalScale()))
        server.updateCursor()
    }

    func shellFractionalScale() -> Double {
        let layout = server.layout
        guard let id = layout.primaryDisplayID(), let display = layout.display(id: id) else {
            return layout.displays.first?.fractionalScale ?? 1.0
        }
        return display.fractionalScale
    }

    func desktopBounds() -> (x: Double, y: Double, w: Double, h: Double) {
        guard let bounds = server.layout.desktopBounds() else { return (0, 0, 0, 0) }
        return (bounds.x, bounds.y, bounds.width, bounds.height)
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
        return (
            minX, minY,
            max(0, maxX - minX),
            max(0, maxY - minY)
        )
    }
}
