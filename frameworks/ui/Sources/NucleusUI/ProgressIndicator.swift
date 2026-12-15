public import NucleusGeometry

/// A bar showing progress through a task, or a level.
///
/// The bar in the reference is used both ways — a download's progress and the
/// current volume are the same control — so there is no separate level
/// indicator.
@MainActor
public final class ProgressIndicator: View, ~Sendable {
    isolated deinit {}

    public enum Orientation: Sendable, Equatable {
        /// Fills from the leading edge.
        case horizontal
        /// Fills outward from the middle. Used for values that are a deviation
        /// rather than an amount — balance, or a signed meter.
        case horizontalCentered
        /// Fills upward from the bottom, which is the direction a vertical
        /// meter is read.
        case vertical
    }

    /// The direction of the fill and the axis of the intrinsic thickness.
    public var orientation: Orientation = .horizontal {
        didSet {
            guard orientation != oldValue else { return }
            invalidateIntrinsicContentSize()
            setNeedsDisplay()
        }
    }

    /// Progress from 0 to 1.
    ///
    /// Out-of-range values clamp and a non-finite one reads as empty, rather
    /// than either being rejected: a caller dividing by a total that briefly
    /// reads zero should get an empty bar, not a broken one or a crash.
    public var progress: Double {
        get { storedProgress }
        set {
            let clamped = newValue.isFinite ? min(1, max(0, newValue)) : 0
            guard clamped != storedProgress else { return }
            let before = fillBounds
            storedProgress = clamped
            accessibilityValue = String(clamped)
            let after = fillBounds
            switch orientation {
            case .horizontal:
                setNeedsDisplay(
                    Rect(
                        x: min(before.size.width, after.size.width), y: 0,
                        width: abs(after.size.width - before.size.width), height: bounds.size.height
                    ))
            case .vertical:
                setNeedsDisplay(
                    Rect(
                        x: 0, y: min(before.origin.y, after.origin.y), width: bounds.size.width,
                        height: abs(after.size.height - before.size.height)))
            case .horizontalCentered:
                setNeedsDisplay(before.union(after))
            }
        }
    }

    private var storedProgress: Double = 0

    public var trackColor: ColorSpec = .role(.surfaceVariant) {
        didSet { if trackColor != oldValue { applyColors() } }
    }

    public var fillColor: ColorSpec = .role(.primary) {
        didSet { if fillColor != oldValue { applyColors() } }
    }

    /// Rounding for both track and fill. Defaults to fully rounded ends, which
    /// is what the reference uses everywhere.
    public var barCornerRadius: Double? {
        didSet { if barCornerRadius != oldValue { setNeedsLayout() } }
    }

    public override init() {
        super.init()
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityRole = .progressIndicator
        accessibilityValue = "0.0"
        applyColors()
    }

    public convenience init(progress: Double) {
        self.init()
        self.progress = progress
    }

    private func applyColors() {
        backgroundColor = resolve(trackColor)
        setNeedsDisplay()
    }

    public override func viewDidChangeEffectiveAppearance() {
        applyColors()
        super.viewDidChangeEffectiveAppearance()
    }

    public override var environmentDependencies: UIEnvironmentChanges {
        super.environmentDependencies
    }

    /// The single layer masks both the track and fill at its rounded ends.
    public override func layout() {
        super.layout()
        let size = bounds.size
        cornerRadius = CornerRadius(barCornerRadius ?? (min(size.width, size.height) / 2))
    }

    private var fillBounds: Rect {
        let size = bounds.size
        switch orientation {
        case .horizontal:
            return Rect(x: 0, y: 0, width: size.width * progress, height: size.height)
        case .horizontalCentered:
            let width = size.width * progress
            return Rect(x: (size.width - width) / 2, y: 0, width: width, height: size.height)
        case .vertical:
            let height = size.height * progress
            return Rect(x: 0, y: size.height - height, width: size.width, height: height)
        }
    }

    /// Paints the revealed part of the fill over the track in the same backing.
    public override func draw(in context: GraphicsContext) {
        context.fillRect(fillBounds, color: resolve(fillColor), cornerRadius: 0)
    }

    /// A bar has a natural thickness and no natural length — the layout decides
    /// how long it is.
    public override var intrinsicContentSize: Size {
        orientation == .vertical
            ? Size(width: ProgressIndicator.thickness, height: 0)
            : Size(width: 0, height: ProgressIndicator.thickness)
    }

    private static let thickness: Double = 4
}
