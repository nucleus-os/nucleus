internal import BitmeadowAnimation
import BitmeadowGeometry

/// Holds views above others without taking the pointer between them.
class PassThroughView: View {
    isolated deinit {}

    override func hitTest(_ point: Point) -> View? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// Views that stay put on one axis of a scroll view, and scroll with its
/// document on the other.
final class FloatingContainer: PassThroughView {
    isolated deinit {}

    let axis: ScrollAxis

    init(axis: ScrollAxis, over clipView: ClipView) {
        self.axis = axis
        super.init()
        clipsToBounds = true
        let other: LinkedProperty = axis == .vertical ? .scrollOffsetX : .scrollOffsetY
        link(other, to: .input(), following: [.view(clipView, other)])
    }

    /// Give it the offset the renderer gives it.
    func follow(_ offset: Point) {
        boundsOrigin =
            axis == .vertical ? Point(x: offset.x, y: 0) : Point(x: 0, y: offset.y)
    }
}

extension ScrollView {
    /// Adds a view above the document that does not scroll on `axis`, as
    /// `NSScrollView.addFloatingSubview(_:for:)` does.
    ///
    /// On `axis` its frame is in the scroll view's coordinates. On the other
    /// axis its frame is in the document's, and it scrolls with it in the same
    /// frame, whether or not the application is busy. A column of row titles
    /// floats for the horizontal axis, and a row of column titles for the
    /// vertical. `removeFromSuperview()` takes it away again.
    public func addFloatingSubview(_ view: View, for axis: ScrollAxis) {
        let container: FloatingContainer
        if let existing = floatingContainers.first(where: { $0.axis == axis }) {
            container = existing
        } else {
            container = uiContext.construct { FloatingContainer(axis: axis, over: clipView) }
            container.frame = clipView.frame
            container.follow(contentOffset)
            // Under the indicators.
            insertSubview(container, at: 1 + floatingContainers.count)
            floatingContainers.append(container)
        }
        container.addSubview(view)
    }

    func isFloating(_ view: View) -> Bool {
        floatingContainers.contains { view.isDescendant(of: $0) }
    }
}
