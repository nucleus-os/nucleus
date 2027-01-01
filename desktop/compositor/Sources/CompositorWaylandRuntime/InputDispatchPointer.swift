import Glibc
internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowManager
import BitmeadowDiagnostics
import LinuxPrimitives

@MainActor
extension InputDispatch {
    package func processCursorMotion(_ event: WireEventRecord) {
        // An active interactive move/resize grab owns motion until release. One
        // that a finger or pen holds does not follow the pointer.
        if windowManager.interactiveGrabActive() {
            if contact == nil { updateInteractiveGrab() }
            return
        }
        targetPointer(event, deliverMotion: true)
    }

    /// Re-target the pointer where it rests after the window under it changed
    /// without the pointer moving (a minimize): pointer focus, the cursor image,
    /// and the traffic-light highlight follow the new hit. No motion is
    /// delivered; a newly entered surface learns the position from its enter.
    package func retargetPointer() {
        guard !windowManager.interactiveGrabActive(),
            seatFocus.buttonCount == 0 || graph.seat.popupGrab != nil
        else { return }
        targetPointer(
            WireEventRecord(timestampNs: LinuxMonotonicClock.nowNanoseconds()),
            deliverMotion: false)
    }

    /// The windows on screen are no longer where they were. One that moved
    /// under a resting pointer changes what the pointer is over, or where in it.
    func shownWindowsChanged() {
        guard !windowManager.interactiveGrabActive(),
            seatFocus.buttonCount == 0 || graph.dataDevice.dragActive == true
                || graph.seat.popupGrab != nil,
            let pointerHit, graph.hitTester.hitTest(sx: cursorX, sy: cursorY) != pointerHit
        else { return }
        targetPointer(
            WireEventRecord(timestampNs: LinuxMonotonicClock.nowNanoseconds()),
            deliverMotion: true)
    }

