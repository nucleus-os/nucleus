internal import BitmeadowAnimation
import BitmeadowGeometry

/// How a property of a view follows the offset of a scroll view.
///
/// Each stop pairs a content offset with a value. Between two stops the value
/// changes evenly, and past the first or last it stays there. A title that
/// fades out over the first 60 points:
///
/// ```swift
/// title.setScrollEffects(
///     [ScrollEffect(.opacity, stops: [.init(offset: 0, value: 1), .init(offset: 60, value: 0)])],
///     following: scrollView)
/// ```
public struct ScrollEffect: Equatable, Sendable {
    public enum Property: Sendable {
        /// Takes the place of the view's `alphaValue`.
        case opacity
        /// Takes the place of a `VisualEffectView`'s `materialOpacity`.
        case materialOpacity
        /// Points added to where the view is.
        case translationX
        case translationY
        /// A factor on both axes, about the view's center.
        case scale
        /// Degrees clockwise about the view's center.
        case rotation
    }

    /// The value at one content offset.
    public struct Stop: Equatable, Sendable {
        public var offset: Double
        public var value: Double

        public init(offset: Double, value: Double) {
            self.offset = offset
            self.value = value
        }
    }

    public let property: Property
    /// The axis whose offset it follows.
    public let axis: ScrollAxis
    public let stops: [Stop]

    /// Takes 1 to 16 stops with finite values and rising offsets.
    public init(_ property: Property, axis: ScrollAxis = .vertical, stops: [Stop]) {
        precondition(
            PropertyExpression.input().interpolated(
                stops.map { PropertyExpression.Knot($0.offset, $0.value) }
            ).isValid(inputs: 1),
            "a scroll effect takes 1 to 16 finite stops with rising offsets")
        self.property = property
        self.axis = axis
        self.stops = stops
    }

    fileprivate var linked: [LinkedProperty] {
        switch property {
        case .opacity: [.opacity]
        case .materialOpacity: [.materialOpacity]
        case .translationX: [.translationX]
        case .translationY: [.translationY]
        case .scale: [.scaleX, .scaleY]
        case .rotation: [.rotation]
        }
    }

    fileprivate var expression: PropertyExpression {
        let factor = property == .rotation ? Double.pi / 180 : 1
        return .input().interpolated(stops.map { .init($0.offset, $0.value * factor) })
    }
}

/// The effects of a view, and what they follow.
struct ViewScrollEffects: ~Sendable {
    weak var scrollView: ScrollView?
    var effects: [ScrollEffect]

    /// What the effects add to the view's own transform now, about its center.
    @MainActor var transform: AffineTransform? {
        guard let offset = scrollView?.contentOffset else { return nil }
        var move = Point.zero
        var scale = 1.0
        var degrees = 0.0
        var composes = false
        for effect in effects {
            let input = effect.axis == .vertical ? offset.y : offset.x
            guard let value = effect.value(at: input) else { continue }
            switch effect.property {
            case .opacity, .materialOpacity: continue
            case .translationX: move.x = value
            case .translationY: move.y = value
            case .scale: scale = value
            case .rotation: degrees = value
            }
            composes = true
        }
        guard composes else { return nil }
        return AffineTransform.translation(x: move.x, y: move.y)
            .concatenating(.rotation(degrees: degrees))
            .concatenating(.scale(x: scale, y: scale))
    }
}

extension ScrollEffect {
    fileprivate func value(at offset: Double) -> Double? {
        PropertyExpression.input()
            .interpolated(stops.map { .init($0.offset, $0.value) }).value([offset])
    }
}

extension View {
    /// Let properties of this view follow the offset of `scrollView`, replacing
    /// the effects it had. No effects, or no scroll view, ends them.
    ///
    /// The renderer applies them in every frame, so they stay in step with the
    /// content through a fling, a bounce and an application that is busy. The
    /// view's own properties keep their values, and it takes the pointer where
    /// it is shown. Each property can appear once.
    public func setScrollEffects(_ effects: [ScrollEffect], following scrollView: ScrollView?) {
        precondition(
            effects.indices.allSatisfy { index in
                !effects[..<index].contains { $0.property == effects[index].property }
            },
            "each property follows a scroll view once")
        var ended = Set((scrollEffects?.effects ?? []).flatMap(\.linked))
        if let scrollView, !effects.isEmpty {
            scrollEffects = ViewScrollEffects(scrollView: scrollView, effects: effects)
            for effect in effects {
                let source: LinkedProperty =
                    effect.axis == .vertical ? .scrollOffsetY : .scrollOffsetX
                for property in effect.linked {
                    ended.remove(property)
                    link(
                        property, to: effect.expression,
                        following: [.view(scrollView.clipView, source)])
                }
            }
        } else {
            scrollEffects = nil
        }
        for property in ended { unlink(property) }
    }
}
