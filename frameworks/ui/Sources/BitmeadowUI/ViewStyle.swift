public import BitmeadowComposition
public import BitmeadowGraphics

/// One side of a `Border`: its width in points and its color.
public typealias BorderEdge = BitmeadowComposition.BorderEdge

/// The radius of each of a view's four corners, in points.
///
/// Corresponds to CSS `border-radius` and its four longhands. A number literal
/// is one radius for every corner, so `view.cornerRadius = 8` rounds all four
/// equally; `CornerRadius(topLeft:topRight:bottomRight:bottomLeft:)` rounds
/// each independently. Negative and non-finite radii become zero. When the
/// radii of two adjacent corners together exceed the side between them, every
/// radius is scaled down by the same factor until they fit, as CSS specifies.
public struct CornerRadius: Sendable, Equatable, ExpressibleByFloatLiteral,
    ExpressibleByIntegerLiteral
{
    public let topLeft: Double
    public let topRight: Double
    public let bottomRight: Double
    public let bottomLeft: Double

    /// Rounds each corner by its own radius.
    public init(topLeft: Double, topRight: Double, bottomRight: Double, bottomLeft: Double) {
        self.topLeft = Self.sanitized(topLeft)
        self.topRight = Self.sanitized(topRight)
        self.bottomRight = Self.sanitized(bottomRight)
        self.bottomLeft = Self.sanitized(bottomLeft)
    }

    /// Rounds all four corners by `radius`.
    public init(_ radius: Double) {
        self.init(topLeft: radius, topRight: radius, bottomRight: radius, bottomLeft: radius)
    }

    public init(floatLiteral value: Double) {
        self.init(value)
    }

    public init(integerLiteral value: Int) {
        self.init(Double(value))
    }

    /// Square corners.
    public static let zero = CornerRadius(0)

    /// Whether all four corners share one radius.
    public var isUniform: Bool {
        topLeft == topRight && topLeft == bottomRight && topLeft == bottomLeft
    }

    /// The largest of the four radii.
    package var largest: Double {
        max(max(topLeft, topRight), max(bottomRight, bottomLeft))
    }

    /// Each radius transformed by `transform`.
    package func map(_ transform: (Double) -> Double) -> CornerRadius {
        CornerRadius(
            topLeft: transform(topLeft),
            topRight: transform(topRight),
            bottomRight: transform(bottomRight),
            bottomLeft: transform(bottomLeft))
    }

    /// The radii scaled so adjacent corners never overlap within `size`: CSS
    /// Backgrounds §5.5, where one factor applies to all four corners.
    package func fitted(to size: Size) -> CornerRadius {
        let width = max(0, size.width)
        let height = max(0, size.height)
        var factor = 1.0
        for (sum, side) in [
            (topLeft + topRight, width),
            (bottomLeft + bottomRight, width),
            (topLeft + bottomLeft, height),
            (topRight + bottomRight, height),
        ] where sum > side {
            factor = min(factor, side / sum)
        }
        guard factor < 1 else { return self }
        return map { $0 * factor }
    }

    private static func sanitized(_ value: Double) -> Double {
        value.isFinite ? max(0, value) : 0
    }
}

/// The edges of a view's border: each side's width and color.
///
/// Corresponds to CSS `border-top`, `border-right`, `border-bottom`, and
/// `border-left` with a solid style. `Border(width:color:)` gives all four
/// sides one width and color. Widths are in points and drawn inside the view's
/// bounds, following its corner radii; negative and non-finite widths become
/// zero.
public struct Border: Sendable, Equatable {
    public let top: BorderEdge
    public let right: BorderEdge
    public let bottom: BorderEdge
    public let left: BorderEdge

    /// One width and color on every side.
    public init(width: Float = 0, color: Color = Color(0, 0, 0, 0)) {
        let edge = BorderEdge(width: width, color: color)
        self.init(top: edge, right: edge, bottom: edge, left: edge)
    }

    /// Each side's own width and color.
    public init(top: BorderEdge, right: BorderEdge, bottom: BorderEdge, left: BorderEdge) {
        self.top = Self.sanitized(top)
        self.right = Self.sanitized(right)
        self.bottom = Self.sanitized(bottom)
        self.left = Self.sanitized(left)
    }

    /// No border.
    public static let none = Border()

    /// Whether every side shares one width and color.
    public var isUniform: Bool {
        top == right && top == bottom && top == left
    }

    package var isEmpty: Bool {
        top.width == 0 && right.width == 0 && bottom.width == 0 && left.width == 0
    }

