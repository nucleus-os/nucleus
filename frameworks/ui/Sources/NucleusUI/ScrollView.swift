internal import Layers
public import NucleusGeometry

/// Which scroll indicators a scroll view shows.
public struct ScrollIndicators: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }

    public static let vertical = ScrollIndicators(rawValue: 1 << 0)
    public static let horizontal = ScrollIndicators(rawValue: 1 << 1)
    public static let both: ScrollIndicators = [.vertical, .horizontal]
}

/// The externally observable phase of one scroll interaction.
public enum ScrollInteractionPhase: Sendable, Equatable {
    case idle
    /// A pointer, touch, touchpad, or wheel is moving the content.
    case dragging
    /// The content is coming to rest after a drag ended.
    case decelerating
    /// `setContentOffset(_:animated:)` is moving the content.
    case animating
}

/// The clipping container a scroll view scrolls.
///
/// `NSClipView`'s role: it clips, and its `bounds.origin` *is* the scroll
/// position. Scrolling is one retained property mutation on this view; the
/// document inside neither moves nor redraws.
@MainActor
public final class ClipView: View {
    isolated deinit {}

    public override init() {
        super.init()
        clipsToBounds = true
    }
}

/// A scrolling container: a clip view, a document view, and retained indicators.
///
/// Virtualization belongs to containers that understand their item geometry,
/// such as `ListView` and `VirtualGridView`, rather than this arbitrary document
/// viewport.
@MainActor
open class ScrollView: View {
    public let clipView = ClipView()
    public let verticalScrollIndicator = ScrollIndicator(axis: .vertical)
    public let horizontalScrollIndicator = ScrollIndicator(axis: .horizontal)

    /// The scrolled content. Assigning replaces whatever was there.
    public var documentView: View? {
        get { clipView.childViews.first { $0.childSlot == .document } }
        set {
            guard newValue !== documentView else { return }
            if let newValue, !clipView.canAdopt(newValue) { return }
            documentView?.removeFromSuperview()
            if let newValue { clipView.appendChild(newValue, in: .document) }
            setNeedsLayout()
            clampScrollPosition()
        }
    }

    public var indicators: ScrollIndicators = .vertical {
        didSet {
            guard indicators != oldValue else { return }
            updateIndicatorGeometry()
            updateIndicatorVisibility()
        }
    }

    /// Axes on which content may move. Indicators are presentation policy;
    /// this value is the independent interaction and programmatic-scrolling
    /// policy.
    public var scrollableAxes: ScrollIndicators = .both {
        didSet {
            guard scrollableAxes != oldValue else { return }
            clampScrollPosition()
        }
    }

    public var indicatorVisibilityPolicy: ScrollIndicatorVisibilityPolicy = .automatic {
        didSet {
            guard indicatorVisibilityPolicy != oldValue else { return }
            updateIndicatorVisibility()
        }
    }

    /// How far one wheel notch scrolls. Continuous devices report their own
    /// deltas and bypass this.
    public var lineScrollDistance: Double = 40 {
        didSet {
            if !lineScrollDistance.isFinite || lineScrollDistance < 0 {
                lineScrollDistance = 0
            }
        }
    }

    /// Whether the user can scroll the content by pointer, touch, touchpad,
    /// wheel, or the indicators. Programmatic scrolling is unaffected, as with
    /// `UIScrollView.isScrollEnabled`.
    public var isScrollEnabled = true {
        didSet {
            guard !isScrollEnabled, oldValue else { return }
            dragLocation = nil
            dragTimestampNanoseconds = nil
            if interactionPhase == .dragging || interactionPhase == .decelerating {
                cancelKineticScrolling()
                finishInteraction()
            }
        }
    }

    /// Scrollable space around the document, as `UIScrollView.contentInset`:
    /// the offset ranges from `-left` and `-top` to the document's far edges
    /// plus `right` and `bottom`.
    public var contentInsets: EdgeInsets = .zero {
        didSet {
            guard contentInsets != oldValue else { return }
            clampScrollPosition()
        }
    }

    /// Called after the scroll position changes, whatever moved it.
    public var onScroll: ((Point) -> Void)?
    package var onInternalScroll: ((Point) -> Void)?

    /// Called after `interactionPhase` changes, with the phase it left.
    public var onInteractionPhaseChange: ((_ previous: ScrollInteractionPhase) -> Void)?

    /// Chooses where the content comes to rest after a drag or a wheel step,
    /// as `UIScrollViewDelegate`'s `scrollViewWillEndDragging` does: given the
    /// offset the content would naturally stop at and the release velocity in
    /// points per second, return the offset to settle at instead. Paging and
    /// snap points are built on it. The result is clamped to the scrollable
    /// range. When `nil`, content stops where it naturally would.
    public var restingOffset: ((_ proposed: Point, _ velocity: Point) -> Point)?

