import Glibc
internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowManager

@MainActor
extension InputDispatch {
    func chromeHit(x: Double, y: Double) -> (
        windowID: UInt64, surfaceID: UInt64, region: ChromeRegion, edges: UInt32
    )? {
        let hit = graph.hitTester.hitTest(sx: x, sy: y)
        let region = ChromeRegion(rawValue: hit.chromeRegion) ?? .content
        if region == .content || hit.windowId == 0 { return nil }
        let surfaceID = windowDriver?.rootSurface(forWindowId: hit.windowId) ?? 0
        return (hit.windowId, surfaceID, region, hit.chromeEdges)
    }

    /// Route a press at the chrome point on server-drawn chrome: focus + raise, then begin a move
    /// (titlebar) / resize (edge) grab, arm a control button, double-click-maximize,
    /// or open the window menu (right-click titlebar). Returns true when the press
    /// was chrome and must not reach the client.
    package func handleChromePress(button: UInt32, timeMsec: UInt32) -> Bool {
        guard let chrome = chromeHit(x: chromePoint.x, y: chromePoint.y) else { return false }
        armedChromeButton = nil
        raiseWindow(chrome.windowID)
        if chrome.surfaceID != 0,
            windowDriver?.focusSurfaceForPress(
                surfaceId: UInt32(truncatingIfNeeded: chrome.surfaceID)) == true
        {
            setKeyboardFocusSurface(chrome.surfaceID)
        }
        switch chrome.region {
        case .titlebar:
            if button == btnRight {
                showWindowMenuForWindow(chrome.windowID)
                return true
            }
            if button != btnLeft { return true }
            if isTitlebarDoubleClick(windowID: chrome.windowID, timeMsec: timeMsec) {
                lastTitlebarPress = nil
                if chrome.surfaceID != 0 {
                    windowDriver?.toggleMaximize(
                        surfaceId: UInt32(truncatingIfNeeded: chrome.surfaceID))
                }
                return true
            }
            lastTitlebarPress = (chrome.windowID, timeMsec)
            beginInteractiveMoveFromChrome(windowID: chrome.windowID)
        case .resize:
            if button == btnLeft {
                beginInteractiveResizeFromChrome(windowID: chrome.windowID, edges: chrome.edges)
            }
        case .closeButton, .minimizeButton, .maximizeButton:
            if button == btnLeft {
                armedChromeButton = (chrome.windowID, chrome.region)
                updateChromeButtonVisual(windowID: chrome.windowID, region: chrome.region)
            }
        default:
            return false
        }
        return true
    }

    /// On release of an armed control button, fire its verb iff the chrome point is
    /// still over the same button; a drifted release cancels.
    package func handleChromeButtonRelease() {
        guard let armed = armedChromeButton else { return }
        armedChromeButton = nil
        let chrome = chromeHit(x: chromePoint.x, y: chromePoint.y)
        if let chrome, chrome.windowID == armed.windowID, chrome.region == armed.region {
            switch armed.region {
            case .closeButton:
                if chrome.surfaceID != 0 {
                    windowDriver?.close(surfaceId: UInt32(truncatingIfNeeded: chrome.surfaceID))
                }
            case .maximizeButton:
                if chrome.surfaceID != 0 {
                    windowDriver?.toggleMaximize(
                        surfaceId: UInt32(truncatingIfNeeded: chrome.surfaceID))
                }
            case .minimizeButton:
                windowDriver?.minimize(windowId: armed.windowID)
            default:
                break
            }
        }
        if let chrome {
            updateChromeButtonVisual(windowID: chrome.windowID, region: chrome.region)
        } else {
            updateChromeButtonVisual(windowID: 0, region: .content)
        }
    }

