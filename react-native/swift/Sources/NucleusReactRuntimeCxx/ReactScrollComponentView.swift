import CxxStdlib
import NucleusReactRuntimeCxxBridge
package import NucleusUI

/// Where `snapToInterval` aligns a snap point within the scroll view.
package enum ReactSnapAlignment: Sendable, Equatable {
    case start, center, end
}

/// A mounted `ScrollView`'s props, and the size of its content from its Fabric
/// state.
package struct ReactScrollViewProps: Sendable, Equatable {
    package var contentSize: Size = .zero
    package var scrollEnabled = true
    package var horizontal = false
    package var showsHorizontalScrollIndicator = true
    package var showsVerticalScrollIndicator = true
    package var pagingEnabled = false
    package var snapToInterval: Double = 0
    package var snapToOffsets: [Double] = []
    package var snapToStart = true
    package var snapToEnd = true
    package var snapToAlignment: ReactSnapAlignment = .start
    package var disableIntervalMomentum = false
    package var contentInset: EdgeInsets = .zero
    /// The `contentOffset` prop, which applies when the view is created.
    package var initialContentOffset: Point = .zero
    /// Milliseconds between `onScroll` events. A frame or less sends one for
    /// every change and a negative value sends none, as on iOS.
    package var scrollEventThrottle: Double = 0

    package init() {}

    init(_ content: nucleus.react.ScrollViewContent) {
        contentSize = Size(width: content.contentWidth, height: content.contentHeight)
        scrollEnabled = content.scrollEnabled
        horizontal = content.horizontal
        showsHorizontalScrollIndicator = content.showsHorizontalScrollIndicator
        showsVerticalScrollIndicator = content.showsVerticalScrollIndicator
        pagingEnabled = content.pagingEnabled
        snapToInterval = content.snapToInterval
        snapToOffsets = Array(content.snapToOffsets)
        snapToStart = content.snapToStart
        snapToEnd = content.snapToEnd
        snapToAlignment =
            switch content.snapToAlignment {
            case .Center: .center
            case .End: .end
            default: .start
            }
        disableIntervalMomentum = content.disableIntervalMomentum
        contentInset = EdgeInsets(
            top: content.contentInset.top,
            left: content.contentInset.left,
            bottom: content.contentInset.bottom,
            right: content.contentInset.right)
        initialContentOffset = Point(
            x: content.initialContentOffsetX, y: content.initialContentOffsetY)
        scrollEventThrottle = content.scrollEventThrottle
    }
}