    public private(set) var interactionPhase: ScrollInteractionPhase = .idle {
        didSet {
            guard interactionPhase != oldValue else { return }
            onInteractionPhaseChange?(oldValue)
        }
    }
    /// Points per second in content-offset coordinates.
    public private(set) var scrollVelocity: Point = .zero
    /// Where the content is coming to rest while `interactionPhase` is
    /// `.decelerating` or `.animating`; `nil` otherwise. It is set before the
    /// phase changes, so `onInteractionPhaseChange` can read it.
    public private(set) var restingTarget: Point?

    private static let indicatorThickness: Double = 4
    private static let indicatorHitThickness: Double = 12
    private static let indicatorInset: Double = 2
    private static let indicatorMinimumLength: Double = 24
    private static let kineticVelocityThreshold: Double = 30
    private static let kineticDeceleration: Double = 2_500
    /// How far a captured drag travels along a scrollable axis before the
    /// scroll view takes it from the view that captured it.
    private static let dragTakeoverDistance: Double = 8
    private static let settleDuration: Double = 0.25

    private var dragLocation: Point?
    private var dragTimestampNanoseconds: UInt64?
    private var continuousTimestampNanoseconds: UInt64?
    private var kineticHandle: AnimationHandle?
    private var motion: ScrollMotion?
    private var appliedProgress = 0.0
    /// The motion the renderer presents between UI frames.
    private var presented: PresentedScroll?

    private struct PresentedScroll: Equatable {
        var motion: PresentedMotion
        var from: Point
        var to: Point
        var thumbs: [ScrollAxis: ClosedThumbRange]
    }

    private struct ClosedThumbRange: Equatable {
        var from: Double
        var to: Double
    }
    private var indicatorFadeGeneration: UInt64 = 0
    /// The last movement of the offset, whose sign decides which side is
    /// prepared first.
    private var scrollDirection: Point = .zero
    private var isPreparing = false
    /// Set when the document declines more or memory is short.
    private var isPreparationPaused = false
    /// Whether the document's geometry is changing under a held offset, so
    /// that a scroll must not prepare content by the old one.
    var isReconcilingGeometry = false
    /// Names the content a coverage was reported for.
    var contentGeneration: UInt64 { 0 }

    public override init() {
        super.init()
        clipsToBounds = true
        addSubview(clipView)
        addSubview(verticalScrollIndicator)
        addSubview(horizontalScrollIndicator)

        verticalScrollIndicator.onBeginInteraction = { [weak self] in
            self?.beginIndicatorInteraction()
        }
        horizontalScrollIndicator.onBeginInteraction = { [weak self] in
            self?.beginIndicatorInteraction()
        }
        verticalScrollIndicator.onEndInteraction = { [weak self] in
            self?.endDirectInteraction()
        }
        horizontalScrollIndicator.onEndInteraction = { [weak self] in
            self?.endDirectInteraction()
        }
        verticalScrollIndicator.onDragProgress = { [weak self] progress in
            guard let self, self.isScrollEnabled else { return }
            let minimum = self.minimumOffset.y
            self.contentOffset.y = minimum + (self.maximumOffset.y - minimum) * progress
        }
        horizontalScrollIndicator.onDragProgress = { [weak self] progress in
            guard let self, self.isScrollEnabled else { return }
            let minimum = self.minimumOffset.x
            self.contentOffset.x = minimum + (self.maximumOffset.x - minimum) * progress
        }
        verticalScrollIndicator.onPage = { [weak self] direction in
            self?.page(axis: .vertical, direction: direction)
        }
        horizontalScrollIndicator.onPage = { [weak self] direction in
            self?.page(axis: .horizontal, direction: direction)
        }

        updateIndicatorVisibility()
    }

    isolated deinit {
        kineticHandle?.cancel()
        uiContext.cancelAnimations(owner: verticalScrollIndicator)
        uiContext.cancelAnimations(owner: horizontalScrollIndicator)
        uiContext.preparingScrollViews[ObjectIdentifier(self)] = nil
    }

    /// End direct and animated interaction before the same view can be reused.
    open override func retainedHierarchyWillDetach() {
        super.retainedHierarchyWillDetach()
        cancelKineticScrolling()
        dragLocation = nil
        dragTimestampNanoseconds = nil
        continuousTimestampNanoseconds = nil
        scrollVelocity = .zero
        restingTarget = nil
        interactionPhase = .idle
        indicatorFadeGeneration &+= 1
        uiContext.cancelAnimations(owner: verticalScrollIndicator)
        uiContext.cancelAnimations(owner: horizontalScrollIndicator)
        updateIndicatorVisibility()
    }

    // MARK: - Scroll position

    /// The scroll position is the clip view's bounds origin.
    public var contentOffset: Point {
        get { clipView.boundsOrigin }
        set {
            let clamped = clampedOffset(newValue)
            guard clamped != clipView.boundsOrigin else { return }
            let before = clipView.boundsOrigin
            clipView.boundsOrigin = clamped
            updateIndicatorGeometry()
            notifyScroll(from: before, to: clamped)
        }
    }

