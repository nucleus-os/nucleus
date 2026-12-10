import Swift

public enum AnimationCurve: Swift.Equatable, Swift.Sendable {
    case linear
    case bezier(
        p1x: Swift.Float,
        p1y: Swift.Float,
        p2x: Swift.Float,
        p2y: Swift.Float)
    case spring(
        stiffness: Swift.Float,
        damping: Swift.Float,
        mass: Swift.Float,
        initialVelocity: Swift.Float)
}

/// Cubic-bezier timing function. Apple `CAMediaTimingFunction` layout:
/// two control points in [0, 1] × [0, 1] define the easing curve between
/// (0, 0) and (1, 1). The consumer evaluator solves for `y(t)` per frame.
public struct BezierCurve: Swift.Sendable, Swift.Equatable {
    public var p1x: Swift.Float
    public var p1y: Swift.Float
    public var p2x: Swift.Float
    public var p2y: Swift.Float

    public init(_ p1x: Swift.Float, _ p1y: Swift.Float, _ p2x: Swift.Float, _ p2y: Swift.Float) {
        self.p1x = p1x
        self.p1y = p1y
        self.p2x = p2x
        self.p2y = p2y
    }

    public static let linear = BezierCurve(0, 0, 1, 1)
    public static let easeIn = BezierCurve(0.42, 0, 1, 1)
    public static let easeOut = BezierCurve(0, 0, 0.58, 1)
    public static let easeInEaseOut = BezierCurve(0.42, 0, 0.58, 1)
    /// Apple `CAMediaTimingFunction.default` — the implicit-action curve
    /// for unconfigured property writes.
    public static let `default` = BezierCurve(0.25, 0.1, 0.25, 1)
}

/// Spring physics descriptor (Apple `CASpringAnimation` semantics). The
/// consumer evaluator integrates a damped harmonic oscillator each frame
/// and seeds re-targets with the current sampled velocity.
public struct SpringCurve: Swift.Sendable, Swift.Equatable {
    public var stiffness: Swift.Float
    public var damping: Swift.Float
    public var mass: Swift.Float
    public var initialVelocity: Swift.Float

    public init(
        stiffness: Swift.Float, damping: Swift.Float, mass: Swift.Float = 1,
        initialVelocity: Swift.Float = 0
    ) {
        self.stiffness = stiffness
        self.damping = damping
        self.mass = mass
        self.initialVelocity = initialVelocity
    }

    /// AppKit-shaped default for an interactive snap-back: stiff but
    /// well-damped, no overshoot.
    public static let snappy = SpringCurve(stiffness: 300, damping: 30)
}

extension AnimationCurve {
    public static func bezier(_ curve: BezierCurve) -> AnimationCurve {
        .bezier(p1x: curve.p1x, p1y: curve.p1y, p2x: curve.p2x, p2y: curve.p2y)
    }

    public static func spring(_ curve: SpringCurve) -> AnimationCurve {
        .spring(
            stiffness: curve.stiffness,
            damping: curve.damping,
            mass: curve.mass,
            initialVelocity: curve.initialVelocity)
    }
}

public enum LayerAnimationKeyPath: Swift.CaseIterable, Swift.Hashable, Swift.Sendable {
    case none
    case opacity
    case cornerRadius
    case positionX
    case positionY
    case boundsW
    case boundsH
    case anchorPointX
    case anchorPointY
    case transform
    case scrollOffsetX
    case scrollOffsetY
    case borderTopWidth
    case borderRightWidth
    case borderBottomWidth
    case borderLeftWidth
}

public enum ImplicitActionKeyPath: Swift.Sendable {
    case frame
    case opacity
}

public enum ImplicitActionKind: Swift.Sendable {
    case spring
    case scalar
}

public struct ImplicitActionRow: Swift.Equatable, Swift.Sendable {
    public var role: LayerRole
    public var keyPath: ImplicitActionKeyPath
    public var kind: ImplicitActionKind
    public var mass: Swift.Float
    public var stiffness: Swift.Float
    public var damping: Swift.Float
    public var duration: Swift.Double
    public var c1x: Swift.Float
    public var c1y: Swift.Float
    public var c2x: Swift.Float
    public var c2y: Swift.Float
    public init(
        role: LayerRole = .generic, keyPath: ImplicitActionKeyPath = .frame,
        kind: ImplicitActionKind = .spring,
        mass: Swift.Float = 0, stiffness: Swift.Float = 0, damping: Swift.Float = 0,
        duration: Swift.Double = 0, c1x: Swift.Float = 0, c1y: Swift.Float = 0,
        c2x: Swift.Float = 0, c2y: Swift.Float = 0
    ) {
        self.role = role
        self.keyPath = keyPath
        self.kind = kind
        self.mass = mass
        self.stiffness = stiffness
        self.damping = damping
        self.duration = duration
        self.c1x = c1x
        self.c1y = c1y
        self.c2x = c2x
        self.c2y = c2y
    }
}
