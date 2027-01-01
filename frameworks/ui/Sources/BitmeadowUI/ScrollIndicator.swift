internal import BitmeadowAnimation
public import BitmeadowGeometry

public enum ScrollAxis: Sendable, Equatable {
    case horizontal
    case vertical
}

public enum ScrollIndicatorVisibilityPolicy: Sendable, Equatable {
    case automatic
    case always
    case whileScrolling
    case never
}

/// A retained, interactive scroll indicator.
@MainActor
public final class ScrollIndicator: View, ~Sendable {
    isolated deinit {}

    public let axis: ScrollAxis
    public private(set) var thumbRect: Rect = .zero

    package var onDragProgress: ((Double) -> Void)?
    package var onPage: ((Int) -> Void)?
    package var onBeginInteraction: (() -> Void)?
    package var onEndInteraction: (() -> Void)?

    private var dragAnchor: Double?
    /// Scrolling moves the thumb and draws nothing again.
    private let thumb = ScrollThumb()

    package init(axis: ScrollAxis) {
        self.axis = axis
        super.init()
        addSubview(thumb)
    }

    package func setThumbRect(_ rect: Rect) {
        guard rect != thumbRect else { return }
        thumbRect = rect
        thumb.frame = rect
    }

    /// Keep the thumb where `knots` puts it by the offset `content` shows, in
    /// every frame, also between UI frames.
    func followScroll(of content: View, _ knots: [PropertyExpression.Knot]) {
        let isVertical = axis == .vertical
        let property: LinkedProperty = isVertical ? .positionY : .positionX
        guard !knots.isEmpty else { return thumb.unlink(property) }
        thumb.link(
            property, to: .input().interpolated(knots),
            following: [.view(content, isVertical ? .scrollOffsetY : .scrollOffsetX)])
    }

    /// Dragging the thumb scrolls by itself.
    public override func gestureRecognizerShouldBegin(_ recognizer: GestureRecognizer) -> Bool {
        recognizer.view === self
    }

    public override func handleEvent(_ event: Event) -> EventHandling {
        let coordinate = axis == .vertical ? event.location.y : event.location.x
        let thumbOrigin =
            axis == .vertical
            ? thumbRect.origin.y
            : thumbRect.origin.x
        let thumbLength =
            axis == .vertical
            ? thumbRect.size.height
            : thumbRect.size.width
        let trackLength =
            axis == .vertical
            ? bounds.size.height
            : bounds.size.width

        switch event.type {
        case .pointerDown:
            onBeginInteraction?()
            if thumbRect.contains(event.location) {
                dragAnchor = coordinate - thumbOrigin
            } else {
                onPage?(coordinate < thumbOrigin ? -1 : 1)
                onEndInteraction?()
            }
            return .handled
        case .pointerDragged:
            guard let dragAnchor else { return .notHandled }
            let travel = max(0, trackLength - thumbLength)
            let progress =
                travel > 0
                ? min(max(0, (coordinate - dragAnchor) / travel), 1)
                : 0
            onDragProgress?(progress)
            return .handled
        case .pointerUp:
            let wasDragging = dragAnchor != nil
            dragAnchor = nil
            if wasDragging { onEndInteraction?() }
            return wasDragging ? .handled : .notHandled
        case .pointerExited:
            return dragAnchor == nil ? .notHandled : .handled
        default:
            return .notHandled
        }
    }
}

@MainActor
private final class ScrollThumb: View, ~Sendable {
    override init() {
        super.init()
        // The indicator handles the pointer over its thumb and its track.
        isHitTestingEnabled = false
    }

    isolated deinit {}

    override func draw(in context: GraphicsContext) {
        guard !bounds.isEmpty else { return }
        var path = Path()
        path.addRoundedRect(bounds, radius: min(bounds.size.width, bounds.size.height) / 2)
        context.fillColor = resolve(.role(.outline)).opacity(0.56)
        context.fill(path)
    }
}