    public var contentSize: Size {
        documentView?.frame.size ?? .zero
    }

    /// The smallest offset: the negated leading and top content insets.
    public var minimumOffset: Point {
        Point(x: -contentInsets.left, y: -contentInsets.top)
    }

    /// The largest offset: where the document's far edges, plus the trailing
    /// and bottom content insets, meet the visible area's.
    public var maximumOffset: Point {
        let visible = clipView.frame.size
        let content = contentSize
        let minimum = minimumOffset
        return Point(
            x: max(minimum.x, content.width - visible.width + contentInsets.right),
            y: max(minimum.y, content.height - visible.height + contentInsets.bottom))
    }

    private func clampedOffset(_ offset: Point) -> Point {
        let minimum = minimumOffset
        let maximum = maximumOffset
        let x = offset.x.isFinite ? offset.x : 0
        let y = offset.y.isFinite ? offset.y : 0
        return Point(
            x: scrollableAxes.contains(.horizontal)
                ? min(max(minimum.x, x), maximum.x)
                : minimum.x,
            y: scrollableAxes.contains(.vertical)
                ? min(max(minimum.y, y), maximum.y)
                : minimum.y)
    }

    /// Moves the content to `offset`, clamped to the scrollable range. An
    /// animated move eases out over a quarter second in the `.animating`
    /// phase, and a drag, wheel, or another move cancels it.
    public func setContentOffset(_ offset: Point, animated: Bool) {
        cancelKineticScrolling()
        dragLocation = nil
        dragTimestampNanoseconds = nil
        let target = clampedOffset(offset)
        guard animated, !uiContext.environment.reducesMotion, target != contentOffset else {
            contentOffset = target
            if interactionPhase != .idle { finishInteraction() }
            return
        }
        animate(to: target, duration: ScrollView.settleDuration, phase: .animating)
    }

    /// Shows the indicators of every scrollable axis briefly, as
    /// `UIScrollView.flashScrollIndicators()` does.
    public func flashScrollIndicators() {
        indicatorFadeGeneration &+= 1
        for (indicator, axis) in [
            (verticalScrollIndicator, ScrollAxis.vertical),
            (horizontalScrollIndicator, ScrollAxis.horizontal),
        ] where indicatorIsAvailable(axis) && indicatorVisibilityPolicy != .never {
            indicator.isHidden = false
            indicator.alphaValue = 1
        }
        guard interactionPhase == .idle, indicatorVisibilityPolicy != .always else { return }
        fadeIndicators(duration: 0.75)
    }

    public func clampScrollPosition() {
        let clamped = clampedOffset(clipView.boundsOrigin)
        if clamped != clipView.boundsOrigin {
            let before = clipView.boundsOrigin
            clipView.boundsOrigin = clamped
            notifyScroll(from: before, to: clamped)
        }
        updateIndicatorGeometry()
    }

    private func notifyScroll(from before: Point, to offset: Point) {
        scrollDirection = Point(x: offset.x - before.x, y: offset.y - before.y)
        isPreparationPaused = false
        prepareVisibleContent()
        onInternalScroll?(offset)
        onScroll?(offset)
    }

    /// Scroll the minimum distance needed to reveal a document-space rectangle.
    @discardableResult
    public func scrollToVisible(_ rect: Rect) -> Bool {
        let visible = Rect(origin: contentOffset, size: clipView.frame.size)
        var offset = contentOffset

        if rect.origin.x < visible.origin.x {
            offset.x = rect.origin.x
        } else if rect.origin.x + rect.size.width
            > visible.origin.x + visible.size.width
        {
            offset.x = rect.origin.x + rect.size.width - visible.size.width
        }

        if rect.origin.y < visible.origin.y {
            offset.y = rect.origin.y
        } else if rect.origin.y + rect.size.height
            > visible.origin.y + visible.size.height
        {
            offset.y = rect.origin.y + rect.size.height - visible.size.height
        }

        let before = contentOffset
        contentOffset = offset
        return contentOffset != before
    }

    // MARK: - Layout

    open override func layout() {
        clipView.frame = Rect(origin: .zero, size: bounds.size)

        let hit = ScrollView.indicatorHitThickness
        verticalScrollIndicator.frame = Rect(
            x: max(0, bounds.size.width - hit),
            y: 0,
            width: min(hit, bounds.size.width),
            height: bounds.size.height)
        horizontalScrollIndicator.frame = Rect(
            x: 0,
            y: max(0, bounds.size.height - hit),
            width: bounds.size.width,
            height: min(hit, bounds.size.height))

        clampScrollPosition()
        prepareVisibleContent()
    }

    // MARK: - Prepared content

    /// The visible part of the document, in its coordinates.
    private var visibleContent: Rect {
        let content = Rect(origin: .zero, size: contentSize)
        let shown = Rect(origin: contentOffset, size: clipView.frame.size)
        func clip(_ span: PreparedSpan, to limit: PreparedSpan) -> PreparedSpan {
            let low = min(max(limit.low, span.low), limit.high)
            return PreparedSpan(low: low, high: max(low, min(limit.high, span.high)))
        }
        return Rect(
            horizontal: clip(shown.horizontalSpan, to: content.horizontalSpan),
            vertical: clip(shown.verticalSpan, to: content.verticalSpan))
    }

