internal import CompositorInput
import Glibc
internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowManager
import LinuxPrimitives

@MainActor
extension InputDispatch {
    static func monotonicNowNs() -> UInt64 {
        LinuxMonotonicClock.nowNanoseconds()
    }

    // MARK: - backend-facing surface (the input host drives these)

    /// The stream snapshot the libinput→record normalization reads (current cursor,
    /// modifier flags, and button state for the drag-kind decision).
    func currentSnapshot() -> InputStreamSnapshot {
        InputStreamSnapshot(
            cursorX: cursorX, cursorY: cursorY, flags: streamFlags,
            leftDown: leftButtonDown, rightDown: rightButtonDown, otherCount: otherButtonCount)
    }

    /// Emit a wl_pointer.frame to the focused surface after a pointer event batch.
    func deliverPointerFrame() {
        let target = pointerFocusID()
        if target != 0 { seatDelivery.pointerFrame(surfaceID: target) }
    }

    /// Begin a compositor-driven interactive move/resize grab a client asked for, or
    /// the window menu's Move/Resize verbs, reached from the overlay publication
    /// callback.
    func beginInteractiveMove(windowID: UInt64) {
        if windowDriver?.canMove(windowId: windowID) == true { takeContact(fromWindow: windowID) }
        beginInteractiveMoveFromChrome(windowID: windowID)
    }
    func beginInteractiveResize(windowID: UInt64, edges: UInt32) {
        if windowDriver?.canResize(windowId: windowID) == true { takeContact(fromWindow: windowID) }
        beginInteractiveResizeFromChrome(windowID: windowID, edges: edges)
    }
    func showWindowMenu(windowID: UInt64) {
        showWindowMenuForWindow(windowID)
    }

    /// Clear pointer focus (the orchestration calls this on unmap / lock).
    func clearPointerFocus() { clearPointerFocusSurface() }

    /// Clear keyboard focus. Emits wl_keyboard.leave to the prior surface.
    func clearKeyboardFocus() {
        graph.seatDriver.setKeyboardFocus(toSurfaceId: 0)
    }

    /// Reset keyboard + pointer state on a session (VT) reactivation: stuck modifiers
    /// and implicit grabs from the other VT are cleared.
    func resetKeyboardState() {
        xkb.updateMask(depressed: 0, latched: 0, locked: 0, group: 0)
        xkb.resetPressedKeys()
        clientPolicy.reset()
        graph.textInputSeat.resetComposedKeys()
        server.events.resetInputState()
        streamFlags = 0
        leftButtonDown = false
        rightButtonDown = false
        otherButtonCount = 0
        let target = keyboardFocusID()
        if target != 0 {
            seatDelivery.keyboardModifiers(
                surfaceID: target, depressed: 0, latched: 0, locked: 0, group: 0)
        }
        seatFocus.resetPointerButtons()
        contact = nil
        layoutHold = nil
        windowManager.endInteractiveGrab()
    }

    /// Clear pointer focus and every grab that was authorized by the departing
    /// session. No serial or implicit grab may survive a VT boundary. The key
    /// window stays key: the seat driver re-enters it when the session returns.
    func resetSessionState() {
        server.policy?.cancelActiveGesture()
        clearPointerFocus()
        touchGrabs.removeAll(keepingCapacity: true)
        touchedSurfaces.removeAll(keepingCapacity: true)
        armedChromeButton = nil
        lastTitlebarPress = nil
        chromeButtonVisual = nil
        resetKeyboardState()
    }

    // MARK: - reachable Swift owners

    package func cacheState(_ s: WireEventStateSnapshot) {
        cursorX = s.cursorX
        cursorY = s.cursorY
        streamFlags = s.flags
        leftButtonDown = s.leftButtonDown
        rightButtonDown = s.rightButtonDown
        otherButtonCount = s.otherButtonCount
    }

    package func pointerBounds() -> WirePointerBounds {
        var b = WirePointerBounds()
        if let r = server.layout.desktopBounds() {
            b.minX = r.x
            b.minY = r.y
            b.maxX = r.maxX - 1
            b.maxY = r.maxY - 1
        }
        return b
    }

    package func isKey(_ k: WireEventKind) -> Bool { k == .keyDown || k == .keyUp }

    package func isMotion(_ k: WireEventKind) -> Bool {
        k == .mouseMoved || k == .leftMouseDragged || k == .rightMouseDragged
            || k == .otherMouseDragged
    }

    package func isButtonDown(_ k: WireEventKind) -> Bool {
        k == .leftMouseDown || k == .rightMouseDown || k == .otherMouseDown
    }

    package func msec(_ e: WireEventRecord) -> UInt32 {
        UInt32(truncatingIfNeeded: e.timestampNs / 1_000_000)
    }

    /// Linux Ctrl+Alt+Fn → VT number (F1..F10 → 1..10, F11/F12 → 11/12).
    package func vtForEvdevKey(_ keycode: UInt32) -> Int32? {
        if keycode >= 59 && keycode <= 68 { return Int32(keycode - 58) }
        if keycode == 87 { return 11 }
        if keycode == 88 { return 12 }
        return nil
    }
}
extension InputDispatch: CompositorInputControl {
    func displayWillRemove(hasFallbackDisplay: Bool) {
        server.policy?.cancelActiveGesture()
        clearPointerFocus()
        if !hasFallbackDisplay { clearKeyboardFocus() }
    }

    func currentPressedEvdevKeys() -> [UInt32] { xkb.pressedEvdevKeys() }

    func currentModifiers() -> SeatModifiers {
        let modifiers = xkb.serializedModifiers()
        return SeatModifiers(
            depressed: modifiers.depressed, latched: modifiers.latched, locked: modifiers.locked,
            group: modifiers.group)
    }

    /// Run a window-menu verb the overlay reported to the shell. Reached from the
    /// shell's overlay-publication conformer through the runtime server's `inputControl`.
    func windowMenuSelected(windowID: UInt64, verb: Int32) {
        guard windowID != 0 else { return }
        let driver = graph.windowDriver
        let surfaceID = UInt32(truncatingIfNeeded: driver.rootSurface(forWindowId: windowID))
        switch verb {
        case 0:
            if surfaceID != 0 { driver.close(surfaceId: surfaceID) }
        case 1:
            driver.minimize(windowId: windowID)
        case 2:
            if surfaceID != 0 { driver.toggleMaximize(surfaceId: surfaceID) }
        case 3:
            if surfaceID != 0 { driver.toggleFullscreen(surfaceId: surfaceID) }
        case 4:
            beginInteractiveMove(windowID: windowID)
        case 5:
            beginInteractiveResize(windowID: windowID, edges: 2 | 8)
        default:
            break
        }
    }
}
