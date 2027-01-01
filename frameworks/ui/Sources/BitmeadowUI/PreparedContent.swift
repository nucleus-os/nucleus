import BitmeadowGeometry

/// How far beyond the visible area a scroll view prepares its document along
/// one axis.
///
/// Preparation costs memory and work the person may never see, so it is
/// bounded by the viewport and, for a large one, by a distance a fast fling
/// covers in half a second.
struct PreparationBudget {
    static let distance = 1_500.0

    /// What is kept on each side at rest, and behind a motion.
    let side: Double
    /// What is kept ahead of a motion.
    let ahead: Double
    /// What one UI frame adds.
    let step: Double

    init(viewport: Double) {
        side = min(Self.distance, viewport * 2)
        ahead = side * 2
        step = viewport / 2
    }
}

/// One axis of a prepared rectangle and of what is visible in it.
struct PreparedSpan: Equatable {
    var low: Double
    var high: Double

    /// The part of this span worth keeping with `visible` on screen, always
    /// including all of `visible`.
    func kept(around visible: PreparedSpan, moving direction: Double) -> PreparedSpan {
        guard low <= visible.high, high >= visible.low else { return visible }
        let target = visible.target(moving: direction)
        return PreparedSpan(
            low: min(visible.low, max(low, target.low)),
            high: max(visible.high, min(high, target.high)))
    }

    /// Everything to prepare around this visible span.
    func target(moving direction: Double) -> PreparedSpan {
        let budget = PreparationBudget(viewport: high - low)
        return PreparedSpan(
            low: low - (direction < 0 ? budget.ahead : budget.side),
            high: high + (direction > 0 ? budget.ahead : budget.side))
    }

    /// This span one step closer to what `visible` calls for inside `content`,
    /// or `nil` once it is there. A motion is served before what lies behind.
    func grown(
        around visible: PreparedSpan, within content: PreparedSpan, moving direction: Double
    ) -> PreparedSpan? {
        let target = visible.target(moving: direction)
        let lowest = max(content.low, target.low)
        let highest = min(content.high, target.high)
        let step = PreparationBudget(viewport: visible.high - visible.low).step
        guard step > 0 else { return nil }
        let below = low > lowest
        let above = high < highest
        guard below || above else { return nil }
        let up =
            if direction > 0 { above } else if direction < 0 { !below } else {
                above && (!below || high - visible.high <= visible.low - low)
            }
        var next = self
        if up { next.high = min(highest, high + step) } else { next.low = max(lowest, low - step) }
        return next
    }
}

extension Rect {
    var horizontalSpan: PreparedSpan {
        PreparedSpan(low: origin.x, high: origin.x + size.width)
    }
    var verticalSpan: PreparedSpan {
        PreparedSpan(low: origin.y, high: origin.y + size.height)
    }
    init(horizontal: PreparedSpan, vertical: PreparedSpan) {
        self.init(
            x: horizontal.low, y: vertical.low,
            width: max(0, horizontal.high - horizontal.low),
            height: max(0, vertical.high - vertical.low))
    }
}

/// The document of a collection, which exists only where it is prepared.
@MainActor
final class CollectionDocument: View {
    /// Makes the items `rect` meets exist and returns the area they cover.
    var prepare: ((Rect) -> Rect)?

    override init() {
        super.init()
        preparedContentRect = .zero
    }

    override func prepareContent(in rect: Rect) {
        super.prepareContent(in: prepare?(rect) ?? rect)
    }
}

final class PreparingScrollView {
    weak var view: ScrollView?
    /// Whether the view has more to prepare.
    var pending = true
    init(_ view: ScrollView) { self.view = view }
}

extension UIContext {
    /// Give `view` a step of preparation in each coming frame until it has
    /// none left.
    func requestPreparation(for view: ScrollView) {
        if let entry = preparingScrollViews[ObjectIdentifier(view)] {
            entry.pending = true
        } else {
            preparingScrollViews[ObjectIdentifier(view)] = PreparingScrollView(view)
        }
        requestFrame()
    }

    /// Whether a scroll view on screen has more to prepare. One off screen
    /// waits, and the change that shows it asks for a frame itself.
    var needsPreparation: Bool {
        preparingScrollViews.values.contains { $0.pending && $0.view?.isInVisibleWindow == true }
    }

    /// One bounded step for every scroll view on screen. It follows the
    /// frame's input and motion, so neither ever waits for it.
    func prepareContent() {
        guard !preparingScrollViews.isEmpty else { return }
        for (id, entry) in preparingScrollViews {
            guard let view = entry.view else {
                preparingScrollViews[id] = nil
                continue
            }
            guard entry.pending, view.isInVisibleWindow else { continue }
            entry.pending = view.prepareAhead()
        }
    }

    /// Release what the context can make again: content prepared beyond the
    /// visible area and decoded images. Hosts call this when the system runs
    /// short of memory.
    public func handleMemoryPressure() {
        imageRequests.handleMemoryPressure()
        for entry in preparingScrollViews.values {
            entry.view?.releasePreparedContent()
            entry.pending = false
        }
    }
}
