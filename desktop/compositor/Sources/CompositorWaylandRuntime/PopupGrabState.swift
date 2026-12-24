/// The menus that hold the seat, the last opened on top. While there is one,
/// its client alone has the pointer, touch and keyboard, on whichever of its
/// surfaces they are; a press anywhere else closes them all.
@MainActor
final class PopupGrabState {
    private var stack = WeakObjectList<XdgPopup>()

    func begin(_ popup: XdgPopup) {
        guard !popup.popupDoneSent, top !== popup else { return }
        stack.append(popup)
    }

    var top: XdgPopup? { stack.last }

    /// The surface that has the keyboard: the topmost menu on screen.
    var keyboardSurface: WlSurface? {
        stack.liveValues().last { $0.takesInput }?.xdgSurface?.surface
    }

    func end(_ popup: XdgPopup) { stack.remove(popup) }

    func cancel() {
        let popups = stack.liveValues()
        stack.removeAll()
        for popup in popups.reversed() { popup.sendPopupDone() }
    }
}