    /// Reconcile the traffic-light highlight with the cursor: light the hovered
    /// button, darken it while armed, and clear the prior window when the highlight
    /// moves off. Pushes only on change, keyed by the root surface id.
    package func updateChromeButtonVisual(windowID: UInt64, region: ChromeRegion) {
        var targetID: UInt64 = 0
        var targetRoot: UInt64 = 0
        var hovered: UInt32 = 0
        var pressed: UInt32 = 0
        if windowID != 0 {
            let code = chromeButtonCode(region)
            if code != 0, let root = windowDriver?.rootSurface(forWindowId: windowID), root != 0 {
                targetID = windowID
                targetRoot = root
                hovered = code
                if let armed = armedChromeButton, armed.windowID == windowID,
                    chromeButtonCode(armed.region) == code
                {
                    pressed = code
                }
            }
        }
        if let prev = chromeButtonVisual {
            if prev.windowID == targetID && prev.hovered == hovered && prev.pressed == pressed {
                return
            }
            if prev.windowID != targetID && (prev.hovered != 0 || prev.pressed != 0) {
                graph.feeder.setChromeButtonState(
                    rootSurfaceID: prev.rootSurface, hovered: 0, pressed: 0)
            }
        }
        if targetID == 0 {
            chromeButtonVisual = nil
            return
        }
        graph.feeder.setChromeButtonState(
            rootSurfaceID: targetRoot, hovered: hovered, pressed: pressed)
        chromeButtonVisual = (targetID, targetRoot, hovered, pressed)
    }

    /// Open the per-window menu at the finger or pen that presses the window, else
    /// at the cursor (right-click titlebar / menu keybind).
    package func showWindowMenuForWindow(_ windowID: UInt64) {
        guard windowID != 0 else { return }
        let point = contact(inWindow: windowID).map { ($0.x, $0.y) } ?? (cursorX, cursorY)
        server.policy?.showWindowMenu(
            windowID: windowID,
            x: point.0,
            y: point.1,
            capabilities: server.windowCapabilities(id: windowID))
    }

    package func isTitlebarDoubleClick(windowID: UInt64, timeMsec: UInt32) -> Bool {
        guard let prev = lastTitlebarPress, prev.windowID == windowID else { return false }
        // The wrapping evdev millisecond clock; the interval is tiny next to the wrap.
        return (timeMsec &- prev.timeMsec) <= doubleClickIntervalMsec
    }

    /// 1-based control-button code for the scene author (1 close, 2 minimize, 3 maximize).
    package func chromeButtonCode(_ region: ChromeRegion) -> UInt32 {
        switch region {
        case .closeButton: return 1
        case .minimizeButton: return 2
        case .maximizeButton: return 3
        default: return 0
        }
    }

    package func resizeCursorName(edges: UInt32) -> String {
        let left = edges & 1 != 0
        let right = edges & 2 != 0
        let top = edges & 4 != 0
        let bottom = edges & 8 != 0
        if (top && left) || (bottom && right) { return "nwse-resize" }
        if (top && right) || (bottom && left) { return "nesw-resize" }
        if left || right { return "ew-resize" }
        if top || bottom { return "ns-resize" }
        return "default"
    }

    package func applyNamedCursor(_ name: String) {
        server.policy?.cursorApplyNamed(name)
        server.updateCursor()
        model.pointerCursorSurface.shown = .named(name)
    }

    package func applyCursorIntent(_ intent: CursorIntent) {
        guard intent != model.pointerCursorSurface.shown else { return }
        switch intent {
        case .named(let name):
            applyNamedCursor(name)
        case .client:
            if cursorFromXwayland {
                _ = xwaylandHost?.xwm?.applyCurrentCursor()
            } else {
                model.pointerCursorSurface.showChoice(from: graph.compositor)
            }
            server.updateCursor()
            model.pointerCursorSurface.shown = .client
        }
    }

    // MARK: - interactive move/resize grab

    package func startRect(from r: (x: Double, y: Double, w: Double, h: Double)) -> WireWindowRect {
        WireWindowRect(x: r.x, y: r.y, width: max(1, r.w), height: max(1, r.h))
    }

    package func beginInteractiveMoveFromChrome(windowID: UInt64) {
        guard windowID != 0, let wd = windowDriver, wd.canMove(windowId: windowID),
            let window = server.window(id: windowID)
        else { return }
        raiseWindow(windowID)
        if window.frameOffLayout != nil {
            let shown = wd.presentedFrame(of: window)
            layoutHold = (chromePoint.x, chromePoint.y, shown)
            beginMove(windowID: windowID, from: shown.wireValue)
        } else {
            guard let r = wd.beginDirectManipulation(windowId: windowID) else { return }
            layoutHold = nil
            beginMove(windowID: windowID, from: startRect(from: r))
        }
        // The pointer keeps its place and its image while a finger or pen drags.
        guard contact == nil else { return }
        clearPointerFocusSurface()
        applyNamedCursor("grabbing")
    }

    private func beginMove(windowID: UInt64, from frame: WireWindowRect) {
        windowManager.seedInteractiveStartContext(
            windowID: windowID, cursorX: chromePoint.x, cursorY: chromePoint.y, startRect: frame)
        windowManager.beginInteractiveMove(windowID: windowID, serial: 0)
    }

