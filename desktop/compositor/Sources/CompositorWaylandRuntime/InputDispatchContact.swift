internal import CompositorInput
internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowManager

/// A finger or a pen's tip that holds what the compositor owns, a titlebar,
/// a window's edge or a control button, as the pointer's button does.
struct WindowContact {
    enum Holder: Equatable {
        case finger(Int32)
        case pen(TabletToolID)
    }

    let holder: Holder
    var x: Double
    var y: Double
}

@MainActor
extension InputDispatch {
    /// The point that holds window chrome: the contact's, else the pointer's.
    var chromePoint: (x: Double, y: Double) {
        contact.map { ($0.x, $0.y) } ?? (cursorX, cursorY)
    }

    /// Press window chrome with `new`. False when there is none at its point,
    /// so that the press belongs to a client. While something else holds the
    /// chrome of a window, another press on chrome does nothing.
    func pressChrome(with new: WindowContact, timeMsec: UInt32) -> Bool {
        guard contact == nil, armedChromeButton == nil, !windowManager.interactiveGrabActive()
        else { return chromeHit(x: new.x, y: new.y) != nil }
        contact = new
        if handleChromePress(button: btnLeft, timeMsec: timeMsec) { return true }
        contact = nil
        return false
    }

    func moveContact(toX x: Double, y: Double) {
        contact?.x = x
        contact?.y = y
        if windowManager.interactiveGrabActive() {
            updateInteractiveGrab()
        } else if let armed = armedChromeButton {
            let chrome = chromeHit(x: x, y: y)
            let isOver = chrome?.windowID == armed.windowID && chrome?.region == armed.region
            updateChromeButtonVisual(
                windowID: isOver ? armed.windowID : 0, region: isOver ? armed.region : .content)
        }
    }

    /// The contact lifted, which presses the button it holds or ends its drag.
    func endContact(timeMsec: UInt32) {
        guard contact != nil else { return }
        if armedChromeButton != nil {
            handleChromeButtonRelease()
        } else if windowManager.interactiveGrabActive() {
            finishInteractiveGrab(timeMsec: timeMsec)
        }
        contact = nil
        // A finger that is gone is over nothing; the pointer may be.
        updateChromeButtonVisual(windowID: 0, region: .content)
        retargetPointer()
    }

    /// The touch was no touch: a window stays where it is, and no button acts.
    func cancelContact(timeMsec: UInt32) {
        guard contact != nil else { return }
        armedChromeButton = nil
        endContact(timeMsec: timeMsec)
    }

    /// The finger or pen that presses inside `windowID`, the first of several.
    func contact(inWindow windowID: UInt64) -> WindowContact? {
        func isPressed(_ pressed: WlSurface?) -> Bool {
            guard let pressed, let windowDriver else { return false }
            return windowDriver.windowId(
                forSurfaceId: graph.compositor.rootSurface(of: pressed).objectId) == windowID
        }
        if let (id, grab) = touchGrabs.filter({ isPressed(surface($0.value.surfaceID)) })
            .min(by: { $0.key < $1.key })
        {
            return WindowContact(holder: .finger(id), x: grab.x, y: grab.y)
        }
        return graph.tablet.strokes.first { isPressed($0.value.surface) }.map {
            WindowContact(holder: .pen($0.key), x: $0.value.x, y: $0.value.y)
        }
    }

    /// The client of `windowID` asks for a drag of its window. A finger or pen
    /// that presses the window, and no button of the mouse, holds the drag and
    /// is the client's no longer.
    func takeContact(fromWindow windowID: UInt64) {
        guard contact == nil, seatFocus.buttonCount == 0,
            windowDriver?.canInteract(windowId: windowID) == true,
            let taken = contact(inWindow: windowID)
        else { return }
        contact = taken
        switch taken.holder {
        case .finger(let id):
            guard let pressed = touchGrabs[id]?.surfaceID else { return }
            // wl_touch.cancel ends every touch of the client.
            let client = surface(pressed)?.protocolResource?.clientID
            func isClients(_ id: UInt64) -> Bool {
                surface(id)?.protocolResource?.clientID == client
            }
            seatDelivery.touchCancel(surfaceID: pressed)
            touchGrabs = touchGrabs.filter { !isClients($0.value.surfaceID) }
            touchedSurfaces = touchedSurfaces.filter { !isClients($0) }
        case .pen(let tool):
            let nowMs = Self.monotonicNowNs() / 1_000_000
            graph.tablet.take(tool, timestampMs: UInt32(truncatingIfNeeded: nowMs))
        }
    }

    /// Route a pen's event: to the window chrome its tip holds, else to the
    /// client under it, whose window a press brings forward.
    func handleTablet(_ event: NormalizedTabletEvent) {
        switch event {
        case .tip(_, let tool, let timestampNs, down: true, let axes):
            guard let x = axes.x, let y = axes.y, !lockActive() else { break }
            let timeMsec = UInt32(truncatingIfNeeded: timestampNs / 1_000_000)
            if graph.seat.popupGrab == nil,
                pressChrome(
                    with: WindowContact(holder: .pen(tool), x: x, y: y), timeMsec: timeMsec)
            {
                graph.tablet.take(tool, timestampMs: timeMsec)
                return
            }
            focusAndRaiseWindow(under: graph.hitTester.hitTest(sx: x, sy: y).surfaceId)
        case .axes(_, let tool, _, let axes) where contact?.holder == .pen(tool):
            if let x = axes.x, let y = axes.y { moveContact(toX: x, y: y) }
            return
        case .toolButton(_, let tool, _, _, _, _) where contact?.holder == .pen(tool):
            return
        case .tip(_, let tool, let timestampNs, down: false, _),
            .proximityOut(_, let tool, let timestampNs):
            guard contact?.holder == .pen(tool) else { break }
            endContact(timeMsec: UInt32(truncatingIfNeeded: timestampNs / 1_000_000))
            return
        default:
            break
        }
        graph.tablet.handle(event)
    }
}
