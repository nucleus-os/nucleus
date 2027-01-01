internal import Layers
internal import BitmeadowAnimation
public import BitmeadowGeometry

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

/// Whether content follows a drag past an edge and springs back, along one
/// axis of a scroll view.
public enum ScrollElasticity: Sendable, Equatable {
    /// When there is content to scroll to along the axis.
    case automatic
    /// Even when all of the content is visible, as pull to refresh needs.
    case always
    case never
}

/// How quickly content a finger flicked slows down.
public enum ScrollDecelerationRate: Sendable, Equatable {
    case normal
    /// Stops soon, for content that snaps to pages or items.
    case fast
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
    /// At most one for each axis.
    var floatingContainers: [FloatingContainer] = []

    /// The scrolled content. Assigning replaces whatever was there.
    public var documentView: View? {
        get { clipView.childViews.first { $0.childSlot == .document } }
        set {
            guard newValue !== documentView else { return }
            if let newValue, !clipView.canAdopt(newValue) { return }
            endInteraction()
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

    /// Whether the user can scroll the content by panning, touchpad,
    /// wheel, or the indicators. Programmatic scrolling is unaffected, as with
    /// `UIScrollView.isScrollEnabled`.
    public var isScrollEnabled = true {
        didSet {
            panGestureRecognizer.isEnabled = isScrollEnabled
            guard !isScrollEnabled, oldValue else { return }
            press = nil
            if interactionPhase == .dragging || interactionPhase == .decelerating {
                endInteraction()
            }
        }
    }

    /// The recognizer that pans the content by touch. Set its `buttonMask`
    /// to `.left` to enable primary mouse button panning as well.
    /// Another recognizer can require it to fail, or wait for it. Corresponds
    /// to `UIScrollView.panGestureRecognizer`.
    public let panGestureRecognizer: PanGestureRecognizer = ScrollPanGestureRecognizer()

    /// Scrollable space around the document, as `UIScrollView.contentInset`:
    /// the offset ranges from `-left` and `-top` to the document's far edges
    /// plus `right` and `bottom`.
    public var contentInsets: EdgeInsets = .zero {
        didSet {
            guard contentInsets != oldValue else { return }
            clampScrollPosition()
            setNeedsLayout()
        }
    }

    /// Whether fingers may pull content past its top and bottom edges. A wheel
    /// with detents always stops there.
    public var verticalScrollElasticity: ScrollElasticity = .automatic {
        didSet {
            guard verticalScrollElasticity != oldValue else { return }
            clampScrollPosition()
        }
    }

    /// Whether fingers may pull content past its left and right edges.
    public var horizontalScrollElasticity: ScrollElasticity = .automatic {
        didSet {
            guard horizontalScrollElasticity != oldValue else { return }
            clampScrollPosition()
        }
    }

    /// How quickly content slows after a finger on it flicks it. A trackpad's
    /// glide has one rate.
    public var decelerationRate: ScrollDecelerationRate = .normal

    /// How far the content lies past its edges: negative past the top or left,
    /// positive past the bottom or right, and zero inside them. `onScroll`
    /// reports each change, so pull to refresh reads it there.
    public var overscroll: Point {
        let inside = clampedOffset(shownOffset)
        return Point(x: shownOffset.x - inside.x, y: shownOffset.y - inside.y)
    }

    /// Called after the scroll position changes, whatever moved it: once per
    /// frame while content moves, and with the offset it rests at.
    ///
    /// Without it, content that glides or animates moves on the renderer alone,
    /// and the application does no work for its frames.
    public var onScroll: ((Point) -> Void)? {
        didSet { if isMoving || session != nil { uiContext.requestFrame() } }
    }
    /// Told of the changes the UI sees. A motion shows it every one only with
    /// `followsEveryFrame`.
    package var onInternalScroll: ((Point) -> Void)?
    /// Whether what is shown depends on every offset of a motion.
    var followsEveryFrame = false

    /// Called after `interactionPhase` changes, with the phase it left.
    public var onInteractionPhaseChange: ((_ previous: ScrollInteractionPhase) -> Void)?

    /// Chooses where the content comes to rest after a drag or a wheel step,
    /// as `UIScrollViewDelegate`'s `scrollViewWillEndDragging` does: given the
    /// offset the content would naturally stop at and the release velocity in
    /// points per second, return the offset to settle at instead. Paging and
    /// snap points are built on it. The result is clamped to the scrollable
    /// range. When `nil`, or when it returns the proposal, content moves as it
    /// naturally would.
    public var restingOffset: ((_ proposed: Point, _ velocity: Point) -> Point)?

    public private(set) var interactionPhase: ScrollInteractionPhase = .idle {
        didSet {
            guard interactionPhase != oldValue else { return }
            onInteractionPhaseChange?(oldValue)
        }
    }
    /// How fast the content moves, in points per second of offset.
    public private(set) var scrollVelocity: Point = .zero
    /// Where the content is coming to rest while `interactionPhase` is
    /// `.decelerating` or `.animating`; `nil` otherwise. It is set before the
    /// phase changes, so `onInteractionPhaseChange` can read it.
    public private(set) var restingTarget: Point?

    private static let indicatorThickness: Double = 4
    private static let indicatorHitThickness: Double = 12
    private static let indicatorInset: Double = 2
    private static let indicatorMinimumLength: Double = 24
    /// The shortest thumb while it shrinks against its edge.
    private static let indicatorOverscrolledLength: Double = 8

    /// A finger or pointer on the content.
    private enum Press { case still, scrolling }

    private var press: Press?
    private var motion = ScrollState(
        horizontal: ScrollEngine(
            limits: ScrollLimits(low: 0, high: 0, viewport: 1, isElastic: false)),
        vertical: ScrollEngine(
            limits: ScrollLimits(low: 0, high: 0, viewport: 1, isElastic: false)))
    private var horizontal: ScrollEngine {
        get { motion.horizontal }
        set { motion.horizontal = newValue }
    }
    private var vertical: ScrollEngine {
        get { motion.vertical }
        set { motion.vertical = newValue }
    }
    /// Who moves the content while input reaches it without the UI. `motion`
    /// is then what the UI took in last.
    private var session: ScrollSession?
    /// What a trackpad gesture in progress does here.
    private enum Gesture {
        case scrolls
        /// An ancestor scrolls it, since this view began at its limit.
        case passes
    }
    private var gesture: Gesture?
    /// Whether the platform's momentum has already been answered by a bounce.
    private var ignoresMomentum = false
    /// Whether that answer is a glide of this view's own, which ends with the
    /// platform's.
    private var replacesMomentum = false
    /// Whether the motion begins with the next frame, for lack of a time.
    private var motionAwaitsFrame = false
    private var motionID: UInt64 = 0
    /// The time the offset was last brought up to between frames.
    private var caughtUpTime: UInt64 = 0
    private var isCatchingUp = false
    /// The motion the renderer presents between UI frames.
    private var presented: PresentedScroll?

    private struct PresentedScroll: Equatable {
        var id: UInt64
        var axes: [PresentedAxis]
    }

    private struct PresentedAxis: Equatable {
        var axis: ScrollAxis
        var began: UInt64
        var content: ScrollTrack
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
        panGestureRecognizer.buttonMask = []
        addGestureRecognizer(panGestureRecognizer)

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
        uiContext.cancelAnimations(owner: verticalScrollIndicator)
        uiContext.cancelAnimations(owner: horizontalScrollIndicator)
        uiContext.preparingScrollViews[ObjectIdentifier(self)] = nil
        uiContext.movingScrollViews[ObjectIdentifier(self)] = nil
    }

    /// End direct and animated interaction before the same view can be reused.
    open override func retainedHierarchyWillDetach() {
        super.retainedHierarchyWillDetach()
        stopMotion()
        press = nil
        gesture = nil
        show(clampedOffset(shownOffset))
        restingTarget = nil
        interactionPhase = .idle
        indicatorFadeGeneration &+= 1
        uiContext.cancelAnimations(owner: verticalScrollIndicator)
        uiContext.cancelAnimations(owner: horizontalScrollIndicator)
        updateIndicatorVisibility()
    }

    /// Whether content may follow the fingers while the main actor is busy.
    ///
    /// The first events of a gesture reach the scroll view through
    /// ``View/handleEvent(_:)``. On a host that receives input elsewhere than
    /// on the main actor, the rest then moves the content directly, and the
    /// scroll view learns of it as it runs. A subclass that handles scroll
    /// events itself overrides this to return `false`, and gets each one.
    /// Corresponds to `NSView.isCompatibleWithResponsiveScrolling`.
    open class var isCompatibleWithResponsiveScrolling: Bool { true }

    // MARK: - Scroll position

    /// The scroll position is the clip view's bounds origin. It lies outside
    /// `minimumOffset` and `maximumOffset` only while fingers hold content past
    /// an edge or it springs back. Setting it clamps to them and ends a motion
    /// in progress.
    public var contentOffset: Point {
        get {
            // The renderer may have moved the content since the last frame.
            catchUpWithDisplay()
            return shownOffset
        }
        set {
            let clamped = clampedOffset(newValue)
            // Any write ends a glide, even one to where the content is.
            guard clamped != clipView.boundsOrigin || isMoving else { return }
            let wasMoving = isMoving
            if isTracking {
                // The gesture goes on from here, once it is handed back.
                hold(at: clamped, feel: vertical.feel)
            } else {
                stopMotion()
                rest(at: clamped)
            }
            show(clamped)
            if wasMoving, !isMoving { finishInteraction() }
        }
    }

    /// The offset as the UI last brought it up to date.
    private var shownOffset: Point { clipView.boundsOrigin }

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
    /// animated move eases to it in the `.animating` phase and carries on from
    /// one in progress; a drag or a wheel stops it.
    public func setContentOffset(_ offset: Point, animated: Bool) {
        press = nil
        catchUpWithDisplay()
        let target = clampedOffset(offset)
        guard animated, !uiContext.environment.reducesMotion, target != shownOffset else {
            stopMotion()
            rest(at: target)
            show(target)
            if interactionPhase != .idle { finishInteraction() }
            return
        }
        step(to: target, at: nil, phase: .animating)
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

    /// Takes the scrollable range from the current geometry. Content at rest
    /// moves inside it, and content in motion goes on from where it is.
    public func clampScrollPosition() {
        guard !isReconcilingGeometry else { return }
        catchUpWithDisplay()
        let now = motionTime
        let across = limits(of: .horizontal)
        let down = limits(of: .vertical)
        change {
            $0.horizontal.setLimits(across, at: now)
            $0.vertical.setLimits(down, at: now)
        }
        if isMoving {
            restingTarget = motionTarget
        } else {
            show(Point(x: horizontal.offset(at: now), y: vertical.offset(at: now)))
        }
        updateIndicatorGeometry()
    }

    /// The document changed so that what was at the top of the visible area
    /// now lies at `y`: keep it there, along with any motion.
    func followDocument(to y: Double) {
        guard overscroll == .zero else { return clampScrollPosition() }
        let distance = y - shownOffset.y
        isReconcilingGeometry = true
        let now = motionTime
        let across = limits(of: .horizontal)
        let down = limits(of: .vertical)
        change(movingDocumentBy: distance) {
            $0.horizontal.setLimits(across, at: now)
            $0.vertical.shift(by: distance, into: down, at: now)
        }
        if isMoving {
            restingTarget = motionTarget
            show(clampedOffset(Point(x: shownOffset.x, y: y)))
        } else {
            show(
                Point(x: horizontal.offset(at: motionTime), y: vertical.offset(at: motionTime)))
        }
        isReconcilingGeometry = false
        updateIndicatorGeometry()
    }

    private func limits(of axis: ScrollAxis) -> ScrollLimits {
        let isVertical = axis == .vertical
        let low = isVertical ? minimumOffset.y : minimumOffset.x
        let high = isVertical ? maximumOffset.y : maximumOffset.x
        let viewport = isVertical ? clipView.frame.size.height : clipView.frame.size.width
        guard scrollableAxes.contains(isVertical ? .vertical : .horizontal) else {
            return ScrollLimits(low: low, high: low, viewport: viewport, isElastic: false)
        }
        let isElastic =
            switch isVertical ? verticalScrollElasticity : horizontalScrollElasticity {
            case .automatic: high > low
            case .always: true
            case .never: false
            }
        return ScrollLimits(low: low, high: high, viewport: viewport, isElastic: isElastic)
    }

    /// Put the content at `offset`, which an engine may have placed past an
    /// edge.
    private func show(_ offset: Point) {
        let before = clipView.boundsOrigin
        guard offset != before else { return }
        clipView.boundsOrigin = offset
        for container in floatingContainers { container.follow(offset) }
        updateIndicatorGeometry()
        notifyScroll(from: before, to: offset)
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
        let visible = Rect(origin: shownOffset, size: clipView.frame.size)
        var offset = shownOffset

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

        let before = shownOffset
        contentOffset = offset
        return shownOffset != before
    }

    // MARK: - Layout

    open override func layout() {
        clipView.frame = Rect(origin: .zero, size: bounds.size)
        for container in floatingContainers { container.frame = clipView.frame }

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
        let shown = Rect(origin: shownOffset, size: clipView.frame.size)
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
        if isMoving || session != nil { presentMotion() }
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
        return event.type == .scrollWheel ? handleScrollWheel(event) : .notHandled
    }

    // MARK: Fingers on the content

    private var touchFeel: ScrollFeel {
        .touch(retaining: decelerationRate == .fast ? 0.99 : 0.998)
    }

    /// Fingers or a pointer landed on the content. Returns whether they
    /// stopped it where it is shown.
    fileprivate func beginPress(at time: UInt64) -> Bool {
        press = .still
        trackSpeed(.zero, at: time, restarting: true)
        guard isMoving else { return false }
        catchUp(to: time)
        hold(at: shownOffset, feel: touchFeel)
        interactionPhase = .dragging
        showIndicators()
        return true
    }

    /// Whether a drag of `travel` goes along an axis that can scroll.
    fileprivate func beginsScroll(after travel: Point) -> Bool {
        func length(_ axis: ScrollAxis, _ distance: Double) -> Double {
            let limits = limits(of: axis)
            return limits.high > limits.low || limits.isElastic ? abs(distance) : 0
        }
        return max(length(.horizontal, travel.x), length(.vertical, travel.y))
            > ScrollDragStart.distance
    }

    fileprivate func beginDrag(after travel: Point, at time: UInt64) {
        guard press != nil else { return }
        trackSpeed(Point(x: -travel.x, y: -travel.y), at: time)
        startDrag()
    }

    private func startDrag() {
        press = .scrolling
        if !isTracking { hold(at: shownOffset, feel: touchFeel) }
        interactionPhase = .dragging
        showIndicators()
    }

    fileprivate func drag(by delta: Point, at time: UInt64) {
        guard let press else { return }
        // A pan that had to wait for another gesture starts here.
        if press == .still { startDrag() }
        horizontal.drag(by: -delta.x)
        vertical.drag(by: -delta.y)
        trackSpeed(Point(x: -delta.x, y: -delta.y), at: time)
    }

    fileprivate func showDrag() {
        if press == .scrolling { showTracking() }
    }

    /// Let input move the content without the UI from here on.
    fileprivate func offerTouch(
        _ touch: InputSequenceID, convert: @escaping @MainActor (Point) -> Point
    ) {
        guard press == .scrolling, let window else { return }
        offer(.touch(touch, window: window, convert: convert))
    }

    /// The finger is the UI's to follow again. Returns how far it moved the
    /// content meanwhile, or nil when nothing else had it.
    fileprivate func takeBackTouch() -> Point? {
        guard let session, press == .scrolling else { return nil }
        followSession()
        guard session.isHeld, self.session === session else { return nil }
        closeSession()
        showTracking()
        return Point(x: session.travel.x, y: session.travel.y)
    }

    fileprivate func endPress(at time: UInt64, isCancelled: Bool) {
        followSession()
        guard let press else { return }
        self.press = nil
        if isTracking { closeSession() }
        guard isTracking else { return }
        release(
            at: time,
            glides: motion.lift(at: time, isCancelled: isCancelled) && press == .scrolling)
    }

    // MARK: Wheels and trackpads

    private func handleScrollWheel(_ event: Event) -> EventHandling {
        followSession()
        if event.scrollPhase == .mayBegin {
            // Fingers resting on the trackpad stop a glide, but not content on
            // its way back from past an edge. An ancestor scroll view may be
            // the one gliding, so the event goes on.
            if interactionPhase == .decelerating, overscroll == .zero {
                catchUp(to: event.timestampNanoseconds)
                endInteraction()
            }
            return .notHandled
        }
        if event.scrollMomentumPhase != .none {
            return handleScrollMomentum(event)
        }
        if event.scrollPhase == .ended || event.scrollPhase == .cancelled {
            return endTrackpadGesture(event)
        }
        // Browser pixel wheels have no gesture end to clear a handoff to
        // an ancestor. Decide which view can move on every independent step.
        if event.scrollSource == .continuous && event.scrollPhase == .none {
            return followWheel(event)
        }
        return event.hasPreciseScrollingDeltas
            ? followTrackpad(event) : followWheel(event)
    }

    /// Wheel steps in lines or pixels stop at the edges.
    private func followWheel(_ event: Event) -> EventHandling {
        catchUp(to: event.timestampNanoseconds)
        // Content on its way back from past an edge finishes first.
        guard overscroll == .zero else { return .handled }
        stopMotion()
        interactionPhase = .dragging
        showIndicators()
        let distance = event.scrollDistance(lineHeight: lineScrollDistance)
        let before = shownOffset
        let offset = clampedOffset(Point(x: before.x + distance.x, y: before.y + distance.y))
        rest(at: offset)
        show(offset)
        // A notch has no velocity; its direction stands in for one, so a
        // resting offset can step to the next page or snap point.
        func direction(_ distance: Double) -> Double {
            distance == 0 ? 0 : distance < 0 ? -1 : 1
        }
        if !settle(
            velocity: Point(x: direction(distance.x), y: direction(distance.y)),
            at: event.timestampNanoseconds)
        {
            finishInteraction()
        }
        // At a bound the event remains available to an ancestor scroll view.
        return offset == before ? .notHandled : .handled
    }

    private func followTrackpad(_ event: Event) -> EventHandling {
        let distance = event.scrollDistance(lineHeight: lineScrollDistance)
        // This one was not the session's, so the rest is not either.
        if isTracking { closeSession() }
        if event.scrollPhase == .began { gesture = nil }
        // Only fingers are sure to say when they lift, so only they may leave
        // content past an edge.
        let isElastic = event.scrollSource == .finger && event.scrollPhase != .none
        if gesture == nil {
            guard distance != .zero else { return .notHandled }
            ignoresMomentum = false
            replacesMomentum = false
            gesture = passesGesture(distance, isElastic: isElastic) ? .passes : .scrolls
            if gesture == .scrolls {
                catchUp(to: event.timestampNanoseconds)
                trackSpeed(.zero, at: 0, restarting: true)
                hold(at: shownOffset, feel: .trackpad)
            }
        }
        guard gesture == .scrolls else { return .notHandled }
        if !isTracking { hold(at: shownOffset, feel: .trackpad) }
        interactionPhase = .dragging
        showIndicators()

        // Follow every sample the event merged. A late frame can hold a whole
        // flick, whose speed is known only between its samples.
        var remaining = distance
        for sample in event.coalescedEvents {
            let delta = sample.scrollDistance(lineHeight: lineScrollDistance)
            remaining = Point(x: remaining.x - delta.x, y: remaining.y - delta.y)
            trackSpeed(delta, at: sample.timestampNanoseconds)
        }
        trackSpeed(remaining, at: event.timestampNanoseconds)
        let before = shownOffset
        if isElastic {
            horizontal.drag(by: distance.x)
            vertical.drag(by: distance.y)
            showTracking()
            offer(.trackpad)
        } else {
            contentOffset = Point(x: before.x + distance.x, y: before.y + distance.y)
            guard shownOffset != before else {
                gesture = nil
                rest(at: before)
                finishInteraction()
                return .notHandled
            }
        }
        return .handled
    }

    /// Whether an ancestor should scroll a gesture that starts with
    /// `distance`: this view cannot move that way, and another can or this one
    /// does not stretch.
    private func passesGesture(_ distance: Point, isElastic: Bool) -> Bool {
        func moves(_ view: ScrollView) -> Bool {
            let offset = view.contentOffset
            let room = view.clampedOffset(
                Point(x: offset.x + distance.x, y: offset.y + distance.y))
            return room != offset
        }
        if overscroll != .zero || moves(self) { return false }
        let stretches =
            isElastic
            && (distance.x != 0 && limits(of: .horizontal).isElastic
                || distance.y != 0 && limits(of: .vertical).isElastic)
        guard stretches else { return true }
        var ancestor = parentView
        while let view = ancestor {
            if let scroll = view as? ScrollView, scroll.isScrollEnabled, moves(scroll) {
                return true
            }
            ancestor = view.parentView
        }
        return false
    }

    private func endTrackpadGesture(_ event: Event) -> EventHandling {
        // The fingers are back already.
        if let session, session.isHeld { return .handled }
        if isTracking { closeSession() }
        let ended = gesture
        gesture = nil
        guard ended == .scrolls, isTracking else {
            if !isMoving, interactionPhase == .dragging { finishInteraction() }
            return .notHandled
        }
        let glides = motion.lift(
            at: event.timestampNanoseconds, isCancelled: event.scrollPhase == .cancelled)
        if glides, event.deliversScrollMomentum, overscroll == .zero {
            // The glide starts when the platform says its momentum does.
            rest(at: shownOffset)
            scrollVelocity = .zero
            finishInteraction()
            return .notHandled
        }
        ignoresMomentum = overscroll != .zero
        return release(at: event.timestampNanoseconds, glides: glides) ? .handled : .notHandled
    }

    /// Platform momentum: the platform owns the deceleration curve, so its
    /// deltas apply directly, up to an edge the content bounces from.
    private func handleScrollMomentum(_ event: Event) -> EventHandling {
        let isLast = event.scrollMomentumPhase == .ended || event.scrollMomentumPhase == .cancelled
        if ignoresMomentum {
            guard isLast else { return .handled }
            ignoresMomentum = false
            // Fingers that touch the trackpad end the platform's momentum
            // early. A snap goes on to its target.
            if replacesMomentum, interactionPhase == .decelerating, restingOffset == nil {
                catchUp(to: event.timestampNanoseconds)
                if overscroll == .zero { endInteraction() }
            }
            replacesMomentum = false
            return .handled
        }
        if event.scrollMomentumPhase == .began {
            // The same glide of this view's own, which goes on while the UI is
            // busy. The platform still decides whether there is one.
            if !uiContext.environment.reducesMotion, interactionPhase == .idle,
                abs(motion.horizontalSpeed.velocity) >= ScrollFeel.trackpad.minimumGlideSpeed
                    || abs(motion.verticalSpeed.velocity) >= ScrollFeel.trackpad.minimumGlideSpeed
            {
                hold(at: shownOffset, feel: .trackpad)
                ignoresMomentum = true
                replacesMomentum = true
                _ = release(at: event.timestampNanoseconds, glides: true)
                return .handled
            }
            trackSpeed(.zero, at: 0, restarting: true)
        }
        catchUp(to: event.timestampNanoseconds)
        stopMotion()
        if isLast {
            if !settle(velocity: .zero, at: event.timestampNanoseconds) { finishInteraction() }
            return .handled
        }
        interactionPhase = .decelerating
        showIndicators()
        let distance = event.scrollDistance(lineHeight: lineScrollDistance)
        trackSpeed(distance, at: event.timestampNanoseconds)
        let wanted = Point(x: shownOffset.x + distance.x, y: shownOffset.y + distance.y)
        let offset = clampedOffset(wanted)
        rest(at: offset)
        show(offset)
        let isPast =
            wanted.x != offset.x && limits(of: .horizontal).isElastic
            || wanted.y != offset.y && limits(of: .vertical).isElastic
        if isPast, !uiContext.environment.reducesMotion {
            hold(at: offset, feel: .trackpad)
            ignoresMomentum = release(at: event.timestampNanoseconds, glides: true)
        }
        // Momentum that reaches a bound stays here: an ancestor scroll view
        // should not inherit the tail of a fling it never received.
        return .handled
    }

    private func trackSpeed(_ distance: Point, at time: UInt64, restarting: Bool = false) {
        if restarting {
            motion.forgetSpeed()
            guard time != 0 else {
                scrollVelocity = .zero
                return
            }
        }
        motion.track(x: distance.x, y: distance.y, at: time)
        scrollVelocity = fingerVelocity
    }

    // MARK: - Motion

    private var isTracking: Bool { motion.isTracking }
    private var isMoving: Bool { motion.isMoving }
    private var fingerVelocity: Point {
        Point(x: motion.horizontalSpeed.velocity, y: motion.verticalSpeed.velocity)
    }

    // MARK: Session

    private func offer(_ gesture: ScrollGesture) {
        guard session == nil, type(of: self).isCompatibleWithResponsiveScrolling,
            let scene = window?.windowScene
        else { return }
        scene.offer(gesture, of: self)
    }

    /// Let `owner` move the content for the rest of the gesture.
    func handOver(_ gesture: ScrollGesture, to owner: any ScrollGestureOwner) {
        guard session == nil, isTracking, isScrollEnabled else { return }
        let waker = SessionWaker(uiContext)
        let session = ScrollSession(motion, releases: releasesAlone) {
            Task { @MainActor in waker.context?.requestFrame() }
        }
        guard owner.handOver(gesture, to: session) else { return }
        self.session = session
        motionID = uiContext.allocateAnimationID()
        uiContext.moveScrollView(self)
    }

    /// Whether content that is let go moves on without asking the application.
    private var releasesAlone: Bool {
        restingOffset == nil && !uiContext.environment.reducesMotion
    }

    /// Take in what the session did since the UI last looked.
    private func followSession() {
        guard let session, !isCatchingUp else { return }
        isCatchingUp = true
        defer { isCatchingUp = false }
        motion = session.take()
        if isTracking {
            scrollVelocity = fingerVelocity
            if interactionPhase != .dragging {
                // The fingers came back to content that was still moving.
                gesture = .scrolls
                restingTarget = nil
                interactionPhase = .dragging
                showIndicators()
            }
            if self.session === session { showTracking() }
        } else if isMoving {
            if interactionPhase == .dragging || restingTarget != motionTarget {
                if press == nil { gesture = nil }
                _ = beginMotion(awaitingFrame: false, phase: .decelerating)
            }
        } else if interactionPhase != .idle {
            show(Point(x: horizontal.offset(at: 0), y: vertical.offset(at: 0)))
            if self.session === session { endInteraction() }
        }
    }

    /// Change the motion, wherever it is kept.
    private func change(
        movingDocumentBy distance: Double = 0, _ body: (inout ScrollState) -> Void
    ) {
        if let session { motion = session.update(y: distance, body) } else { body(&motion) }
    }

    /// Nothing but the UI moves the content from here on.
    private func closeSession() {
        guard let session else { return }
        self.session = nil
        window?.windowScene?.scrollGestureOwner?.takeBack(session)
        motion = session.take()
    }

    /// The time the content on screen is at.
    private var motionTime: UInt64 {
        max(
            uiContext.valueAnimationLastPresentationNanoseconds ?? 0, caughtUpTime,
            horizontal.path?.began ?? 0, vertical.path?.began ?? 0)
    }

    private var motionTarget: Point {
        Point(
            x: horizontal.path?.path.end ?? shownOffset.x,
            y: vertical.path?.path.end ?? shownOffset.y)
    }

    private func hold(at offset: Point, feel: ScrollFeel) {
        stopMotion()
        horizontal.hold(at: offset.x, feel: feel)
        vertical.hold(at: offset.y, feel: feel)
    }

    private func rest(at offset: Point) {
        horizontal.rest(at: offset.x)
        vertical.rest(at: offset.y)
    }

    private func showTracking() {
        show(Point(x: horizontal.offset(at: 0), y: vertical.offset(at: 0)))
    }

    /// Let go of the content: it glides on, returns from past an edge or
    /// settles where `restingOffset` says. Returns whether it is now moving.
    @discardableResult
    private func release(at time: UInt64, glides: Bool) -> Bool {
        let start = shownOffset
        // The last frame showed the content as the fingers had it then, so the
        // motion goes on from that frame. Counted from an earlier lift it
        // would leap ahead by the time a frame takes to reach the screen.
        let began = max(time, motionTime)
        let velocity = fingerVelocity
        guard !uiContext.environment.reducesMotion else {
            // Without motion, content past an edge is back at once.
            let inside = clampedOffset(start)
            let target = clampedOffset(restingOffset?(inside, .zero) ?? inside)
            rest(at: target)
            show(target)
            scrollVelocity = .zero
            finishInteraction()
            return target != start
        }
        let proposed = Point(
            x: horizontal.naturalEnd(from: start.x, velocity: glides ? velocity.x : 0),
            y: vertical.naturalEnd(from: start.y, velocity: glides ? velocity.y : 0))
        // Content let go too slowly to glide has no velocity to choose a
        // direction by.
        let glided = proposed != clampedOffset(start)
        let target = restingOffset?(proposed, glided ? velocity : .zero) ?? proposed
        horizontal.release(
            at: began, from: start.x, velocity: velocity.x, glides: glides,
            target: target.x == proposed.x ? nil : target.x)
        vertical.release(
            at: began, from: start.y, velocity: velocity.y, glides: glides,
            target: target.y == proposed.y ? nil : target.y)
        return beginMotion(awaitingFrame: time == 0, phase: .decelerating)
    }

    /// Bring content that stands still to where `restingOffset` wants it.
    private func settle(velocity: Point, at time: UInt64) -> Bool {
        guard let restingOffset else { return false }
        let target = clampedOffset(restingOffset(shownOffset, velocity))
        guard target != shownOffset else { return false }
        guard !uiContext.environment.reducesMotion else {
            rest(at: target)
            show(target)
            finishInteraction()
            return true
        }
        return step(to: target, at: time, phase: .decelerating)
    }

    /// Ease to `target` with the velocity the content has. Content that stood
    /// still leaves with the next frame, since the last one may be long ago.
    @discardableResult
    private func step(to target: Point, at time: UInt64?, phase: ScrollInteractionPhase) -> Bool {
        let now = motionTime
        let awaitsFrame = (time ?? 0) == 0 && (!isMoving || motionAwaitsFrame)
        let velocity = Point(x: horizontal.velocity(at: now), y: vertical.velocity(at: now))
        let began = max(time ?? 0, now)
        horizontal.step(to: target.x, at: began, from: shownOffset.x, velocity: velocity.x)
        vertical.step(to: target.y, at: began, from: shownOffset.y, velocity: velocity.y)
        return beginMotion(awaitingFrame: awaitsFrame, phase: phase)
    }

    private func beginMotion(awaitingFrame: Bool, phase: ScrollInteractionPhase) -> Bool {
        let duration = max(
            horizontal.path?.path.duration ?? 0, vertical.path?.path.duration ?? 0)
        guard duration > 0 else {
            rest(at: clampedOffset(shownOffset))
            scrollVelocity = .zero
            finishInteraction()
            return false
        }
        motionID = uiContext.allocateAnimationID()
        motionAwaitsFrame = awaitingFrame
        restingTarget = motionTarget
        uiContext.moveScrollView(self)
        interactionPhase = phase
        guard isMoving else { return true }
        showIndicators()
        return true
    }

    /// Show the motion as it is at `time`.
    func advanceMotion(to time: UInt64) {
        followSession()
        if session != nil, isTracking {
            presentMotion()
            return
        }
        guard isMoving else { return }
        if motionAwaitsFrame {
            motionAwaitsFrame = false
            horizontal.begin(at: time)
            vertical.begin(at: time)
        }
        // The frame before this one is the last that can have shown the content
        // held where the prepared rows ended.
        resumeHeld(until: time - min(time, uiContext.frameIntervalNanoseconds))
        scrollVelocity = Point(x: horizontal.velocity(at: time), y: vertical.velocity(at: time))
        let id = motionID
        show(Point(x: horizontal.offset(at: time), y: vertical.offset(at: time)))
        // What the move notified may have ended or replaced the motion.
        guard isMoving, id == motionID else { return }
        if horizontal.hasEnded(by: time), vertical.hasEnded(by: time) {
            endInteraction()
        } else {
            presentMotion()
        }
    }

    /// Go to where the motion ends, as when motion is turned off.
    func finishMotion() {
        guard isMoving, let target = restingTarget else { return }
        stopMotion()
        rest(at: target)
        show(target)
        finishInteraction()
    }

    /// Bring the offset to what the renderer shows at `time`, so what
    /// interrupts a motion starts from there however late the UI is.
    func catchUp(to time: UInt64) {
        followSession()
        guard presented != nil, isMoving, !isCatchingUp, time > motionTime else { return }
        isCatchingUp = true
        defer { isCatchingUp = false }
        resumeHeld(until: time)
        caughtUpTime = time
        scrollVelocity = Point(x: horizontal.velocity(at: time), y: vertical.velocity(at: time))
        show(Point(x: horizontal.offset(at: time), y: vertical.offset(at: time)))
    }

    /// Between frames, bring the offset up to the frame on the display now.
    private func catchUpWithDisplay() {
        guard presented != nil || session != nil, !uiContext.isRunningFrame else { return }
        followSession()
        let now = uiContext.presentationNanoseconds
        if now >= motionTime + uiContext.frameIntervalNanoseconds { catchUp(to: now) }
    }

    private func resumeHeld(until time: UInt64) {
        for axis in presented?.axes ?? [] {
            change {
                if axis.axis == .vertical {
                    $0.vertical.resume(holding: axis.content.prepared, until: time)
                } else {
                    $0.horizontal.resume(holding: axis.content.prepared, until: time)
                }
            }
        }
    }

    /// When the motion next needs the UI: at once for whoever follows it,
    /// otherwise as it nears the end of what is prepared, or when it ends.
    var nextMotionWake: UInt64? {
        let now = motionTime
        // A session says when the fingers moved something the UI must know of.
        if session != nil, isTracking { return presented == nil ? now : nil }
        guard isMoving else { return nil }
        guard presented != nil, !motionAwaitsFrame, !isFollowedClosely else { return now }
        var end = now
        var wake = UInt64.max
        for (axis, engine) in [(ScrollAxis.vertical, vertical), (.horizontal, horizontal)] {
            guard let (path, began) = engine.path else { continue }
            end = max(end, began + UInt64((path.duration * 1_000_000_000).rounded(.up)))
            let elapsed = now > began ? Double(now - began) / 1_000_000_000 : 0
            let offset = path.position(at: elapsed)
            let prepared = preparedOffsets(axis)
            let side = preparedSide(axis)
            // Half of what is prepared ahead is left when the UI comes to add to
            // it, or all of it is used once there is no more to add.
            let isForward = path.end > offset
            let marks =
                isForward
                ? [prepared.upperBound - side, prepared.upperBound]
                : [prepared.lowerBound + side, prepared.lowerBound]
            guard
                let mark = marks.first(where: { isForward ? $0 > offset : $0 < offset }),
                mark.isFinite
            else {
                if marks[1].isFinite { return now }
                continue
            }
            if let time = path.time(passing: mark, after: elapsed) {
                wake = min(wake, began + UInt64(time * 1_000_000_000))
            }
        }
        return min(wake, end)
    }

    /// Whether someone wants to know of every offset shown.
    private var isFollowedClosely: Bool {
        onScroll != nil || followsEveryFrame || uiContext.describesEveryFrame
    }

    /// What is kept prepared on each side of the content on screen.
    private func preparedSide(_ axis: ScrollAxis) -> Double {
        let size = clipView.frame.size
        return PreparationBudget(viewport: axis == .vertical ? size.height : size.width).side
    }

    private func stopMotion() {
        closeSession()
        endPresentedMotion()
        guard isMoving else { return }
        uiContext.movingScrollViews[ObjectIdentifier(self)] = nil
        motionAwaitsFrame = false
        rest(at: shownOffset)
        scrollVelocity = .zero
    }

    /// Stop whatever moves or holds the content, inside its edges.
    private func endInteraction() {
        guard isMoving || isTracking || interactionPhase != .idle else { return }
        stopMotion()
        let inside = clampedOffset(shownOffset)
        rest(at: inside)
        show(inside)
        scrollVelocity = .zero
        finishInteraction()
    }

    // MARK: Presentation

    /// The part of the document that exists to be shown.
    var preparedCoverage: Rect {
        documentView?.preparedContentRect ?? Rect(origin: .zero, size: contentSize)
    }

    /// The offsets the renderer may show by itself along `axis`. Space
    /// outside the document is always safe to show.
    private func preparedOffsets(_ axis: ScrollAxis) -> ClosedRange<Double> {
        let isVertical = axis == .vertical
        let span = isVertical ? preparedCoverage.verticalSpan : preparedCoverage.horizontalSpan
        let content = isVertical ? contentSize.height : contentSize.width
        let viewport = isVertical ? clipView.frame.size.height : clipView.frame.size.width
        let shown = isVertical ? shownOffset.y : shownOffset.x
        let low = span.low <= 0 ? -Double.infinity : span.low
        let high = span.high >= content ? Double.infinity : span.high - viewport
        return min(low, shown)...max(high, shown)
    }

    /// Hand the renderer the rest of the motion, as far as the content is
    /// prepared. Without it a busy UI would stop the content.
    private func presentMotion() {
        guard !motionAwaitsFrame else { return }
        let shift = session?.shift ?? (x: 0, y: 0)
        let pixelsPerPoint = Double(
            window?.surfaceAssociation?.transform.backingScaleFactor.value ?? 1)
        var axes: [PresentedAxis] = []
        for (axis, engine) in [(ScrollAxis.vertical, vertical), (.horizontal, horizontal)] {
            let source: ScrollTrack.Source
            let start: UInt64
            if let session {
                guard engine.limits.high > engine.limits.low || engine.limits.isElastic
                else { continue }
                source = .session(
                    session, vertical: axis == .vertical,
                    shift: axis == .vertical ? shift.y : shift.x)
                start = 0
            } else {
                guard let (path, began) = engine.path else { continue }
                source = .path(path)
                start = began
            }
            axes.append(
                PresentedAxis(
                    axis: axis, began: start,
                    content: ScrollTrack(
                        source: source, prepared: preparedOffsets(axis),
                        pixelsPerPoint: pixelsPerPoint)))
        }
        if let session {
            let prepared = (x: preparedOffsets(.horizontal), y: preparedOffsets(.vertical))
            /// Until half of what is ready ahead is used, the UI has nothing
            /// to add.
            func quiet(_ span: ClosedRange<Double>, _ axis: ScrollAxis) -> ClosedRange<Double>? {
                let side = preparedSide(axis)
                let low = span.lowerBound + side
                let high = span.upperBound - side
                return low <= high ? low...high : nil
            }
            var quietly: (x: ClosedRange<Double>, y: ClosedRange<Double>)?
            if !isFollowedClosely, let x = quiet(prepared.x, .horizontal),
                let y = quiet(prepared.y, .vertical)
            {
                quietly = (x, y)
            }
            session.expect(prepared: prepared, quiet: quietly, releases: releasesAlone)
        }
        let next = PresentedScroll(id: motionID, axes: axes)
        guard next != presented else { return }
        endPresentedMotion(keeping: next)
        presented = next
        for axis in axes {
            clipView.presentScroll(
                axis.axis == .vertical ? .scrollOffsetY : .scrollOffsetX, along: axis.content,
                began: axis.began, id: motionID)
        }
    }

    private func endPresentedMotion(keeping next: PresentedScroll? = nil) {
        guard let presented else { return }
        self.presented = nil
        for axis in presented.axes {
            if next?.axes.contains(where: { $0.axis == axis.axis }) != true {
                clipView.endMotion(axis.axis == .vertical ? .scrollOffsetY : .scrollOffsetX)
            }
        }
    }

    /// Where the thumb of `axis` lies in its indicator, by offset.
    private func thumbKnots(_ axis: ScrollAxis) -> [PropertyExpression.Knot] {
        let limits = limits(of: axis)
        guard let resting = indicatorRect(axis: axis, at: limits.low) else { return [] }
        let length = axis == .vertical ? resting.size.height : resting.size.width
        let shrinks = max(0, length - ScrollView.indicatorOverscrolledLength)
        let origin =
            axis == .vertical
            ? verticalScrollIndicator.frame.origin.y : horizontalScrollIndicator.frame.origin.x
        let ends = [limits.low, limits.high] + (shrinks > 0 ? [limits.high + shrinks] : [])
        return ends.compactMap { offset in
            indicatorRect(axis: axis, at: offset).map { rect in
                PropertyExpression.Knot(
                    offset, (axis == .vertical ? rect.origin.y : rect.origin.x) - origin)
            }
        }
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

    private func indicatorRect(axis: ScrollAxis, at offset: Double? = nil) -> Rect? {
        let shown = offset ?? (axis == .vertical ? shownOffset.y : shownOffset.x)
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
        let resting = min(
            track,
            max(ScrollView.indicatorMinimumLength, track * proportion))
        let progress = min(max(0, (shown - minimum) / travel), 1)
        // Past an edge the thumb shrinks against its end of the track.
        let past = max(minimum - shown, shown - minimum - travel, 0)
        let length = max(
            min(resting, ScrollView.indicatorOverscrolledLength), resting - past)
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
        verticalScrollIndicator.followScroll(of: clipView, thumbKnots(.vertical))
        horizontalScrollIndicator.followScroll(of: clipView, thumbKnots(.horizontal))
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
        closeSession()
        endPresentedMotion()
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
        press = nil
        endInteraction()
        interactionPhase = .dragging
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

/// What a session wakes the UI through, from any thread.
@MainActor
private final class SessionWaker: Sendable {
    private(set) weak var context: UIContext?
    init(_ context: UIContext) { self.context = context }
}

/// A scroll view's pan. It begins along an axis that can scroll, and at once
/// for a finger that stops moving content, which then presses nothing.
@MainActor
private final class ScrollPanGestureRecognizer: PanGestureRecognizer, ~Sendable {
    private var scrollView: ScrollView? { view as? ScrollView }
    private var lastTime: UInt64 = 0

    isolated deinit {}

    /// The scroll view stays where it is.
    override func trackingPoint(_ point: Point) -> Point { point }

    override func begins(after travel: Point) -> Bool {
        scrollView?.beginsScroll(after: travel) ?? false
    }

    override func pressed(_ event: Event) {
        lastTime = event.timestampNanoseconds
        let stoppedContent = scrollView?.beginPress(at: lastTime) ?? false
        if stoppedContent, event.type == .touchDown { state = .began }
    }

    override func started(after travel: Point, at time: UInt64) {
        lastTime = time
        scrollView?.beginDrag(after: travel, at: time)
    }

    override func moved(by delta: Point, at time: UInt64) {
        lastTime = time
        scrollView?.drag(by: delta, at: time)
    }

    override func finishedMoving() {
        scrollView?.showDrag()
        // Whoever follows this gesture itself hears of every movement.
        guard action == nil, let touch = onlyTouch, let arena, arena.isAlone(self, with: touch),
            let view, let window = view.window, let scene = window.windowScene
        else { return }
        scrollView?.offerTouch(touch.sequenceID) { [weak scene, weak view, weak window] point in
            guard let scene, let view, let window else { return point }
            return scene.convert(
                point, toViewIn: WindowHitTestResult(window: window, view: view))
        }
    }

    override func handleEvent(_ event: Event) {
        if !event.endsPress, let travel = scrollView?.takeBackTouch() {
            catchUp(by: Point(x: -travel.x, y: -travel.y))
        }
        super.handleEvent(event)
    }

    override func lifted(at time: UInt64, isCancelled: Bool) {
        scrollView?.endPress(at: time, isCancelled: isCancelled)
    }

    /// Another gesture won, or the scene took the input away.
    override func reset() {
        super.reset()
        scrollView?.endPress(at: lastTime, isCancelled: true)
    }
}