/// A command's arguments: the JSON array of numbers, booleans, strings, and
/// nulls that React Native's view commands pass.
package struct ReactCommandArguments: Sendable, Equatable {
    package enum Value: Sendable, Equatable {
        case number(Double)
        case bool(Bool)
        case string(String)
        case null
    }

    package let values: [Value]

    /// The arguments in `json`; none when it is not such an array.
    package init(json: String) {
        var parser = Parser(Array(json.unicodeScalars))
        values = parser.array() ?? []
    }

    package func number(at index: Int) -> Double? {
        guard index < values.count, case .number(let value) = values[index] else { return nil }
        return value
    }

    package func bool(at index: Int) -> Bool? {
        guard index < values.count, case .bool(let value) = values[index] else { return nil }
        return value
    }

    package func string(at index: Int) -> String? {
        guard index < values.count, case .string(let value) = values[index] else { return nil }
        return value
    }

    private struct Parser {
        let scalars: [Unicode.Scalar]
        var index = 0

        init(_ scalars: [Unicode.Scalar]) { self.scalars = scalars }

        mutating func array() -> [Value]? {
            skipSpace()
            guard take("[") else { return nil }
            var values: [Value] = []
            skipSpace()
            if take("]") { return finished(values) }
            while true {
                guard let value = value() else { return nil }
                values.append(value)
                skipSpace()
                if take("]") { return finished(values) }
                guard take(",") else { return nil }
            }
        }

        private mutating func finished(_ values: [Value]) -> [Value]? {
            skipSpace()
            return index == scalars.count ? values : nil
        }

        private mutating func value() -> Value? {
            skipSpace()
            guard index < scalars.count else { return nil }
            switch scalars[index] {
            case "\"": return string().map(Value.string)
            case "t": return word("true") ? .bool(true) : nil
            case "f": return word("false") ? .bool(false) : nil
            case "n": return word("null") ? .null : nil
            default: return number().map(Value.number)
            }
        }

        private mutating func number() -> Double? {
            let start = index
            while index < scalars.count, "+-0123456789.eE".unicodeScalars.contains(scalars[index]) {
                index += 1
            }
            var text = ""
            text.unicodeScalars.append(contentsOf: scalars[start..<index])
            return Double(text)
        }

        private mutating func string() -> String? {
            index += 1
            var result = ""
            while index < scalars.count {
                let scalar = scalars[index]
                index += 1
                switch scalar {
                case "\"":
                    return result
                case "\\":
                    guard index < scalars.count else { return nil }
                    let escape = scalars[index]
                    index += 1
                    switch escape {
                    case "\"", "\\", "/": result.unicodeScalars.append(escape)
                    case "b": result.unicodeScalars.append("\u{8}")
                    case "f": result.unicodeScalars.append("\u{C}")
                    case "n": result.unicodeScalars.append("\n")
                    case "r": result.unicodeScalars.append("\r")
                    case "t": result.unicodeScalars.append("\t")
                    case "u":
                        guard let unit = hexUnit() else { return nil }
                        if UTF16.isLeadSurrogate(unit) {
                            guard take("\\"), take("u"), let trail = hexUnit(),
                                UTF16.isTrailSurrogate(trail)
                            else { return nil }
                            result += String(decoding: [unit, trail], as: UTF16.self)
                        } else {
                            result += String(decoding: [unit], as: UTF16.self)
                        }
                    default: return nil
                    }
                default:
                    result.unicodeScalars.append(scalar)
                }
            }
            return nil
        }

        private mutating func hexUnit() -> UInt16? {
            guard index + 4 <= scalars.count else { return nil }
            var text = ""
            text.unicodeScalars.append(contentsOf: scalars[index..<(index + 4)])
            index += 4
            return UInt16(text, radix: 16)
        }

        private mutating func word(_ word: String) -> Bool {
            let expected = Array(word.unicodeScalars)
            guard index + expected.count <= scalars.count,
                Array(scalars[index..<(index + expected.count)]) == expected
            else { return false }
            index += expected.count
            return true
        }

        private mutating func take(_ scalar: Unicode.Scalar) -> Bool {
            guard index < scalars.count, scalars[index] == scalar else { return false }
            index += 1
            return true
        }

        private mutating func skipSpace() {
            while index < scalars.count, " \n\r\t".unicodeScalars.contains(scalars[index]) {
                index += 1
            }
        }
    }
}

/// The NucleusUI scroll view of a React Native `ScrollView`. It takes a drag
/// that began on a pressable inside it only when JavaScript lets a native
/// gesture take the touch.
@MainActor
package final class ReactScrollView: ScrollView {
    weak var touchHandler: ReactSurfaceTouchHandler?

    package override func shouldTakeCapturedSequence(
        _ event: Event, startedAt start: Point
    ) -> Bool {
        if let touchHandler, !touchHandler.allowsNativeGesture() { return false }
        return super.shouldTakeCapturedSequence(event, startedAt: start)
    }
}

