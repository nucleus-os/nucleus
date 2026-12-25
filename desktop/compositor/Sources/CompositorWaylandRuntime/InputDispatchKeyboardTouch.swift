internal import CompositorInput
import Glibc
internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowManager

@MainActor
extension InputDispatch {
    func applySyntheticModifiers(
        depressed: UInt32,
        latched: UInt32,
        locked: UInt32,
        group: UInt32
    ) {
        xkb.updateMask(
            depressed: depressed,
            latched: latched,
            locked: locked,
            group: group)
        streamFlags = xkb.flagsRaw()
        let target = keyWindowID()
        guard target != 0, !lockBlocks(target) else { return }
        let modifiers = xkb.serializedModifiers()
        seatDelivery.keyboardModifiers(
            surfaceID: target,
            depressed: modifiers.depressed,
            latched: modifiers.latched,
            locked: modifiers.locked,
            group: modifiers.group)
    }

    package func handleTouch(_ event: WireEventRecord) {
        let id = Int32(bitPattern: UInt32(truncatingIfNeeded: event.data0))
        switch event.kind {
        case .touchDown:
            let hit = graph.hitTester.hitTest(sx: event.x, sy: event.y)
            // A touch off the menus that hold the seat closes them.
            guard graph.seat.popupGrabAdmits(surface(hit.surfaceId)) else {
                graph.seat.cancelPopupGrabs()
                return
            }
            if !lockActive(),
                pressChrome(
                    with: WindowContact(holder: .finger(id), x: event.x, y: event.y),
                    timeMsec: msec(event))
            {
                return
            }
            guard hit.surfaceId != 0, !lockBlocks(hit.surfaceId) else { return }
            if !lockActive() { focusAndRaiseWindow(under: hit.surfaceId) }
            touchedSurfaces.insert(hit.surfaceId)
            touchGrabs[id] = TouchGrab(
                surfaceID: hit.surfaceId, x: event.x, y: event.y,
                localOffsetX: hit.localX - event.x,
                localOffsetY: hit.localY - event.y)
            seatDelivery.touchDown(
                surfaceID: hit.surfaceId, timeMsec: msec(event), id: id,
                x: hit.localX, y: hit.localY)
        case .touchMotion:
            if contact?.holder == .finger(id) {
                moveContact(toX: event.x, y: event.y)
                return
            }
            if graph.dataDevice.dragActive == true {
                let hit = graph.hitTester.hitTest(sx: event.x, sy: event.y)
                _ = graph.dataDevice.dragMotion(
                    surfaceID: hit.surfaceId,
                    x: hit.localX,
                    y: hit.localY,
                    timeMsec: msec(event))
                return
            }
            touchGrabs[id]?.x = event.x
            touchGrabs[id]?.y = event.y
            guard let grab = touchGrabs[id], !lockBlocks(grab.surfaceID) else { return }
            touchedSurfaces.insert(grab.surfaceID)
            seatDelivery.touchMotion(
                surfaceID: grab.surfaceID, timeMsec: msec(event), id: id,
                x: event.x + grab.localOffsetX, y: event.y + grab.localOffsetY)
        case .touchUp:
            if contact?.holder == .finger(id) {
                endContact(timeMsec: msec(event))
                return
            }
            guard let grab = touchGrabs.removeValue(forKey: id), !lockBlocks(grab.surfaceID) else {
                return
            }
            touchedSurfaces.insert(grab.surfaceID)
            seatDelivery.touchUp(surfaceID: grab.surfaceID, timeMsec: msec(event), id: id)
            if touchGrabs.isEmpty {
                _ = graph.dataDevice.dropActiveDrag()
            }
        case .touchFrame:
            for surfaceID in touchedSurfaces { seatDelivery.touchFrame(surfaceID: surfaceID) }
            touchedSurfaces.removeAll(keepingCapacity: true)
        case .touchCancel:
            if case .finger = contact?.holder { cancelContact(timeMsec: msec(event)) }
            for surfaceID in Set(touchGrabs.values.map(\.surfaceID)) {
                seatDelivery.touchCancel(surfaceID: surfaceID)
            }
            touchGrabs.removeAll(keepingCapacity: true)
            touchedSurfaces.removeAll(keepingCapacity: true)
            graph.dataDevice.cancelActiveDrag(
                notifySource: true)
        default:
            break
        }
    }

    // MARK: - shortcut tap (session keybind policy)

    package enum ShortcutTapResult {
        case pass
        case suppress
        case replace(WireEventRecord)
        case dispatch(Result)
    }

