internal import NucleusGeometry
package import NucleusAnimation
package import NucleusComposition

// Authored animation properties pass unchanged through the commit stage.
package typealias LayerAnimationKeyPath = NucleusComposition.LayerAnimationKeyPath

/// Animation timing descriptor. Carries one of: linear (no
/// params), cubic-bezier control points, or spring physics parameters —
/// the consumer evaluator switches exhaustively over the enum.
package typealias AnimationCurve = NucleusAnimation.AnimationCurve

/// Producer-owned animation value. Associated values prevent a scalar
/// animation from carrying unused geometry and transform storage.
package enum AnimationEndpoint: Sendable, Equatable {
    case scalar(Double)
    case transform(GeometryTransform)

    package static let zero = AnimationEndpoint.scalar(0)
}

/// Producer-side animation specification. Keyed by `keyPath`; the
/// consumer reads `from`/`to` against the endpoint case that matches the
/// key path. `curve` selects the per-frame sampling rule (linear,
/// cubic-bezier, or spring physics — all evaluated consumer-side).
package struct Animation: Sendable, Equatable {
    package var id: UInt64
    package var completionToken: UInt64
    package var keyPath: LayerAnimationKeyPath
    package var duration: Double
    package var fromEndpoint: AnimationEndpoint
    package var toEndpoint: AnimationEndpoint
    package var curve: AnimationCurve
    /// The presentation time it begins at, for a motion its producer follows
    /// on the same clock; nil for the first presentation that evaluates it.
    package var beginNanoseconds: UInt64?
    /// How much of the way a timed scalar may go before its producer
    /// publishes it again.
    package var limit: Double = 1

    package init(
        id: UInt64 = 0,
        completionToken: UInt64 = 0,
        keyPath: LayerAnimationKeyPath = .opacity,
        duration: Double,
        from: AnimationEndpoint = .zero,
        to: AnimationEndpoint = .zero,
        curve: AnimationCurve = .bezier(.default)
    ) {
        self.id = id
        self.completionToken = completionToken
        self.keyPath = keyPath
        self.duration = duration
        self.fromEndpoint = from
        self.toEndpoint = to
        self.curve = curve
    }

    /// Convenience: scalar animation on a property whose endpoint is
    /// read via `endpoint.scalar` (opacity, corner_radius, scroll_offset_*,
    /// position_*, anchor_point_*, bounds_*, border_*_width).
    package static func scalar(
        keyPath: LayerAnimationKeyPath,
        from: Double,
        to: Double,
        duration: Double,
        curve: AnimationCurve = .bezier(.default),
        id: UInt64 = 0,
        completionToken: UInt64 = 0
    ) -> Animation {
        Animation(
            id: id, completionToken: completionToken,
            keyPath: keyPath, duration: duration,
            from: .scalar(from), to: .scalar(to), curve: curve
        )
    }

    /// Complete 4×4 transform animation. The model transform remains the final
    /// value while the renderer owns the in-flight presentation override.
    package static func transform(
        from: GeometryTransform,
        to: GeometryTransform,
        duration: Double,
        curve: AnimationCurve = .bezier(.default),
        id: UInt64 = 0,
        completionToken: UInt64 = 0
    ) -> Animation {
        Animation(
            id: id,
            completionToken: completionToken,
            keyPath: .transform,
            duration: duration,
            from: .transform(from),
            to: .transform(to),
            curve: curve
        )
    }

}