    private var motionDirection: Point {
        interactionPhase == .idle ? .zero : scrollDirection
    }

    /// Prepare the visible area, which cannot wait, and release what has
    /// fallen too far behind. `keepingRest` decides whether content prepared
    /// beyond the visible area stays.
    func prepareVisibleContent(refreshing: Bool = false, keepingRest: Bool = true) {
        guard !isReconcilingGeometry, let document = documentView,
            let prepared = document.preparedContentRect
        else { return }
        let visible = visibleContent
        let direction = motionDirection
        let wanted =
            keepingRest && !prepared.isEmpty
            ? Rect(
                horizontal: prepared.horizontalSpan.kept(
                    around: visible.horizontalSpan, moving: direction.x),
                vertical: prepared.verticalSpan.kept(
                    around: visible.verticalSpan, moving: direction.y))
            : visible
        if refreshing || wanted != prepared { prepare(wanted, in: document) }
        if nextPreparation != nil { uiContext.requestPreparation(for: self) }
    }

    private func prepare(_ rect: Rect, in document: View) {
        isPreparing = true
        document.prepareContent(in: rect)
        isPreparing = false
    }

    /// What one more step would prepare, or `nil` with nothing left to do.
    private var nextPreparation: Rect? {
        guard !isPreparationPaused, let prepared = documentView?.preparedContentRect,
            !clipView.frame.isEmpty
        else { return nil }
        let visible = visibleContent
        let content = Rect(origin: .zero, size: contentSize)
        let vertical = prepared.verticalSpan.grown(
            around: visible.verticalSpan, within: content.verticalSpan,
            moving: motionDirection.y)
        let horizontal = prepared.horizontalSpan.grown(
            around: visible.horizontalSpan, within: content.horizontalSpan,
            moving: motionDirection.x)
        guard vertical != nil || horizontal != nil else { return nil }
        return Rect(
            horizontal: horizontal ?? prepared.horizontalSpan,
            vertical: vertical ?? prepared.verticalSpan)
    }

    /// Prepare one more step. Returns whether more remains.
    func prepareAhead() -> Bool {
        guard let document = documentView, let next = nextPreparation else { return false }
        let before = document.preparedContentRect
        prepare(next, in: document)
        guard document.preparedContentRect != before else {
            isPreparationPaused = true
            return false
        }
        // The renderer may now go further without the UI.
        if motion != nil { presentMotion() }
        return nextPreparation != nil
    }

    /// Keep only what is visible, until the next scroll.
    func releasePreparedContent() {
        guard let document = documentView, document.preparedContentRect != nil else { return }
        isPreparationPaused = true
        prepare(visibleContent, in: document)
    }

    /// The document's owner changed what is prepared.
    func preparedContentDidChange(of document: View) {
        guard !isPreparing, document === documentView else { return }
        isPreparationPaused = false
        setNeedsLayout()
        if nextPreparation != nil { uiContext.requestPreparation(for: self) }
    }

    // MARK: - Events

    open override func handleEvent(_ event: Event) -> EventHandling {
        guard isScrollEnabled else { return .notHandled }
        switch event.type {
        case .scrollWheel:
            return handleScrollWheel(event)
        case .pointerDown, .touchDown:
            beginDrag(at: event.location, timestampNanoseconds: event.timestampNanoseconds)
            return .handled
        case .pointerDragged, .touchMoved:
            return continueDrag(
                to: event.location,
                timestampNanoseconds: event.timestampNanoseconds)
        case .pointerUp, .touchUp:
            guard dragLocation != nil else { return .notHandled }
            dragLocation = nil
            dragTimestampNanoseconds = nil
            startKineticScrollingIfNeeded()
            return .handled
        case .touchCancelled:
            guard dragLocation != nil else { return .notHandled }
            dragLocation = nil
            dragTimestampNanoseconds = nil
            cancelKineticScrolling()
            finishInteraction()
            return .handled
        default:
            return .notHandled
        }
    }

    /// Takes a drag that began on a view inside the content once it travels
    /// far enough along an axis that can scroll.
    open override func shouldTakeCapturedSequence(
        _ event: Event, startedAt start: Point
    ) -> Bool {
        guard isScrollEnabled, dragLocation == nil else { return false }
        let minimum = minimumOffset
        let maximum = maximumOffset
        let horizontal =
            scrollableAxes.contains(.horizontal) && maximum.x > minimum.x
            ? abs(event.location.x - start.x) : 0
        let vertical =
            scrollableAxes.contains(.vertical) && maximum.y > minimum.y
            ? abs(event.location.y - start.y) : 0
        guard max(horizontal, vertical) >= ScrollView.dragTakeoverDistance else { return false }
        beginDrag(at: start, timestampNanoseconds: event.timestampNanoseconds)
        return true
    }

