// ConfigurePolicy by the production router.

import RenderModel
import WaylandServer
import WaylandServerDispatch

@MainActor
@safe final class XdgPopup: SurfacePopup {
    // Weak: an `isolated deinit` released off the main actor runs later, as a
    // queued job, possibly after the object it reports to has been freed. Every
    // reference a deinit reads must survive that.
    weak var shell: XdgShell?
    weak var xdgSurface: XdgSurface?
    weak var parent: XdgSurface?
    private weak var layerParent: WlSurface?
    /// Resource destruction clears the handle before the owner can leave its stack.
    let clientID: WaylandClientID
    private let resource: WaylandResourceHandle<XdgPopupServer>
    /// The resolved parent-local placement (the last configure's geometry).
    private(set) var placement = WlRect(x: 0, y: 0, width: 1, height: 1)
    /// Where the popup shows from its parent's content: the place of the
    /// configure its client last drew for.
    private(set) var position: (x: Int32, y: Int32) = (0, 0)
    private var positioner: XdgPositionerSnapshot?
    private(set) var popupDoneSent = false
    /// The seat this popup holds a grab of.
    private weak var grabbedSeat: WlSeat?

    init(
        resource: WaylandResourceHandle<XdgPopupServer>,
        clientID: WaylandClientID,
        shell: XdgShell,
        xdgSurface: XdgSurface,
        parent: XdgSurface?
    ) {
        self.resource = resource
        self.clientID = clientID
        self.shell = shell
        self.xdgSurface = xdgSurface
        self.parent = parent
    }

    package func installed() {
        shell?.registerPopup(self)
        parent?.surface?.addPopup(self)
    }

    var surface: WlSurface? { xdgSurface?.surface }

    var parentSurface: WlSurface? {
        parent?.surface ?? layerParent
    }

    var hasValidParent: Bool {
        parentSurface != nil
    }

    /// Whether the popup shows and its client was not told to close it.
    var takesInput: Bool {
        !popupDoneSent && xdgSurface?.isMapped == true
    }

    /// The client drew for the configure that put the popup at `rect`. Returns
    /// whether that moves it.
    func show(at rect: WlRect) -> Bool {
        guard position != (rect.x, rect.y) else { return false }
        position = (rect.x, rect.y)
        return true
    }

    /// The popup came on screen or left it.
    func mappedChanged() {
        guard let grabbedSeat else { return }
        if takesInput { grabbedSeat.popupGrabMoved() } else { endGrab() }
    }

    private func endGrab() {
        let seat = grabbedSeat
        grabbedSeat = nil
        seat?.endPopupGrab(self)
    }

    func adoptLayerParent(_ surface: WlSurface?) {
        guard let surface, let positioner,
            validateLayerParent(surface, positioner: positioner)
        else {
            xdgSurface?.postWmError(
                .invalidPositioner,
                "positioner is not valid for the layer-surface parent")
            return
        }
        layerParent = surface
        surface.addPopup(self)
        reconfigureUnderNewParent()
    }

    private func validateLayerParent(
        _ surface: WlSurface,
        positioner: XdgPositionerSnapshot
    ) -> Bool {
        guard positioner.parentConfigureSerial == nil,
            surface.hasCurrentBuffer
        else { return false }
        let width = Int32(
            clamping: Int(
                max(0, surface.committedLogicalWidth.rounded(.up))))
        let height = Int32(
            clamping: Int(
                max(0, surface.committedLogicalHeight.rounded(.up))))
        return positioner.isValid(
            parentWidth: width, parentHeight: height)
    }

    private func validateCurrentParent(
        _ positioner: XdgPositionerSnapshot
    ) -> Bool {
        if let parent {
            return parent.validatePositionerParentConfigure(positioner)
        }
        if let layerParent {
            return validateLayerParent(
                layerParent, positioner: positioner)
        }
        return false
    }

    /// Resolve `positioner` into a placement and send xdg_popup.configure. The
    /// caller pairs it with the xdg_surface.configure serial.
    @discardableResult
    func configure(positioner: XdgPositionerSnapshot) -> WlRect {
        self.positioner = positioner
        let base = positioner.resolve()
        placement =
            shell?.delegate?.resolvePopup(
                self, positioner: positioner, base: base) ?? base
        resource.sendConfigure(
            x: placement.x, y: placement.y,
            width: placement.width, height: placement.height)
        return placement
    }

    /// xdg_popup.popup_done — the grab was dismissed; the client tears the popup down.
    func sendPopupDone() {
        guard !popupDoneSent else { return }
        popupDoneSent = true
        resource.sendPopupDone()
        endGrab()
    }

    /// Re-resolve the current placement and send it under a fresh xdg_surface
    /// serial, including when a layer surface adopts the popup or output geometry
    /// changes.
    func reconfigureUnderNewParent() {
        guard let positioner else { return }
        xdgSurface?.sendConfigure(initial: false) {
            .popup(configure(positioner: positioner))
        }
    }

    func reconfigureIfReactive() {
        guard positioner?.reactive == true else { return }
        reconfigureUnderNewParent()
    }

    /// The client destroyed the popup, or went away.
    private func destroyed() {
        shell?.unregisterPopup(self)
        parentSurface?.removePopup(self)
        xdgSurface?.roleObjectDestroyed(self)
        endGrab()
    }

    isolated deinit { destroyed() }
}

extension XdgPopup: XdgPopupRequests {
    func destroy(_ request: WaylandRequest<XdgPopupServer>) {
        guard shell?.canDestroyPopup(self) != false else {
            xdgSurface?.postWmError(
                .notTheTopmostPopup,
                "popup destruction must proceed topmost-first")
            return
        }
        destroyed()
        request.destroy()
    }

    func grab(
        _ request: WaylandRequest<XdgPopupServer>, seat: WaylandBorrowedObject<WlSeatServer>,
        serial: UInt32
    ) {
        // A grab the user's input does not back closes the popup.
        guard let seatOwner = seat.owner(as: SeatBinding.self)?.seat,
            let seatClientID = seat.clientID,
            shell?.delegate?.authorizePopupGrab(
                self,
                seat: seatOwner,
                seatClientID: seatClientID,
                serial: serial) == true
        else {
            sendPopupDone()
            return
        }
        grabbedSeat = seatOwner
        seatOwner.beginPopupGrab(self)
    }

    func reposition(
        _ request: WaylandRequest<XdgPopupServer>,
        positioner positionerRes: WaylandBorrowedObject<XdgPositionerServer>, token: UInt32
    ) {
        guard let positioner = positionerRes.owner(as: XdgPositioner.self),
            let snapshot = positioner.snapshot()
        else { return }
        guard validateCurrentParent(snapshot) else {
            xdgSurface?.postWmError(
                .invalidPositioner,
                "reposition parent configure is invalid")
            return
        }
        // repositioned(token) acks the reposition before the matching configure so
        // the client can correlate the new geometry.
        xdgSurface?.sendConfigure(initial: false) {
            resource.sendRepositioned(token: token)
            return .popup(configure(positioner: snapshot))
        }
    }
}