    /// How far a press moves before it drags a window off its place: a click
    /// is rarely still.
    private static let dragThreshold = 3.0

    /// The press that holds a maximized or tiled window moved: the window gets
    /// back the size it had before, as on macOS, with the press as far along
    /// its titlebar as it was.
    private func dragOffLayout(windowID: UInt64) {
        guard let hold = layoutHold else { return }
        let point = chromePoint
        guard hypot(point.x - hold.x, point.y - hold.y) >= Self.dragThreshold else { return }
        layoutHold = nil
        guard let wd = windowDriver, let window = server.window(id: windowID),
            let size = window.frameOffLayout
        else { return }
        let previousRect = window.frame
        _ = wd.beginDirectManipulation(windowId: windowID)
        let along = (hold.x - hold.frame.x) / hold.frame.width
        let rect = WindowRect(
            x: (point.x - along * size.width).rounded(),
            y: (point.y - min(hold.y - hold.frame.y, size.height)).rounded(),
            width: size.width, height: size.height)
        beginMove(windowID: windowID, from: rect.wireValue)
        wd.takeOffLayout(windowId: windowID, to: rect)
        wd.moveInteractively(windowId: windowID, x: rect.x, y: rect.y, pointerX: point.x)
        RenderBridge.requestFrame(
            server: server, forWindowID: windowID, includingPreviousRect: previousRect)
    }

    package func beginInteractiveResizeFromChrome(windowID: UInt64, edges: UInt32) {
        guard edges != 0, windowID != 0, let wd = windowDriver, wd.canResize(windowId: windowID)
        else { return }
        raiseWindow(windowID)
        guard let r = wd.beginDirectManipulation(windowId: windowID) else { return }
        layoutHold = nil
        var re = WireResizeEdges()
        re.left = edges & 1 != 0
        re.right = edges & 2 != 0
        re.top = edges & 4 != 0
        re.bottom = edges & 8 != 0
        windowManager.seedInteractiveStartContext(
            windowID: windowID, cursorX: chromePoint.x, cursorY: chromePoint.y,
            startRect: startRect(from: r))
        windowManager.beginInteractiveResize(windowID: windowID, serial: 0, edges: re)
        wd.configureInteractive(windowId: windowID, resizing: true)
        if contact == nil { clearPointerFocusSurface() }
    }

    package func updateInteractiveGrab() {
        guard
            let update = windowManager.updateInteractiveGrab(
                cursorX: chromePoint.x,
                cursorY: chromePoint.y)
        else { return }
        let windowID = update.windowId
        if layoutHold != nil {
            dragOffLayout(windowID: windowID)
            return
        }
        let previousRect =
            server
            .window(id: windowID)?.frame
        if update.needsResizeConfigure {
            // Each step of a resize is a layout transaction: the frame changes
            // when the client's buffer at the new size latches, so a drag never
            // shows stretched content.
            windowDriver?.configureInteractive(
                windowId: windowID, resizing: true, targetRect: update.rect)
        } else {
            // A move is compositor-owned: the frame follows the chrome point at once.
            windowDriver?.moveInteractively(
                windowId: windowID, x: update.rect.x, y: update.rect.y, pointerX: chromePoint.x)
        }
        RenderBridge.requestFrame(
            server: server,
            forWindowID: windowID,
            includingPreviousRect: previousRect)
    }

    package func finishInteractiveGrab(timeMsec: UInt32) {
        let finalResize = windowManager.updateInteractiveGrab(
            cursorX: chromePoint.x, cursorY: chromePoint.y)
        windowManager.endInteractiveGrab()
        layoutHold = nil
        if let finalResize, finalResize.needsResizeConfigure {
            // Clear xdg_toplevel.state.resizing and carry the final requested
            // geometry in the same configure cycle.
            windowDriver?.configureInteractive(
                windowId: finalResize.windowId,
                resizing: false,
                targetRect: finalResize.rect)
        }
        guard contact == nil else { return }
        // Re-run targeting at the current cursor so focus/cursor settle post-grab.
        var motion = WireEventRecord()
        motion.kind = .mouseMoved
        motion.flags = streamFlags
        motion.timestampNs = UInt64(timeMsec) &* 1_000_000
        motion.x = cursorX
        motion.y = cursorY
        processCursorMotion(motion)
    }

    // MARK: - state cache + helpers

}