    private func handleScrollWheel(_ event: Event) -> EventHandling {
        if event.scrollPhase == .mayBegin {
            // Fingers resting on the trackpad stop a glide. An ancestor
            // scroll view may be the one gliding, so the event goes on.
            if interactionPhase == .decelerating {
                catchUp(to: event.timestampNanoseconds)
                cancelKineticScrolling()
                finishInteraction()
            }
            return .notHandled
        }
        if event.scrollMomentumPhase != .none {
            return handleScrollMomentum(event)
        }
        if event.scrollPhase == .ended || event.scrollPhase == .cancelled {
            continuousTimestampNanoseconds = nil
            // The platform's own momentum, if any, arrives as momentum-phase
            // events; a cancelled gesture carries no fling at all.
            guard !event.deliversScrollMomentum, event.scrollPhase == .ended else {
                scrollVelocity = .zero
                finishInteraction()
                return .notHandled
            }
            let started = startKineticScrollingIfNeeded()
            return started ? .handled : .notHandled
        }

        catchUp(to: event.timestampNanoseconds)
        cancelKineticScrolling()
        interactionPhase = .dragging
        showIndicators()

        let distance = event.scrollDistance(lineHeight: lineScrollDistance)
        let before = contentOffset
        contentOffset = Point(
            x: before.x + distance.x,
            y: before.y + distance.y)
        let actualDelta = Point(
            x: contentOffset.x - before.x,
            y: contentOffset.y - before.y)

        if event.hasPreciseScrollingDeltas {
            updateContinuousVelocity(of: event, distance: distance, moved: actualDelta)
        } else {
            scrollVelocity = .zero
            continuousTimestampNanoseconds = nil
            // A wheel notch has no velocity; its direction stands in for one,
            // so a resting offset can step to the next page or snap point.
            if !settle(
                velocity: Point(
                    x: distance.x.sign == .minus ? -1 : distance.x == 0 ? 0 : 1,
                    y: distance.y.sign == .minus ? -1 : distance.y == 0 ? 0 : 1),
                fling: false)
            {
                finishInteraction()
            }
        }

        // At a bound the event remains available to an ancestor scroll view.
        return actualDelta == .zero ? .notHandled : .handled
    }

    /// Platform momentum: the platform owns the deceleration curve, so its
    /// deltas apply directly and nothing is synthesized on top.
    private func handleScrollMomentum(_ event: Event) -> EventHandling {
        cancelKineticScrolling()
        continuousTimestampNanoseconds = nil
        scrollVelocity = .zero
        if event.scrollMomentumPhase == .ended || event.scrollMomentumPhase == .cancelled {
            if !settle(velocity: .zero, fling: false) {
                finishInteraction()
            }
            return .handled
        }
        interactionPhase = .decelerating
        showIndicators()
        let distance = event.scrollDistance(lineHeight: lineScrollDistance)
        let before = contentOffset
        contentOffset = Point(
            x: before.x + distance.x,
            y: before.y + distance.y)
        // Momentum that reaches a bound stays here: an ancestor scroll view
        // should not inherit the tail of a fling it never received.
        return .handled
    }

    private func beginDrag(at location: Point, timestampNanoseconds: UInt64) {
        catchUp(to: timestampNanoseconds)
        cancelKineticScrolling()
        interactionPhase = .dragging
        scrollVelocity = .zero
        dragLocation = location
        dragTimestampNanoseconds = timestampNanoseconds
        showIndicators()
    }

    private func continueDrag(
        to location: Point,
        timestampNanoseconds: UInt64
    ) -> EventHandling {
        guard let previous = dragLocation else { return .notHandled }
        let before = contentOffset
        contentOffset = Point(
            x: before.x - (location.x - previous.x),
            y: before.y - (location.y - previous.y))
        dragLocation = location
        let actualDelta = Point(
            x: contentOffset.x - before.x,
            y: contentOffset.y - before.y)
        updateVelocity(
            actualDelta,
            from: dragTimestampNanoseconds,
            to: timestampNanoseconds)
        dragTimestampNanoseconds = timestampNanoseconds
        return actualDelta == .zero ? .notHandled : .handled
    }

    /// Follow every sample `event` merged. A late frame can hold a whole
    /// flick, whose speed is known only between its samples. An axis that
    /// did not move, at its limit, has no speed.
    private func updateContinuousVelocity(of event: Event, distance: Point, moved: Point) {
        func moving(_ delta: Point) -> Point {
            Point(x: moved.x == 0 ? 0 : delta.x, y: moved.y == 0 ? 0 : delta.y)
        }
        var remaining = distance
        for sample in event.coalescedEvents {
            let delta = sample.scrollDistance(lineHeight: lineScrollDistance)
            remaining = Point(x: remaining.x - delta.x, y: remaining.y - delta.y)
            updateContinuousVelocity(
                moving(delta), timestampNanoseconds: sample.timestampNanoseconds)
        }
        updateContinuousVelocity(
            event.coalescedEvents.isEmpty ? moved : moving(remaining),
            timestampNanoseconds: event.timestampNanoseconds)
    }