    private func targetPointer(_ event: WireEventRecord, deliverMotion: Bool) {
        defer { updatePointerConstraint() }
        let sx = cursorX
        let sy = cursorY
        let hit = graph.hitTester.hitTest(sx: sx, sy: sy)
        pointerHit = hit
        xwaylandHost?.xwm?.drag?.pointerMoved(
            overX11Window: hit.surfaceId != 0
                && hit.windowSource == WindowSource.xwayland.rawValue)
        if deliverMotion,
            graph.dataDevice.dragMotion(
                surfaceID: hit.surfaceId,
                x: hit.localX,
                y: hit.localY,
                timeMsec: msec(event)) == true
        {
            return
        }
        // A press holds the pointer until the last button is up: its surface has
        // every motion, wherever that is, and one that began on no surface
        // gives the pointer to none. An active constraint holds it for its
        // surface, over the window's resize edges too. While a menu holds the
        // seat, the pointer is on whichever of its client's surfaces it is over,
        // pressed or not, so a press can open a menu and end on an entry.
        let pointerFocus = pointerFocusID()
        let menuHolds = graph.seat.popupGrab != nil
        let held =
            !menuHolds
            && (seatFocus.buttonCount > 0 || graph.pointerConstraints.active != nil)
        let chromeRegion = ChromeRegion(rawValue: hit.chromeRegion) ?? .content
        let chromeIsChrome =
            chromeRegion != .content && hit.windowId != 0 && !menuHolds
            && !(held && pointerFocus != 0)

        var candidate = PointerCandidate(surfaceID: nil, surfaceX: sx, surfaceY: sy)
        if held {
            if pointerFocus != 0,
                let point = graph.hitTester.position(sx: sx, sy: sy, in: pointerFocus)
            {
                candidate = PointerCandidate(
                    surfaceID: pointerFocus, surfaceX: point.x, surfaceY: point.y,
                    origin: pointerFocusWasXwayland ? .xwayland : .none)
            }
        } else if hit.surfaceId != 0, graph.seat.popupGrabAdmits(surface(hit.surfaceId)) {
            candidate = PointerCandidate(
                surfaceID: hit.surfaceId, surfaceX: hit.localX, surfaceY: hit.localY,
                windowID: hit.windowId != 0 ? hit.windowId : nil,
                origin: InputTargeting.origin(fromSource: hit.windowSource))
        }

        let decision = InputTargeting.resolvePointerTarget(
            candidate,
            state: PointerTargetingState(
                pointerFocusID: pointerFocus != 0 ? pointerFocus : nil,
                pointerWasXwayland: pointerFocusWasXwayland,
                cursorFromXwayland: cursorFromXwayland))

        // Cursor-image swap on an xwayland<->client transition (device crossing).
        if decision.shouldApplyXwaylandCursor {
            cursorFromXwayland = xwaylandHost?.xwm?.applyCurrentCursor() ?? false
            model.pointerCursorSurface.shown = cursorFromXwayland ? .client : nil
        } else if decision.shouldRestoreDefaultCursor {
            cursorFromXwayland = false
            model.pointerCursorSurface.shown = nil
        }
        model.pointerCursorSurface.pointerIsOver(
            decision.target.surfaceID.flatMap {
                graph.compositor.surface(id: UInt32(truncatingIfNeeded: $0))?
                    .protocolResource?.clientID
            })
        pointerFocusWasXwayland = decision.rememberPointerXwayland

        // Compositor-policy cursor/chrome hints are suppressed while locked.
        if !lockActive() {
            cursorOverShellControl = false

            // Resolve the cursor afresh from the same presented-scene hit on every
            // motion. No sticky resize flag survives a changed target.
            let resizeName =
                chromeIsChrome && chromeRegion == .resize
                ? resizeCursorName(edges: hit.chromeEdges) : nil
            applyCursorIntent(
                resolveCursorIntent(
                    resizeName: resizeName,
                    clientOwnsCursor: model.pointerCursorSurface.choice != .none
                        || cursorFromXwayland,
                    shellControl: false))
            updateChromeButtonVisual(
                windowID: chromeIsChrome ? hit.windowId : 0, region: chromeRegion)
        }

        if let targetID = decision.target.surfaceID {
            if decision.pointerFocusChanged {
                setPointerFocusSurface(
                    targetID, sx: decision.target.surfaceX, sy: decision.target.surfaceY)
            }
            if deliverMotion {
                deliverPointerMotion(
                    event, surfaceID: targetID,
                    sx: decision.target.surfaceX, sy: decision.target.surfaceY)
            }
        } else {
            clearPointerFocusSurface()
        }
    }