    package func runShortcutTap(_ record: inout WireEventRecord) -> ShortcutTapResult {
        guard isKey(record.kind) else { return .pass }
        let keycode = UInt32(truncatingIfNeeded: record.data0)
        let pressed = record.kind == .keyDown
        let control = record.flags & EventFlagBit.control != 0
        let alternate = record.flags & EventFlagBit.alternate != 0

        // System-level escape hatches run before the remappable Swift policy.
        if pressed && control && alternate {
            if keycode == 14 { return .dispatch(.exitRequested) }  // Ctrl+Alt+Backspace
            if let vt = vtForEvdevKey(keycode) { return .dispatch(.switchVT(vt)) }
        }

        // While locked, keys flow straight to the focused lock surface — no compositor
        // keybind policy. (The system hatches above intentionally remain available.)
        if lockActive() { return .pass }

        // Honour an active keyboard-shortcuts inhibitor on the focused surface.
        let keyboardSurface = keyboardFocusID()
        if keyboardSurface != 0 && seatDelivery.isInhibited(surfaceID: keyboardSurface) {
            return .pass
        }

        guard let policy = server.policy else { return .pass }
        let outcome = policy.dispatchKeybind(
            keycode: keycode,
            modifiers: record.flags,
            pressed: pressed)
        switch outcome.kind {
        case .consume:
            return .suppress
        case .deferred:
            executeDeferredAction(
                action: outcome.action,
                configurationIndex: outcome.configurationIndex,
                value: outcome.value)
            return .suppress
        case .pass:
            return .pass
        }
    }

    /// Run server mechanism directly and publish shell-owned effects as an
    /// accepted typed action carrying the exact configuration binding index.
    package func executeDeferredAction(
        action: UInt8,
        configurationIndex: UInt32 = .max,
        value: UInt32
    ) {
        switch action {
        case 1, 2:  // launch / toggle_hotkey
            server.policy?.acceptedShellAction(
                action: action,
                configurationIndex: configurationIndex,
                value: value)
        case 4:  // window_menu (for the focused window)
            let surface = keyboardFocusID()
            if surface != 0,
                let windowID = windowDriver?.windowId(
                    forSurfaceId: UInt32(truncatingIfNeeded: surface)),
                windowID != 0
            {
                showWindowMenuForWindow(windowID)
            }
        case 5:  // close_focused
            let surface = keyboardFocusID()
            if surface != 0 { windowDriver?.close(surfaceId: UInt32(truncatingIfNeeded: surface)) }
        case 6:  // tile (value carries the TileCommand raw)
            let surface = keyboardFocusID()
            if surface != 0 {
                _ = windowDriver?.tile(
                    surfaceId: UInt32(truncatingIfNeeded: surface), command: value)
            }
        case 7:  // backdrop_changed
            RenderBridge.requestFrame(server: server, outputId: 0)
        case 8:  // activate_workspace (value: 1-based index)
            activateWorkspace(index: value)
        case 9:  // move_window_to_workspace (value: 1-based index)
            moveFocusedWindowToWorkspace(index: value)
        case 10:  // minimize_focused
            let surface = keyboardFocusID()
            if surface != 0,
                let windowID = windowDriver?.windowId(
                    forSurfaceId: UInt32(truncatingIfNeeded: surface)),
                windowID != 0
            {
                windowDriver?.minimize(windowId: windowID)
            }
        default:
            break
        }
    }

    // MARK: - keyboard

    package func handleKey(_ event: WireEventRecord) -> Result {
        let keycode = UInt32(truncatingIfNeeded: event.data0)
        let pressed = event.kind == .keyDown

        let target = keyWindowID()
        if target == 0 { return .delivered }
        if lockBlocks(target) { return .delivered }

        let timeMsec = msec(event)
        let modsAfter = xkb.serializedModifiers()

        // Client-translated path (Command->Control): skipped when an inhibitor is active.
        if !seatDelivery.isInhibited(surfaceID: target) {
            let policy = clientPolicy.policy(forSurfaceID: target)
            let commandActive = event.flags & EventFlagBit.command != 0
            if clientPolicy.handleClientKey(
                surfaceID: target, keycode: keycode, pressed: pressed, timeMsec: timeMsec,
                commandActive: commandActive, policy: policy,
                physical: modsAfter, masks: xkb.modifierMasks())
            {
                return .delivered
            }
        }

        let shortcut = EventFlagBit.command | EventFlagBit.control | EventFlagBit.alternate
        if graph.textInputSeat.composeKey(
            keycode: keycode,
            keysym: xkb.keyGetOneSym(xkbKeycode: keycode + XkbKeyboard.evdevKeycodeOffset),
            pressed: pressed, isShortcut: event.flags & shortcut != 0)
        {
            return .delivered
        }

        seatDelivery.keyboardKey(
            surfaceID: target, timeMsec: timeMsec, keycode: keycode, keyState: pressed ? 1 : 0)
        InputLatencyMetrics.markDelivery(.keyboardKey)
        seatDelivery.keyboardModifiers(
            surfaceID: target, depressed: modsAfter.depressed, latched: modsAfter.latched,
            locked: modsAfter.locked, group: modsAfter.group)
        return .delivered
    }

    package func updateKeyboardStateForEvent(_ event: inout WireEventRecord) {
        guard isKey(event.kind) else { return }
        let keycode = UInt32(truncatingIfNeeded: event.data0)
        let pressed = event.kind == .keyDown
        xkb.updateKey(evdevKeycode: keycode, pressed: pressed)
        event.flags = xkb.flagsRaw()
        streamFlags = event.flags
    }

    // MARK: - pointer

}