    private func updateContinuousVelocity(
        _ delta: Point,
        timestampNanoseconds: UInt64
    ) {
        updateVelocity(
            delta,
            from: continuousTimestampNanoseconds,
            to: timestampNanoseconds)
        continuousTimestampNanoseconds = timestampNanoseconds
    }

    private func updateVelocity(
        _ delta: Point,
        from previousTimestamp: UInt64?,
        to timestamp: UInt64
    ) {
        guard let previousTimestamp, timestamp > previousTimestamp else { return }
        let seconds = Double(timestamp - previousTimestamp) / 1_000_000_000
        guard seconds > 0, seconds.isFinite else { return }
        let instantaneous = Point(
            x: delta.x / seconds,
            y: delta.y / seconds)
        guard instantaneous.x.isFinite, instantaneous.y.isFinite else { return }
        // A stable low-pass sample avoids one noisy packet deciding the fling.
        scrollVelocity = Point(
            x: scrollVelocity.x * 0.25 + instantaneous.x * 0.75,
            y: scrollVelocity.y * 0.25 + instantaneous.y * 0.75)
    }

    @discardableResult
    private func startKineticScrollingIfNeeded() -> Bool {
        dragLocation = nil
        dragTimestampNanoseconds = nil
        if settle(velocity: scrollVelocity, fling: true) { return true }
        scrollVelocity = .zero
        finishInteraction()
        return false
    }

    /// Brings the content to rest after a drag or wheel step: a fling glides
    /// on, and `restingOffset` may move the stop. Returns whether the content
    /// is now moving to its resting offset.
    private func settle(velocity: Point, fling: Bool) -> Bool {
        let speed = (velocity.x * velocity.x + velocity.y * velocity.y).squareRoot()
        let glides =
            fling && speed >= ScrollView.kineticVelocityThreshold
            && !uiContext.environment.reducesMotion
        let start = contentOffset
        var duration = ScrollView.settleDuration
        var proposed = start
        if glides {
            duration = min(1, max(0.15, speed / ScrollView.kineticDeceleration))
            proposed = Point(
                x: start.x + velocity.x * duration * 0.5,
                y: start.y + velocity.y * duration * 0.5)
        }
        // A drag released too slowly to glide has no velocity to choose a
        // direction by; a wheel step's direction stands in for one.
        let restingVelocity = fling && !glides ? Point.zero : velocity
        let target = clampedOffset(restingOffset?(proposed, restingVelocity) ?? proposed)
        guard target != start else { return false }
        cancelKineticScrolling()
        if uiContext.environment.reducesMotion {
            contentOffset = target
            scrollVelocity = .zero
            finishInteraction()
            return true
        }
        animate(to: target, duration: duration, phase: .decelerating)
        return true
    }

    var preparedCoverage: ScrollCoverage {
        ScrollCoverage(
            snapshot: contentGeneration,
            rect: documentView?.preparedContentRect ?? Rect(origin: .zero, size: contentSize))
    }

    var presentationIntent: ScrollPresentationIntent? {
        guard let motion, attachmentGeneration == motion.attachment,
            documentView?.id == motion.document,
            documentView?.attachmentGeneration == motion.documentAttachment
        else { return nil }
        return ScrollPresentationIntent(
            motion: motion,
            geometryRevision: max(
                dirtyGenerations.geometry, clipView.dirtyGenerations.geometry,
                documentView?.dirtyGenerations.geometry ?? 0),
            offsetRevision: clipView.dirtyGenerations.scrolling,
            viewport: clipView.frame.size, content: contentSize,
            minimum: minimumOffset, maximum: maximumOffset,
            axes: scrollableAxes, coverage: preparedCoverage)
    }

    /// Recheck the grant before any callback. A sample outside the prepared
    /// range requests a synchronous UI update. Moving the offset prepares the
    /// visible area before observers or publication see the move.
    @discardableResult
    func applyPresentation(_ result: ScrollPresentationIntent.Result) -> Bool {
        guard result.intent == presentationIntent, result.progress > appliedProgress else {
            return false
        }
        appliedProgress = result.progress
        switch result.sample {
        case .covered(let offset):
            contentOffset = offset
        case .requiresPreparation(let offset):
            contentOffset = offset
            setNeedsLayout()
        }
        return true
    }

