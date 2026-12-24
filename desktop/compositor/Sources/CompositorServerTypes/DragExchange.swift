/// What a drop does with what was dragged, numbered as
/// `wl_data_device_manager.dnd_action` numbers it.
package struct DragActions: OptionSet, Sendable {
    package let rawValue: UInt32
    package init(rawValue: UInt32) { self.rawValue = rawValue }

    package static let copy = Self(rawValue: 1)
    package static let move = Self(rawValue: 2)
    package static let ask = Self(rawValue: 4)
}

/// What is dragged, abstracted over the windowing system of the client the
/// drag began in. Its target is another client, of either.
@MainActor
package protocol DragSource: SelectionSource {
    /// What it lets a drop do.
    var dragActions: DragActions { get }
    /// The target takes the drop as `mimeType`, or with nil not at all.
    func dragAccepted(_ mimeType: String?)
    /// What a drop would do now.
    func dragSelected(_ action: DragActions)
    /// It was dropped on a target that takes it, and has yet to read it.
    func dragDropped()
    /// The target has read it.
    func dragFinished()
    /// It ends with no target.
    func dragCancelled()
}

/// X clients, as the target of a drag from a Wayland client. The drop's
/// outcome is told to the source, and then to the exchange.
@MainActor
package protocol XDropTarget: AnyObject {
    /// The drag is over the X window the desktop knows as `windowID`.
    func dragEntered(windowID: UInt64, source: any DragSource)
    /// The pointer is at this point of the window's content, in points.
    func dragMoved(x: Double, y: Double, timeMsec: UInt32)
    func dragLeft()
    /// The user let go over the window.
    func dragDropped()
    /// The drag is over, whatever became of it.
    func dragEnded()
}

/// The seat's one drag, for the side of it that X clients are on.
@MainActor
package protocol DragExchange: AnyObject {
    var xDropTarget: (any XDropTarget)? { get set }
    /// The drop `source` was waiting on is settled.
    func dragSettled(_ source: any DragSource)

    /// An X client's drag is over what no X client shows. Its own grab keeps
    /// the pointer, so it says where the drag is.
    func beginDrag(from source: any DragSource)
    /// `source` is at this point of the desktop.
    func moveDrag(_ source: any DragSource, x: Double, y: Double, timeMsec: UInt32)
    /// `source` lets a drop do something else than before.
    func dragActionsChanged(_ source: any DragSource)
    /// Whether a client takes `source` where it is.
    func takesDrop(of source: any DragSource) -> Bool
    /// The user let `source` go. One that no client takes is cancelled.
    func dropDrag(_ source: any DragSource)
    func cancelDrag(_ source: any DragSource)
}
