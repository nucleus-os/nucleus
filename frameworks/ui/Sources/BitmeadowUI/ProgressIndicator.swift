internal import BitmeadowAnimation
public import BitmeadowGeometry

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
            guard !isIndeterminate else { return }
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

    /// Whether the bar shows that work goes on without saying how much is left.
    ///
    /// A segment then travels the bar until this is set back to `false`, which
    /// shows `progress` again. The renderer moves it, so it keeps moving while
    /// the application is busy, and it costs nothing while the bar is hidden or
    /// scrolled out of view. With reduced motion the whole bar brightens and
    /// dims slowly instead. Accessibility reports a progress indicator without
    /// a value.
    public var isIndeterminate = false {
        didSet {
            guard isIndeterminate != oldValue else { return }
            accessibilityValue = isIndeterminate ? nil : String(storedProgress)
            if isIndeterminate {
                addSubview(segment)
            } else {
                segment.removeFromSuperview()
            }
            setNeedsLayout()
            setNeedsDisplay()
        }
    }

    /// What moves while the bar is indeterminate.
    private lazy var segment: View = {
        let segment = uiContext.construct { View() }
        // The bar handles the pointer over all of itself.
        segment.isHitTestingEnabled = false
        segment.backgroundColor = resolve(fillColor)
        return segment
    }()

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
        if isIndeterminate { segment.backgroundColor = resolve(fillColor) }
        setNeedsDisplay()
    }

    public override func viewDidChangeEffectiveAppearance() {
        applyColors()
        super.viewDidChangeEffectiveAppearance()
    }

    public override var environmentDependencies: UIEnvironmentChanges {
        super.environmentDependencies.union(.reducedMotion)
    }

    public override func environmentDidChange(_ changes: UIEnvironmentChanges) {
        super.environmentDidChange(changes)
        if changes.contains(.reducedMotion) { setNeedsLayout() }
    }

    /// The single layer masks both the track and fill at its rounded ends.
    public override func layout() {
        super.layout()
        let size = bounds.size
        cornerRadius = CornerRadius(barCornerRadius ?? (min(size.width, size.height) / 2))
        if isIndeterminate { layOutSegment() }
    }

    private func layOutSegment() {
        let size = bounds.size
        if uiContext.environment.reducesMotion {
            segment.frame = bounds
            segment.unlink(.translationX)
            segment.unlink(.translationY)
            segment.link(
                .opacity, to: .input().interpolated([.init(0, 0.4), .init(0.5, 1), .init(1, 0.4)]),
                following: [.cycle(Self.pulse)])
            return
        }
        // It enters and leaves out of sight, so each round joins the next.
        let isVertical = orientation == .vertical
        let length = isVertical ? size.height : size.width
        let part = length * Self.segmentShare
        segment.frame =
            isVertical
            ? Rect(x: 0, y: size.height - part, width: size.width, height: part)
            : Rect(x: 0, y: 0, width: part, height: size.height)
        let direction = isVertical ? -1.0 : 1.0
        segment.unlink(.opacity)
        segment.unlink(isVertical ? .translationX : .translationY)
        segment.link(
            isVertical ? .translationY : .translationX,
            to: .input().interpolated([.init(0, -part * direction), .init(1, length * direction)]),
            following: [.cycle(Self.round)])
    }

    /// One trip of the segment, and one rise and fall of the whole bar.
    private static let round = PropertyCycle(period: 1_500_000_000)
    private static let pulse = PropertyCycle(period: 2_400_000_000)
    private static let segmentShare = 0.4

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
        guard !isIndeterminate else { return }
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