    private func animate(to target: Point, duration: Double, phase: ScrollInteractionPhase) {
        let next = ScrollMotion(
            id: uiContext.allocateGeneration(), view: id, attachment: attachmentGeneration,
            document: documentView?.id, documentAttachment: documentView?.attachmentGeneration,
            start: contentOffset, target: target, duration: duration)
        motion = next
        appliedProgress = 0
        restingTarget = target
        interactionPhase = phase
        guard motion == next else { return }
        showIndicators()
        let handle = uiContext.animateValue(
            owner: self,
            property: AnimationPropertyKey(rawValue: "scroll.kinetic"),
            from: 0,
            to: 1,
            options: ValueAnimationOptions(
                timing: AnimationTiming(duration: next.duration, curve: .bezier(.easeOut))),
            update: { [weak self] progress in
                guard let self, self.motion == next, let intent = self.presentationIntent,
                    let result = intent.sample(progress: progress)
                else { return }
                self.applyPresentation(result)
                self.presentMotion()
            },
            completion: { [weak self] _ in
                guard let self, self.motion == next else { return }
                self.endPresentedMotion()
                self.motion = nil
                self.kineticHandle = nil
                self.scrollVelocity = .zero
                self.finishInteraction()
            })
        if motion == next { kineticHandle = handle }
    }

    /// Hand the renderer the rest of the motion, as far as the content is
    /// prepared. Without it a busy UI would stop the content.
    private func presentMotion() {
        guard let id = kineticHandle?.id, let intent = presentationIntent,
            let motion = uiContext.presentedMotion(
                of: id, limit: max(appliedProgress, intent.coveredProgress))
        else { return }
        let from = intent.motion.start
        let to = intent.motion.target
        var next = PresentedScroll(motion: motion, from: from, to: to, thumbs: [:])
        for axis in [ScrollAxis.vertical, .horizontal] {
            guard let first = thumbPosition(axis, at: from), let last = thumbPosition(axis, at: to)
            else { continue }
            next.thumbs[axis] = ClosedThumbRange(from: first, to: last)
        }
        guard next != presented else { return }
        presented = next
        clipView.presentMotion(.scrollOffsetX, from: from.x, to: to.x, along: motion)
        clipView.presentMotion(.scrollOffsetY, from: from.y, to: to.y, along: motion)
        for (axis, range) in next.thumbs {
            indicator(axis).presentThumb(from: range.from, to: range.to, along: motion)
        }
    }

    private func endPresentedMotion() {
        guard let presented else { return }
        self.presented = nil
        clipView.endMotion(.scrollOffsetX)
        clipView.endMotion(.scrollOffsetY)
        for axis in presented.thumbs.keys { indicator(axis).endThumbMotion() }
    }

    private func indicator(_ axis: ScrollAxis) -> ScrollIndicator {
        axis == .vertical ? verticalScrollIndicator : horizontalScrollIndicator
    }

    /// Where the thumb of `axis` lies in its indicator with the content at
    /// `offset`.
    private func thumbPosition(_ axis: ScrollAxis, at offset: Point) -> Double? {
        guard let rect = indicatorRect(axis: axis, at: offset) else { return nil }
        return axis == .vertical
            ? rect.origin.y - verticalScrollIndicator.frame.origin.y
            : rect.origin.x - horizontalScrollIndicator.frame.origin.x
    }

    /// Bring the offset to what the renderer shows at `nanoseconds`, so what
    /// interrupts a motion starts from there however late the UI is.
    private func catchUp(to nanoseconds: UInt64) {
        guard let presented, let id = kineticHandle?.id, let intent = presentationIntent,
            let progress = uiContext.progress(of: id, at: nanoseconds),
            let result = intent.sample(progress: min(progress, presented.motion.limit))
        else { return }
        applyPresentation(result)
    }

    private func cancelKineticScrolling() {
        guard motion != nil else { return }
        endPresentedMotion()
        motion = nil
        let handle = kineticHandle
        kineticHandle = nil
        scrollVelocity = .zero
        handle?.cancel()
    }

    // MARK: - Indicators

    /// The vertical thumb in this scroll view's coordinates.
    public func verticalIndicatorRect() -> Rect? {
        indicatorRect(axis: .vertical)
    }

    /// The horizontal thumb in this scroll view's coordinates.
    public func horizontalIndicatorRect() -> Rect? {
        indicatorRect(axis: .horizontal)
    }

    private func indicatorRect(axis: ScrollAxis, at offset: Point? = nil) -> Rect? {
        let shown = offset ?? contentOffset
        let enabled =
            axis == .vertical
            ? indicators.contains(.vertical)
            : indicators.contains(.horizontal)
        guard enabled else { return nil }

        let minimum = axis == .vertical ? minimumOffset.y : minimumOffset.x
        let travel = (axis == .vertical ? maximumOffset.y : maximumOffset.x) - minimum
        guard travel > 0 else { return nil }
        let extent = axis == .vertical ? bounds.size.height : bounds.size.width
        let track = max(0, extent - ScrollView.indicatorInset * 2)
        guard track > 0 else { return nil }
        let visible =
            axis == .vertical
            ? clipView.frame.size.height
            : clipView.frame.size.width
        let proportion = visible / max(visible + travel, 1)
        let length = min(
            track,
            max(ScrollView.indicatorMinimumLength, track * proportion))
        let offset = (axis == .vertical ? shown.y : shown.x) - minimum
        let progress = min(max(0, offset / travel), 1)
        let position = ScrollView.indicatorInset + (track - length) * progress

        if axis == .vertical {
            return Rect(
                x: max(
                    0,
                    bounds.size.width
                        - ScrollView.indicatorThickness
                        - ScrollView.indicatorInset),
                y: position,
                width: ScrollView.indicatorThickness,
                height: length)
        }
        return Rect(
            x: position,
            y: max(
                0,
                bounds.size.height
                    - ScrollView.indicatorThickness
                    - ScrollView.indicatorInset),
            width: length,
            height: ScrollView.indicatorThickness)
    }