    package func handleMouseButton(_ event: WireEventRecord) {
        let button = UInt32(truncatingIfNeeded: event.data0)
        let down = isButtonDown(event.kind)
        let timeMsec = msec(event)
        // The last release ends the press's hold: the pointer belongs to what
        // it rests on.
        defer {
            if !down {
                if seatFocus.buttonCount == 0 { xwaylandHost?.xwm?.drag?.pressEnded() }
                retargetPointer()
            }
        }

        // While the session is locked, deny every compositor-policy branch below —
        // shell-overlay routing, interactive grabs, window chrome (raise / move /
        // resize / maximize / close / window-menu), and click-to-focus — and deliver
        // only to the focused lock surface. `deliverPointerButton` is lock-gated, so a
        // press that isn't over a lock surface reaches nothing.
        if lockActive() {
            deliverPointerButton(event, button: button, down: down)
            return
        }

        if graph.dataDevice.dragActive == true {
            deliverPointerButton(event, button: button, down: down)
            if !down, seatFocus.buttonCount == 0 {
                _ = graph.dataDevice.dropActiveDrag()
            }
            return
        }

        // An active interactive grab consumes the button; the last release finishes it.
        if windowManager.interactiveGrabActive() {
            deliverPointerButton(event, button: button, down: down)
            if !down, seatFocus.buttonCount == 0, contact == nil {
                finishInteractiveGrab(timeMsec: timeMsec)
            }
            return
        }

        // A surface that holds the pointer has its buttons, over the window's
        // resize edges too.
        if graph.pointerConstraints.active != nil {
            deliverPointerButton(event, button: button, down: down)
            return
        }

        // A press off the menus that hold the seat closes them and does
        // nothing else.
        if down, graph.seat.popupGrab != nil {
            let admitted = pointerFocusID() != 0
            deliverPointerButton(event, button: button, down: down)
            if !admitted { graph.seat.cancelPopupGrabs() }
            return
        }
        // The same goes for an X client's menu, which its client closes.
        if down, seatFocus.buttonCount == 0, let xwayland = windowDriver?.xwaylandDriver,
            !xwayland.pointerIsOverX11Window, let menu = xwayland.menuTakingPress(),
            let point = graph.hitTester.position(sx: cursorX, sy: cursorY, in: menu)
        {
            setPointerFocusSurface(menu, sx: point.x, sy: point.y)
            pointerFocusWasXwayland = true
            deliverPointerButton(event, button: button, down: down)
            return
        }

        // A release with an armed control button fires/cancels its verb, then delivers
        // only to balance the button bookkeeping (focus is null over chrome).
        if !down, armedChromeButton != nil, contact == nil {
            handleChromeButtonRelease()
            deliverPointerButton(event, button: button, down: down)
            return
        }

        if down {
            if contact == nil, handleChromePress(button: button, timeMsec: timeMsec) {
                deliverPointerButton(event, button: button, down: down)
                return
            }
            focusAndRaiseWindow(under: pointerFocusID())
        }
        deliverPointerButton(event, button: button, down: down)
    }

    package func handleScroll(_ event: WireEventRecord) {
        let target = pointerFocusID()
        if target == 0 || lockBlocks(target) { return }
        let delta = Double(bitPattern: event.data0)
        let value120 = Int32(bitPattern: UInt32(truncatingIfNeeded: event.data1))
        let orientation = UInt32(truncatingIfNeeded: event.data2)
        let source = UInt32(truncatingIfNeeded: event.data3)
        seatDelivery.pointerAxis(
            surfaceID: target, timeMsec: msec(event), axis: orientation,
            delta: delta, value120: value120, source: source)
    }

    package func deliverPointerMotion(
        _ event: WireEventRecord, surfaceID: UInt64, sx: Double, sy: Double
    ) {
        if lockBlocks(surfaceID) { return }
        seatDelivery.pointerMotionRaw(
            surfaceID: surfaceID, timeMsec: msec(event), surfaceX: sx, surfaceY: sy,
            dx: Double(bitPattern: event.data0), dy: Double(bitPattern: event.data1),
            dxUnaccel: Double(bitPattern: event.data2), dyUnaccel: Double(bitPattern: event.data3))
        InputLatencyMetrics.markDelivery(.pointerMotion)
    }

    package func deliverPointerButton(_ event: WireEventRecord, button: UInt32, down: Bool) {
        var serial: UInt32 = 0
        let target = pointerFocusID()
        if inputRouteDiagnosticsRemaining > 0 {
            inputRouteDiagnosticsRemaining -= 1
            let source =
                target == 0
                ? 0
                : (windowDriver?.windowSource(
                    forSurfaceId: UInt32(truncatingIfNeeded: target)) ?? 0)
            BitmeadowLogger(subsystem: "input-route").debug(
                "button=\(button) down=\(down) target=\(target) source=\(source) "
                    + "cursor=\(cursorX),\(cursorY)")
        }
        if target != 0 && !lockBlocks(target) {
            serial = seatDelivery.pointerButton(
                surfaceID: target, timeMsec: msec(event), button: button, state: down ? 1 : 0)
            InputLatencyMetrics.markDelivery(.pointerButton)
        }
        seatFocus.recordPointerButton(state: down ? 1 : 0, serial: serial, focusedSurfaceID: target)
    }

