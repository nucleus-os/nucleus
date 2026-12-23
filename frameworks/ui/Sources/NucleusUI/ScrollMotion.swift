/// A scroll view whose content glides, bounces or eases to an offset.
final class MovingScrollView {
    weak var view: ScrollView?
    init(_ view: ScrollView) { self.view = view }
}

extension UIContext {
    /// Move `view` in every coming frame until its motion ends.
    func moveScrollView(_ view: ScrollView) {
        movingScrollViews[ObjectIdentifier(view)] = MovingScrollView(view)
        requestFrame()
    }

    func advanceScrollViews(to time: UInt64) {
        for id in movingScrollViews.keys.sorted() {
            guard let view = movingScrollViews[id]?.view else {
                movingScrollViews[id] = nil
                continue
            }
            view.advanceMotion(to: time)
        }
    }
}