    private func updateIndicatorGeometry() {
        if let rect = verticalIndicatorRect() {
            verticalScrollIndicator.setThumbRect(
                Rect(
                    x: rect.origin.x - verticalScrollIndicator.frame.origin.x,
                    y: rect.origin.y - verticalScrollIndicator.frame.origin.y,
                    width: rect.size.width,
                    height: rect.size.height))
        } else {
            verticalScrollIndicator.setThumbRect(.zero)
        }
        if let rect = horizontalIndicatorRect() {
            horizontalScrollIndicator.setThumbRect(
                Rect(
                    x: rect.origin.x - horizontalScrollIndicator.frame.origin.x,
                    y: rect.origin.y - horizontalScrollIndicator.frame.origin.y,
                    width: rect.size.width,
                    height: rect.size.height))
        } else {
            horizontalScrollIndicator.setThumbRect(.zero)
        }
        updateIndicatorVisibility()
    }

    private func indicatorIsAvailable(_ axis: ScrollAxis) -> Bool {
        switch axis {
        case .vertical:
            indicators.contains(.vertical) && maximumOffset.y > minimumOffset.y
        case .horizontal:
            indicators.contains(.horizontal) && maximumOffset.x > minimumOffset.x
        }
    }

    private func updateIndicatorVisibility() {
        let visibleByPolicy: Bool
        switch indicatorVisibilityPolicy {
        case .always:
            visibleByPolicy = true
        case .automatic, .whileScrolling:
            visibleByPolicy = interactionPhase != .idle
        case .never:
            visibleByPolicy = false
        }
        setIndicator(
            verticalScrollIndicator,
            available: indicatorIsAvailable(.vertical),
            visible: visibleByPolicy)
        setIndicator(
            horizontalScrollIndicator,
            available: indicatorIsAvailable(.horizontal),
            visible: visibleByPolicy)
    }

    private func setIndicator(
        _ indicator: ScrollIndicator,
        available: Bool,
        visible: Bool
    ) {
        if available && visible {
            indicator.isHidden = false
            indicator.alphaValue = 1
        } else {
            indicator.alphaValue = 0
            indicator.isHidden = true
        }
    }

    private func showIndicators() {
        indicatorFadeGeneration &+= 1
        updateIndicatorVisibility()
    }

    private func finishInteraction() {
        restingTarget = nil
        interactionPhase = .idle
        switch indicatorVisibilityPolicy {
        case .automatic:
            fadeIndicators()
        case .always, .whileScrolling, .never:
            updateIndicatorVisibility()
        }
    }

    private func fadeIndicators(duration: Double = 0.25) {
        indicatorFadeGeneration &+= 1
        let generation = indicatorFadeGeneration
        for indicator in [verticalScrollIndicator, horizontalScrollIndicator]
        where !indicator.isHidden {
            uiContext.animateValue(
                owner: indicator,
                property: AnimationPropertyKey(rawValue: "scroll.indicator.opacity"),
                from: indicator.alphaValue,
                to: 0,
                options: ValueAnimationOptions(
                    timing: AnimationTiming(
                        duration: duration,
                        curve: .bezier(.easeOut))),
                update: { [weak self, weak indicator] alpha in
                    guard let self,
                        self.indicatorFadeGeneration == generation
                    else { return }
                    indicator?.alphaValue = alpha
                },
                completion: { [weak self, weak indicator] outcome in
                    guard let self,
                        self.indicatorFadeGeneration == generation,
                        outcome == .completed
                    else { return }
                    indicator?.isHidden = true
                })
        }
    }

    private func beginIndicatorInteraction() {
        guard isScrollEnabled else { return }
        cancelKineticScrolling()
        interactionPhase = .dragging
        scrollVelocity = .zero
        showIndicators()
    }

    private func endDirectInteraction() {
        scrollVelocity = .zero
        finishInteraction()
    }

    private func page(axis: ScrollAxis, direction: Int) {
        guard isScrollEnabled else { return }
        beginIndicatorInteraction()
        let delta: Double
        switch axis {
        case .vertical:
            delta = clipView.frame.size.height * 0.9 * Double(direction)
            contentOffset.y += delta
        case .horizontal:
            delta = clipView.frame.size.width * 0.9 * Double(direction)
            contentOffset.x += delta
        }
        endDirectInteraction()
    }
}