    /// Click-to-focus + raise-on-click: a press of a button, a finger or a pen inside a
    /// window focuses it (unless it already holds keyboard focus) before the press is
    /// delivered. `pressedID` is the surface it lands on.
    func focusAndRaiseWindow(under pressedID: UInt64) {
        guard let pressed = surface(pressedID), let wd = windowDriver else { return }
        // A subsurface or popup is part of its window.
        let surfaceID = UInt64(graph.compositor.rootSurface(of: pressed).objectId)
        if wd.focusSurfaceForPress(surfaceId: UInt32(truncatingIfNeeded: surfaceID)) {
            if keyboardFocusID() == surfaceID { return }
            setKeyboardFocusSurface(surfaceID)
        }
    }

    /// The active constraint's hold on the pointer, applied before the event reaches
    /// EventServer.apply. A lock freezes the cursor; confinement keeps it in its
    /// area. Motion deltas in the payload are preserved.
    package func applyPointerConstraints(_ event: inout WireEventRecord) {
        guard isMotion(event.kind) else { return }
        updatePointerConstraint()
        guard let active = graph.pointerConstraints.active else { return }
        switch active.kind {
        case .locked:
            event.x = cursorX
            event.y = cursorY
        case .confined:
            guard let surface = active.surface, let start = cursorPosition(in: surface) else {
                return
            }
            let scale = surface.clientScale
            let target = (
                x: start.x + (event.x - cursorX) * scale, y: start.y + (event.y - cursorY) * scale
            )
            guard let place = active.area.nearest(to: target, from: start) else { return }
            event.x = cursorX + (place.x - start.x) / scale
            event.y = cursorY + (place.y - start.y) / scale
        }
    }

    /// Have the constraint active that should be. The pointer goes where a lock
    /// that ended leaves it, and belongs to what it rests on again.
    func updatePointerConstraint() {
        let constraints = graph.pointerConstraints
        if !constraints.isEmpty { constraints.activate(dueConstraint()) }
        guard let end = constraints.takeEnd() else { return }
        defer { retargetPointer() }
        guard let place = end.place, let start = cursorPosition(in: place.surface) else { return }
        let surface = place.surface
        let scale = surface.clientScale
        guard place.x >= 0, place.y >= 0, place.x < surface.committedLogicalWidth * scale,
            place.y < surface.committedLogicalHeight * scale
        else { return }
        cursorX += (place.x - start.x) / scale
        cursorY += (place.y - start.y) / scale
        server.events.setCursor(x: cursorX, y: cursorY)
        model.pointerCursorSurface.followPointer(in: graph.compositor)
        server.updateCursor()
    }

    /// The constraint of the surface with the pointer, while its window has the
    /// keyboard, so changing to another window frees the pointer. It begins once
    /// the pointer is in its area.
    private func dueConstraint() -> PointerConstraint? {
        guard !windowManager.interactiveGrabActive(), !graph.dataDevice.dragActive,
            graph.seat.popupGrab == nil, let surface = surface(pointerFocusID()),
            let constraint = graph.pointerConstraints.constraint(for: surface),
            !constraint.isDead, let keyboard = graph.seat.keyboardFocusSurface,
            graph.compositor.rootSurface(of: keyboard)
                === graph.compositor.rootSurface(of: surface)
        else { return nil }
        if constraint === graph.pointerConstraints.active { return constraint }
        guard let place = cursorPosition(in: surface),
            constraint.area.contains(x: place.x, y: place.y)
        else { return nil }
        return constraint
    }

    /// Where the pointer is in `surface`, in its client's coordinates.
    private func cursorPosition(in surface: WlSurface) -> (x: Double, y: Double)? {
        graph.hitTester.position(sx: cursorX, sy: cursorY, in: UInt64(surface.objectId))
            .map { ($0.x * surface.clientScale, $0.y * surface.clientScale) }
    }

    // MARK: - chrome interaction

    /// The front-most window whose server-drawn chrome the cursor is over, and where.
    /// Returns nil over client content or empty space (those follow normal routing).
}