/// React Native's `ScrollView`, mounted as NucleusUI's scroll view, the way
/// React Native's iOS `RCTScrollViewComponentView` wraps `UIScrollView`.
///
/// The component's children (its content container) mount into the scroll
/// view's document, sized to the content its Fabric state measures. Scrolling
/// sends `onScroll` at the requested throttle, and drag and momentum begin and
/// end; when the content comes to rest its offset goes into the Fabric state.
/// Paging and snap points choose where a drag comes to rest.
@MainActor
package final class ReactScrollComponentView: ReactBaseComponentView {
    package let scrollView = ReactScrollView()
    /// The scroll view's document. It carries the component's tag, so a press
    /// on the content between children targets the scroll view in JavaScript.
    let contentView: ReactHostView
    private weak var touchHandler: ReactSurfaceTouchHandler?
    private var props = ReactScrollViewProps()
    private var hasAppliedProps = false
    private var lastScrollEvent: UIClock.Instant?
    /// The offset the last `onScroll` reported.
    private var reportedOffset: Point?

    init(
        tag: Int,
        componentName: String,
        nativeID: String,
        touchHandler: ReactSurfaceTouchHandler
    ) {
        contentView = ReactHostView(reactTag: tag)
        contentView.touchHandler = touchHandler
        self.touchHandler = touchHandler
        let hostView = ReactHostView(reactTag: tag)
        scrollView.touchHandler = touchHandler
        scrollView.documentView = contentView
        hostView.addSubview(scrollView)
        super.init(
            tag: tag, componentName: componentName, nativeID: nativeID, hostView: hostView)
        scrollView.onScroll = { [weak self] _ in self?.contentOffsetDidChange() }
        scrollView.onInteractionPhaseChange = { [weak self] previous in
            self?.interactionPhaseDidChange(from: previous)
        }
        scrollView.restingOffset = { [weak self] proposed, velocity in
            self?.restingOffset(proposed: proposed, velocity: velocity) ?? proposed
        }
    }

    package override func apply(_ snapshot: MountComponentSnapshot) {
        super.apply(snapshot)
        guard case .scrollView(_, let next) = snapshot else { return }
        scrollView.frame = Rect(origin: .zero, size: view.frame.size)
        contentView.frame = Rect(origin: .zero, size: next.contentSize)
        scrollView.isScrollEnabled = next.scrollEnabled
        scrollView.scrollableAxes = next.horizontal ? .horizontal : .vertical
        var indicators: ScrollIndicators = []
        if next.horizontal, next.showsHorizontalScrollIndicator { indicators.insert(.horizontal) }
        if !next.horizontal, next.showsVerticalScrollIndicator { indicators.insert(.vertical) }
        scrollView.indicators = indicators
        scrollView.contentInsets = next.contentInset
        scrollView.layoutIfNeeded()
        let first = !hasAppliedProps
        hasAppliedProps = true
        props = next
        if first, next.initialContentOffset != .zero {
            scrollView.setContentOffset(next.initialContentOffset, animated: false)
        } else {
            scrollView.clampScrollPosition()
        }
    }

    package override func mountChild(_ child: View, at index: Int) {
        contentView.insertSubview(child, at: index)
    }

    /// `scrollTo(x, y, animated)`, `scrollToEnd(animated)`, and
    /// `flashScrollIndicators()`, as React Native's iOS scroll view defines
    /// them.
    package override func receiveCommand(_ name: String, arguments: ReactCommandArguments) {
        forceNextScrollEvent()
        switch name {
        case "scrollTo":
            scrollView.setContentOffset(
                Point(x: arguments.number(at: 0) ?? 0, y: arguments.number(at: 1) ?? 0),
                animated: arguments.bool(at: 2) ?? true)
        case "scrollToEnd":
            let end = scrollView.maximumOffset
            let current = scrollView.contentOffset
            scrollView.setContentOffset(
                props.horizontal ? Point(x: end.x, y: current.y) : Point(x: current.x, y: end.y),
                animated: arguments.bool(at: 0) ?? true)
        case "flashScrollIndicators":
            scrollView.flashScrollIndicators()
        default:
            break
        }
    }

    // MARK: Events

    private var sink: (any ReactSurfaceInputSink)? { touchHandler?.sink }

    private func contentOffsetDidChange() {
        // A move made while nothing is scrolling (a command, or the content
        // shrinking under it) is already at rest.
        if scrollView.interactionPhase == .idle {
            forceNextScrollEvent()
        }
        sendScrollIfDue()
        if scrollView.interactionPhase == .idle {
            recordContentOffset()
        }
    }

    /// Sends `onScroll` unless the throttle holds it back, as React Native's
    /// iOS scroll view does.
    private func sendScrollIfDue() {
        let throttle = props.scrollEventThrottle
        guard throttle >= 0 else { return }
        let now = view.uiContext.clock.now
        if throttle > 1_000 / 60, let lastScrollEvent,
            now.rawValue &- lastScrollEvent.rawValue < UInt64(throttle * 1_000_000)
        {
            return
        }
        lastScrollEvent = now
        reportedOffset = scrollView.contentOffset
        send(.scroll)
    }

    /// Lets the next `onScroll` through the throttle: each drag and momentum
    /// boundary and each command starts a new run of events.
    private func forceNextScrollEvent() {
        lastScrollEvent = nil
    }

    /// When scrolling stops, JavaScript learns where it stopped even if the
    /// throttle held back the last move.
    private func reportRestingOffset() {
        forceNextScrollEvent()
        if reportedOffset != scrollView.contentOffset { sendScrollIfDue() }
    }

    private func interactionPhaseDidChange(from previous: ScrollInteractionPhase) {
        let current = scrollView.interactionPhase
        forceNextScrollEvent()
        if previous == .dragging || current == .idle { reportRestingOffset() }
        switch (previous, current) {
        case (.idle, .dragging), (.animating, .dragging):
            send(.beginDrag)
        case (.decelerating, .dragging):
            send(.momentumEnd)
            send(.beginDrag)
        case (.dragging, .decelerating):
            sendEndDrag(target: scrollView.restingTarget ?? scrollView.contentOffset)
            send(.momentumBegin)
        case (.dragging, .idle):
            sendEndDrag(target: scrollView.contentOffset)
            recordContentOffset()
        case (.decelerating, .idle), (.animating, .idle):
            send(.momentumEnd)
            recordContentOffset()
        default:
            break
        }
    }

    private func sendEndDrag(target: Point) {
        var metrics = metrics()
        metrics.velocity = Point(
            x: scrollView.scrollVelocity.x / 1_000, y: scrollView.scrollVelocity.y / 1_000)
        metrics.targetContentOffset = target
        sink?.dispatchScrollEvent(.endDrag, tag: tag, metrics: metrics)
    }

    private func send(_ type: ReactScrollEventType) {
        sink?.dispatchScrollEvent(type, tag: tag, metrics: metrics())
    }

    private func metrics() -> ReactScrollMetrics {
        ReactScrollMetrics(
            contentOffset: scrollView.contentOffset,
            contentSize: scrollView.contentSize,
            containerSize: scrollView.frame.size,
            contentInset: scrollView.contentInsets,
            timestamp: Double(view.uiContext.clock.now.rawValue) / 1_000_000_000)
    }

    private func recordContentOffset() {
        sink?.updateScrollContentOffset(tag: tag, offset: scrollView.contentOffset)
    }

    // MARK: Paging and snapping

    /// Where a drag comes to rest, as React Native's iOS scroll view chooses
    /// in `scrollViewWillEndDragging`: a page at a time with paging, the snap
    /// point in the direction of travel with snap offsets or an interval.
    private func restingOffset(proposed: Point, velocity: Point) -> Point {
        let horizontal = props.horizontal
        let along = { (point: Point) in horizontal ? point.x : point.y }
        let place = { (value: Double) in
            horizontal ? Point(x: value, y: proposed.y) : Point(x: proposed.x, y: value)
        }
        let speed = along(velocity)
        let current = along(scrollView.contentOffset)
        let viewport = horizontal ? scrollView.frame.size.width : scrollView.frame.size.height

        if props.pagingEnabled, viewport > 0 {
            let position = current / viewport
            let page =
                speed > 0
                ? position.rounded(.down) + 1
                : speed < 0
                    ? position.rounded(.up) - 1
                    : position.rounded()
            return place(page * viewport)
        }
        let base = props.disableIntervalMomentum ? current : along(proposed)
        if !props.snapToOffsets.isEmpty {
            return place(snap(base, toOffsets: props.snapToOffsets.sorted(), speed: speed))
        }
        if props.snapToInterval > 0 {
            let interval = props.snapToInterval
            let alignment: Double =
                switch props.snapToAlignment {
                case .start: 0
                case .center: (viewport - interval) / 2
                case .end: viewport - interval
                }
            let index = (base + alignment) / interval
            let snapped =
                speed > 0 ? index.rounded(.up) : speed < 0 ? index.rounded(.down) : index.rounded()
            return place(snapped * interval - alignment)
        }
        return proposed
    }

    private func snap(_ offset: Double, toOffsets offsets: [Double], speed: Double) -> Double {
        guard let first = offsets.first, let last = offsets.last else { return offset }
        if offset <= first { return props.snapToStart ? first : offset }
        if offset >= last { return props.snapToEnd ? last : offset }
        let upper = offsets.first { $0 >= offset } ?? last
        let lower = offsets.last { $0 <= offset } ?? first
        if speed > 0 { return upper }
        if speed < 0 { return lower }
        return offset - lower <= upper - offset ? lower : upper
    }
}