    private static func sanitized(_ edge: BorderEdge) -> BorderEdge {
        BorderEdge(
            width: edge.width.isFinite ? max(0, edge.width) : 0,
            color: edge.color)
    }
}

/// A view's own background, corner radii, and border, drawn beneath its
/// content.
public struct ViewStyle: Sendable, Equatable {
    public var backgroundColor: Color?
    public var cornerRadius: CornerRadius
    public var border: Border

    public init(
        backgroundColor: Color? = nil,
        cornerRadius: CornerRadius = .zero,
        border: Border = .none
    ) {
        self.backgroundColor = backgroundColor
        self.cornerRadius = cornerRadius
        self.border = border
    }

    public static let none = ViewStyle()
}

extension ViewStyle {
    /// Paint the styled background and border. Invoked by `displayIfNeeded`
    /// *before* `View.draw(in:)`, so a subclass draws on top of its style.
    @MainActor
    package func draw(in context: GraphicsContext, bounds: Rect) {
        let width = max(0, bounds.size.width)
        let height = max(0, bounds.size.height)
        guard width > 0, height > 0 else { return }
        let rect = Rect(x: 0, y: 0, width: width, height: height)
        let radii = cornerRadius.fitted(to: rect.size)

        if let color = backgroundColor {
            // The layer masks the backing at presentation. Rounding the fill
            // here too would multiply edge coverage and bake the model radius
            // into the backing during corner animations.
            context.fillRect(rect, color: color, cornerRadius: 0)
        }

        guard !border.isEmpty else { return }
        if border.isUniform, radii.isUniform {
            // Inset by half the stroke so the stroke lands inside `bounds`
            // rather than straddling its edge.
            let strokeWidth = Double(border.top.width)
            let inset = strokeWidth * 0.5
            context.strokeRect(
                Rect(
                    x: inset, y: inset,
                    width: max(0, width - strokeWidth),
                    height: max(0, height - strokeWidth)),
                color: border.top.color,
                cornerRadius: max(0, radii.topLeft - inset),
                width: strokeWidth)
            return
        }
        // Straight sides lie on whole pixels. Moving a curve's points would
        // dent its corners, so a rounded border of differing sides does not.
        context.snapsToPixels = radii.isUniform && radii.topLeft <= 0
        drawEdges(in: context, rect: rect, radii: radii)
        context.snapsToPixels = false
    }

    /// Per-side borders: the ring between the outer rounded rectangle and the
    /// inner one inset by each side's width. Sides of different colors each
    /// fill the ring clipped to their own trapezoid, whose slanted ends join
    /// the outer and inner corners as CSS draws border joins.
    @MainActor
    private func drawEdges(in context: GraphicsContext, rect: Rect, radii: CornerRadius) {
        let top = Double(border.top.width)
        let right = Double(border.right.width)
        let bottom = Double(border.bottom.width)
        let left = Double(border.left.width)
        let width = rect.size.width
        let height = rect.size.height

        var ring = Path()
        ring.usesEvenOddFillRule = true
        ring.addRoundedRect(rect, radii: radii)
        let inner = Rect(
            x: left, y: top,
            width: width - left - right,
            height: height - top - bottom)
        if inner.size.width > 0, inner.size.height > 0 {
            ring.addRoundedRect(
                inner,
                radii: CornerRadius(
                    topLeft: radii.topLeft - max(left, top),
                    topRight: radii.topRight - max(right, top),
                    bottomRight: radii.bottomRight - max(right, bottom),
                    bottomLeft: radii.bottomLeft - max(left, bottom)))
        }

        let edges = [border.top, border.right, border.bottom, border.left]
        let visible = edges.filter { $0.width > 0 }
        if let first = visible.first, visible.allSatisfy({ $0.color == first.color }) {
            context.fill(ring, with: .color(first.color))
            return
        }

        let outerCorners = [
            Point(x: 0, y: 0), Point(x: width, y: 0),
            Point(x: width, y: height), Point(x: 0, y: height),
        ]
        let innerCorners = [
            Point(x: left, y: top), Point(x: width - right, y: top),
            Point(x: width - right, y: height - bottom), Point(x: left, y: height - bottom),
        ]
        // Side i runs from corner i to corner i + 1: top, right, bottom, left.
        for (index, edge) in edges.enumerated() where edge.width > 0 {
            let next = (index + 1) % 4
            var side = Path()
            side.move(to: outerCorners[index])
            side.addLine(to: outerCorners[next])
            side.addLine(to: innerCorners[next])
            side.addLine(to: innerCorners[index])
            side.close()
            context.withGraphicsState {
                context.clip(to: side)
                context.fill(ring, with: .color(edge.color))
            }
        }
    }
}
