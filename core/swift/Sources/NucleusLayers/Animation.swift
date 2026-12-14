public import NucleusGeometry
public import NucleusAnimation
public import NucleusComposition

// Authored animation properties pass unchanged through the commit stage.
public typealias LayerAnimationKeyPath = NucleusComposition.LayerAnimationKeyPath

/// Animation timing descriptor. Carries one of: linear (no
/// params), cubic-bezier control points, or spring physics parameters —
/// the consumer evaluator switches exhaustively over the enum.
public typealias AnimationCurve = NucleusAnimation.AnimationCurve

/// Producer-owned animation value. Associated values prevent a scalar
/// animation from carrying unused geometry and transform storage.
public enum AnimationEndpoint: Sendable, Equatable {
    case scalar(Double)
    case transform(GeometryTransform)

    public static let zero = AnimationEndpoint.scalar(0)
}

/// Producer-side animation specification. Keyed by `keyPath`; the
/// consumer reads `from`/`to` against the endpoint case that matches the
/// key path. `curve` selects the per-frame sampling rule (linear,
/// cubic-bezier, or spring physics — all evaluated consumer-side).
public struct Animation: Sendable, Equatable {
    public var id: UInt64
    public var completionToken: UInt64
    public var keyPath: LayerAnimationKeyPath
    public var duration: Double
    public var fromEndpoint: AnimationEndpoint
    public var toEndpoint: AnimationEndpoint
    public var curve: AnimationCurve

    public init(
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
    public static func scalar(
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
    public static func transform(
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
