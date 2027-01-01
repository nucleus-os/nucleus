package import BitmeadowAnimation
internal import BitmeadowGeometry

/// A gesture that scrolls, as the host that receives its input knows it.
package enum ScrollGesture {
    case trackpad
    /// One finger. `convert` takes a point in the scene to the scroll view.
    case touch(InputSequenceID, window: Window, convert: @MainActor (Point) -> Point)
}

/// A host that receives input off the UI's thread, and so can move content
/// under a gesture while the UI is busy.
@MainActor
package protocol ScrollGestureOwner: AnyObject {
    /// Send the rest of `gesture` to `session` instead of the UI, which then
    /// hears only how it ends. Returns false when the host cannot.
    func handOver(_ gesture: ScrollGesture, to session: any ScrollInput) -> Bool
    /// Send what follows to the UI again. Nothing moves `session` afterward.
    func takeBack(_ session: any ScrollInput)
}

extension WindowScene {
    /// Hand over `gesture`, which moves `view`, once the input received so far
    /// is dispatched, so its session starts exactly there.
    func offer(_ gesture: ScrollGesture, of view: ScrollView) {
        guard scrollGestureOwner != nil, !offeredGestures.contains(where: { $0.view === view })
        else { return }
        offeredGestures.append((view, gesture))
    }

    func handOverGestures() {
        guard !offeredGestures.isEmpty else { return }
        let offers = offeredGestures
        offeredGestures.removeAll()
        guard let scrollGestureOwner else { return }
        for (view, gesture) in offers where view.window?.windowScene === self {
            view.handOver(gesture, to: scrollGestureOwner)
        }
    }
}
