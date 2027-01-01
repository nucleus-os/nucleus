//
// CoreAnimation-inspired native animation: BasicAnimation (timed bezier) and
// SpringAnimation (damped harmonic oscillator), plus their compound-Frame
// counterparts. The per-layer `animations` list holds in-flight records; the
// per-frame tick (`RetainedTreeStore.tick`) evaluates each at the present time,
// writes the interpolated value into the layer's presentation override (or, for
// transform components, rebuilds the combined transform matrix), commits the
// final model value when an animation completes, and fires completion events.
//
// Naming follows Apple's CoreAnimation 1:1. The
// `TimingFunction` (cubic bezier) is the one already ported in
// `RenderPresentationState.swift`; this file reuses it. `M44` rotate/translate/
// scale/concat come from `RenderM44Math.swift`.

package import BitmeadowAnimation

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import CRT
#elseif arch(wasm32)
import WasmLibc
#endif

// MARK: - Key paths + values

/// The animatable property a record drives. Mirrors `animation.RenderAnimationKeyPath`.
package enum RenderAnimationKeyPath: Hashable, Sendable {
    case positionX
    case positionY
    case opacity
    /// Complete producer-authored 4×4 transform. Kept distinct from the
    /// component slots used by compositor-owned effects so a view transform is
    /// replaced atomically.
    case transform
    case transformScaleX
    case transformScaleY
    case transformScaleZ
    case transformRotationX
    case transformRotationY
    case transformRotationZ
    case transformTranslationX
    case transformTranslationY
    case transformTranslationZ
    case anchorPointX
    case anchorPointY
    case cornerRadius
    case boundsWidth
    case boundsHeight
    case scrollOffsetX
    case scrollOffsetY
    /// Compound rect of (left, top, right, bottom). Drives `position` and
    /// `bounds` overrides together as one retargetable record.
    case frame

    /// True for the nine scalar transform components (handled by transform
    /// matrix rebuild, not a direct override field). Mirrors
    /// `isTransformComponentKeyPath`.
    var isTransformComponent: Bool {
        switch self {
        case .transformScaleX, .transformScaleY, .transformScaleZ,
            .transformRotationX, .transformRotationY, .transformRotationZ,
            .transformTranslationX, .transformTranslationY, .transformTranslationZ:
            return true
        default:
            return false
        }
    }
}

package typealias AnimationSlotKey = RenderAnimationKeyPath

/// Tagged value returned by an animation step. Frame-typed animations return
/// `.frame`; everything else `.scalar`. Mirrors `animation.AnimationValue`.
package enum AnimationValue: Equatable, Sendable {
    case scalar(Float)
    case frame(Frame)
    case transform(M44)

    var scalarOrZero: Float {
        switch self {
        case .scalar(let s): return s
        case .frame, .transform: return 0
        }
    }
}

/// One step's evaluation: the interpolated value + whether the animation is
/// complete. Mirrors `animation.AnimationResult`.
package struct AnimationResult: Equatable, Sendable {
    package var value: AnimationValue
    package var done: Bool

    package init(value: AnimationValue, done: Bool) {
        self.value = value
        self.done = done
    }
}

/// Opaque animation identity (0 = none). Mirrors `animation.AnimationID`.
package struct AnimationID: Equatable, Hashable, Sendable {
    package var raw: UInt64 = 0
    package init(raw: UInt64 = 0) { self.raw = raw }
    package static let none = AnimationID(raw: 0)
}

/// Opaque completion token (0 = none). Mirrors `animation.CompletionToken`.
package struct CompletionToken: Equatable, Hashable, Sendable {
    package var raw: UInt64 = 0
    package init(raw: UInt64 = 0) { self.raw = raw }
    package static let none = CompletionToken(raw: 0)
}

// MARK: - Components

extension RenderAnimationKeyPath {
    /// The distance from rest, in this property's units, below which a
    /// spring's displacement and velocity count as settled. Point-valued
    /// properties settle at a hundredth of a point, unitless ones at a
    /// ten-thousandth.
    var restThreshold: Float {
        switch self {
        case .positionX, .positionY, .boundsWidth, .boundsHeight, .scrollOffsetX,
            .scrollOffsetY, .frame, .cornerRadius, .transformTranslationX,
            .transformTranslationY, .transformTranslationZ:
            return 0.01
        case .opacity, .transform, .transformScaleX, .transformScaleY, .transformScaleZ,
            .transformRotationX, .transformRotationY, .transformRotationZ, .anchorPointX,
            .anchorPointY:
            return 0.0001
        }
    }
}

/// An animatable value as the independent `Float` components its springs and
/// rates run on, stored inline: one scalar, a frame's four edges, or a
/// transform's sixteen entries.
package protocol AnimationComponents: Equatable, Sendable {
    static var zero: Self { get }
    static var componentCount: Int { get }
    subscript(component index: Int) -> Float { get set }
}

extension AnimationComponents {
    init(components: (Int) -> Float) {
        self = .zero
        for index in 0..<Self.componentCount { self[component: index] = components(index) }
    }
}

extension Float: AnimationComponents {
    package static var componentCount: Int { 1 }
    package subscript(component index: Int) -> Float {
        get { self }
        set { self = newValue }
    }
}

extension Frame: AnimationComponents {
    package static let zero = Frame(left: 0, top: 0, right: 0, bottom: 0)
    package static var componentCount: Int { 4 }
    package subscript(component index: Int) -> Float {
        get {
            switch index {
            case 0: return left
            case 1: return top
            case 2: return right
            default: return bottom
            }
        }
        set {
            switch index {
            case 0: left = newValue
            case 1: top = newValue
            case 2: right = newValue
            default: bottom = newValue
            }
        }
    }
}

/// Entries in column-major order.
extension M44: AnimationComponents {
    package static let zero = M44(.zero, .zero, .zero, .zero)
    package static var componentCount: Int { 16 }
    package subscript(component index: Int) -> Float {
        get {
            switch index / 4 {
            case 0: return c0[index % 4]
            case 1: return c1[index % 4]
            case 2: return c2[index % 4]
            default: return c3[index % 4]
            }
        }
        set {
            switch index / 4 {
            case 0: c0[index % 4] = newValue
            case 1: c1[index % 4] = newValue
            case 2: c2[index % 4] = newValue
            default: c3[index % 4] = newValue
            }
        }
    }
}

// MARK: - Springs

/// The closed-form motion of a damped harmonic oscillator toward rest, as
/// Core Animation's springs move: a spring's displacement and velocity at any
/// time follow from its parameters and its initial displacement and velocity
/// alone, so evaluating it at any presentation time needs no history.
package struct SpringMotion: Equatable, Sendable {
    /// Undamped angular frequency, in radians per second.
    package let naturalFrequency: Double
    /// Damping ratio: below 1 oscillates, 1 is critical, above 1 creeps.
    package let dampingRatio: Double

    package init(mass: Float, stiffness: Float, damping: Float) {
        let mass = Double(max(mass, .leastNormalMagnitude))
        let stiffness = Double(max(stiffness, .leastNormalMagnitude))
        naturalFrequency = (stiffness / mass).squareRoot()
        dampingRatio = Double(max(damping, 0)) / (2 * (stiffness * mass).squareRoot())
    }

    private var isCritical: Bool { abs(dampingRatio - 1) < 1e-6 }

    /// Displacement from rest and velocity `t` seconds after starting with
    /// displacement `x0` and velocity `v0`.
    package func state(displacement x0: Double, velocity v0: Double, at t: Double)
        -> (displacement: Double, velocity: Double)
    {
        let w0 = naturalFrequency
        let zeta = dampingRatio
        if isCritical {
            let b = v0 + w0 * x0
            let decay = exp(-w0 * t)
            return ((x0 + b * t) * decay, (b - w0 * (x0 + b * t)) * decay)
        }
        if zeta < 1 {
            let wd = w0 * (1 - zeta * zeta).squareRoot()
            let a = x0
            let b = (v0 + zeta * w0 * x0) / wd
            let decay = exp(-zeta * w0 * t)
            let cosine = cos(wd * t)
            let sine = sin(wd * t)
            return (
                decay * (a * cosine + b * sine),
                decay * ((b * wd - zeta * w0 * a) * cosine - (a * wd + zeta * w0 * b) * sine)
            )
        }
        let spread = w0 * (zeta * zeta - 1).squareRoot()
        let r1 = -zeta * w0 + spread
        let r2 = -zeta * w0 - spread
        let c2 = (v0 - r1 * x0) / (r2 - r1)
        let c1 = x0 - c2
        let e1 = exp(r1 * t)
        let e2 = exp(r2 * t)
        return (c1 * e1 + c2 * e2, c1 * r1 * e1 + c2 * r2 * e2)
    }

    /// Seconds after which displacement stays within `threshold` and so
    /// does the travel the velocity still carries, velocity over the natural
    /// frequency: the time a monotone bound on both falls below it. Velocity
    /// is per second, so comparing it to a distance directly would hold a
    /// spring in motion for a natural period after it visibly rests.
    /// Undamped motion never settles.
    package func settlingDuration(
        displacement x0: Double, velocity v0: Double, threshold: Double
    ) -> Double {
        let w0 = naturalFrequency
        let zeta = dampingRatio
        guard zeta > 0 else { return .infinity }
        let bound: (Double) -> Double
        var start = 0.0
        if isCritical {
            let b = v0 + w0 * x0
            // (|x0| + |b|t)e^(-w0 t) and its derivative's bound fall from
            // 1/w0 on.
            bound = { t in
                let decay = exp(-w0 * t)
                return max(
                    (abs(x0) + abs(b) * t) * decay,
                    (abs(b) / w0 + abs(x0) + abs(b) * t) * decay)
            }
            start = 1 / w0
        } else if zeta < 1 {
            let wd = w0 * (1 - zeta * zeta).squareRoot()
            let a = x0
            let b = (v0 + zeta * w0 * x0) / wd
            let displacementAmplitude = (a * a + b * b).squareRoot()
            let p = b * wd - zeta * w0 * a
            let q = a * wd + zeta * w0 * b
            let velocityAmplitude = (p * p + q * q).squareRoot() / w0
            let amplitude = max(displacementAmplitude, velocityAmplitude)
            guard amplitude > threshold else { return 0 }
            return log(amplitude / threshold) / (zeta * w0)
        } else {
            let spread = w0 * (zeta * zeta - 1).squareRoot()
            let r1 = -zeta * w0 + spread
            let r2 = -zeta * w0 - spread
            let c2 = (v0 - r1 * x0) / (r2 - r1)
            let c1 = x0 - c2
            bound = { t in
                let e1 = exp(r1 * t)
                let e2 = exp(r2 * t)
                return max(
                    abs(c1) * e1 + abs(c2) * e2,
                    (abs(c1 * r1) * e1 + abs(c2 * r2) * e2) / w0)
            }
        }
        guard bound(start) > threshold else {
            return start == 0 ? 0 : Self.bisect(bound, threshold, 0, start)
        }
        var high = max(start * 2, 1 / w0)
        while bound(high) > threshold {
            high *= 2
            if high > 3_600 { return .infinity }
        }
        return Self.bisect(bound, threshold, start, high)
    }

    /// The time in `low...high` where a bound falling through `threshold`
    /// crosses it, to a microsecond.
    private static func bisect(
        _ bound: (Double) -> Double, _ threshold: Double, _ low: Double, _ high: Double
    ) -> Double {
        var low = low
        var high = high
        while high - low > 1e-6 {
            let middle = (low + high) / 2
            if bound(middle) > threshold { low = middle } else { high = middle }
        }
        return high
    }
}

/// A spring's per-component motion: each component moves independently with
/// shared parameters, and the whole settles when the slowest component does.
struct SpringCurve<Value: AnimationComponents>: Equatable, Sendable {
    let motion: SpringMotion
    private(set) var from: Value
    let to: Value
    private(set) var velocity: Value
    let threshold: Float
    /// Seconds from begin until every component rests.
    private(set) var settlingDuration: Double

    init(
        from: Value, to: Value, velocity: Value, mass: Float, stiffness: Float,
        damping: Float, threshold: Float
    ) {
        motion = SpringMotion(mass: mass, stiffness: stiffness, damping: damping)
        self.from = from
        self.to = to
        self.velocity = velocity
        self.threshold = threshold
        settlingDuration = 0
        settlingDuration = computeSettlingDuration()
    }

    /// Restart from `from` with `velocity`, as when interrupting another
    /// animation.
    mutating func restart(from: Value, velocity: Value) {
        self.from = from
        self.velocity = velocity
        settlingDuration = computeSettlingDuration()
    }

    private func computeSettlingDuration() -> Double {
        var duration = 0.0
        for index in 0..<Value.componentCount {
            duration = max(
                duration,
                motion.settlingDuration(
                    displacement: displacement(index),
                    velocity: Double(velocity[component: index]),
                    threshold: Double(threshold)))
        }
        return duration
    }

    private func displacement(_ index: Int) -> Double {
        Double(from[component: index] - to[component: index])
    }

    func value(atElapsed t: Double) -> Value {
        guard t < settlingDuration else { return to }
        return Value { index in
            let state = motion.state(
                displacement: displacement(index),
                velocity: Double(velocity[component: index]), at: t)
            return to[component: index] + Float(state.displacement)
        }
    }

    func velocity(atElapsed t: Double) -> Value {
        guard t < settlingDuration else { return .zero }
        return Value { index in
            Float(
                motion.state(
                    displacement: displacement(index),
                    velocity: Double(velocity[component: index]), at: t
                ).velocity)
        }
    }
}

// MARK: - Basic (timed bezier) animations

/// Timed cubic-bezier scalar interpolation. Mirrors `animation.BasicAnimation`.
package struct BasicAnimation: Equatable, Sendable {
    package var keyPath: RenderAnimationKeyPath
    package var fromValue: Float
    package var toValue: Float
    package var duration: Double = 0.25
    package var timingFunction: TimingFunction = .default
    package var beginTime: Double = 0

    package init(
        keyPath: RenderAnimationKeyPath, fromValue: Float, toValue: Float,
        duration: Double = 0.25, timingFunction: TimingFunction = .default,
        beginTime: Double = 0
    ) {
        self.keyPath = keyPath
        self.fromValue = fromValue
        self.toValue = toValue
        self.duration = duration
        self.timingFunction = timingFunction
        self.beginTime = beginTime
    }

    func value(atElapsed elapsed: Double) -> Float {
        let eased = timingFunction.evaluate(progress(elapsed))
        return eased == 1 ? toValue : fromValue + (toValue - fromValue) * eased
    }

    func progress(_ elapsed: Double) -> Float {
        duration > 0 ? Float(min(max(elapsed, 0) / duration, 1)) : 1
    }
}

/// A spring driving one scalar: the closed-form damped oscillator from
/// `fromValue` with `initialVelocity` toward `toValue`. Mirrors
/// `animation.SpringAnimation`.
package struct SpringAnimation: Equatable, Sendable {
    package var keyPath: RenderAnimationKeyPath
    package var beginTime: Double = 0
    var curve: SpringCurve<Float>

    package var fromValue: Float { curve.from }
    package var toValue: Float { curve.to }
    package var initialVelocity: Float { curve.velocity }
    package var settlingDuration: Double { curve.settlingDuration }

    package init(
        keyPath: RenderAnimationKeyPath, fromValue: Float, toValue: Float,
        mass: Float = 1.0, stiffness: Float = 100.0, damping: Float = 10.0,
        initialVelocity: Float = 0.0, beginTime: Double = 0
    ) {
        self.keyPath = keyPath
        self.beginTime = beginTime
        curve = SpringCurve(
            from: fromValue, to: toValue, velocity: initialVelocity, mass: mass,
            stiffness: stiffness, damping: damping, threshold: keyPath.restThreshold)
    }
}

/// A scalar that follows a scroll: the offset itself, or what moves with it.
/// The scroll view publishes it again whenever its motion or its prepared
/// content changes.
package struct ScrollAnimation: Equatable, Sendable {
    package var keyPath: RenderAnimationKeyPath
    package var track: ScrollTrack
    package var beginTime: Double = 0

    package init(keyPath: RenderAnimationKeyPath, track: ScrollTrack) {
        self.keyPath = keyPath
        self.track = track
    }

    func value(atElapsed elapsed: Double) -> Float { Float(track.offset(at: elapsed)) }
    func exactValue(atElapsed elapsed: Double) -> Float { Float(track.exactOffset(at: elapsed)) }
}

/// Compound-frame counterpart of `BasicAnimation`. Mirrors
/// `animation.BasicFrameAnimation`.
package struct BasicFrameAnimation: Equatable, Sendable {
    package var keyPath: RenderAnimationKeyPath
    package var fromValue: Frame
    package var toValue: Frame
    package var duration: Double = 0.25
    package var timingFunction: TimingFunction = .default
    package var beginTime: Double = 0

    package init(
        keyPath: RenderAnimationKeyPath, fromValue: Frame, toValue: Frame,
        duration: Double = 0.25, timingFunction: TimingFunction = .default,
        beginTime: Double = 0
    ) {
        self.keyPath = keyPath
        self.fromValue = fromValue
        self.toValue = toValue
        self.duration = duration
        self.timingFunction = timingFunction
        self.beginTime = beginTime
    }

    func value(atElapsed elapsed: Double) -> Frame {
        let t: Float = duration > 0 ? Float(min(max(elapsed, 0) / duration, 1)) : 1
        return Self.lerp(fromValue, toValue, timingFunction.evaluate(t))
    }

    static func lerp(_ a: Frame, _ b: Frame, _ eased: Float) -> Frame {
        Frame(
            left: a.left + (b.left - a.left) * eased,
            top: a.top + (b.top - a.top) * eased,
            right: a.right + (b.right - a.right) * eased,
            bottom: a.bottom + (b.bottom - a.bottom) * eased)
    }
}

/// Timed interpolation of one complete 4×4 transform.
///
/// Matrix interpolation deliberately preserves arbitrary affine, perspective,
/// reflection, and shear values. Higher-level component animations continue to
/// use their dedicated slots when decomposition semantics are required.
package struct BasicTransformAnimation: Equatable, Sendable {
    package var keyPath: RenderAnimationKeyPath
    package var fromValue: M44
    package var toValue: M44
    package var duration: Double = 0.25
    package var timingFunction: TimingFunction = .default
    package var beginTime: Double = 0

    package init(
        keyPath: RenderAnimationKeyPath = .transform,
        fromValue: M44,
        toValue: M44,
        duration: Double = 0.25,
        timingFunction: TimingFunction = .default,
        beginTime: Double = 0
    ) {
        self.keyPath = keyPath
        self.fromValue = fromValue
        self.toValue = toValue
        self.duration = duration
        self.timingFunction = timingFunction
        self.beginTime = beginTime
    }

    func value(atElapsed elapsed: Double) -> M44 {
        let t: Float = duration > 0 ? Float(min(max(elapsed, 0) / duration, 1)) : 1
        let eased = timingFunction.evaluate(t)
        return M44(
            fromValue.c0 + (toValue.c0 - fromValue.c0) * eased,
            fromValue.c1 + (toValue.c1 - fromValue.c1) * eased,
            fromValue.c2 + (toValue.c2 - fromValue.c2) * eased,
            fromValue.c3 + (toValue.c3 - fromValue.c3) * eased)
    }
}

/// Spring interpolation for a complete 4×4 transform. Each matrix component
/// follows the same oscillator and the record settles only when every component
/// has converged.
package struct SpringTransformAnimation: Equatable, Sendable {
    package var keyPath: RenderAnimationKeyPath
    package var beginTime: Double = 0
    var curve: SpringCurve<M44>

    package var fromValue: M44 { curve.from }
    package var toValue: M44 { curve.to }

    package init(
        keyPath: RenderAnimationKeyPath = .transform,
        fromValue: M44,
        toValue: M44,
        mass: Float = 1,
        stiffness: Float = 100,
        damping: Float = 10,
        beginTime: Double = 0
    ) {
        self.keyPath = keyPath
        self.beginTime = beginTime
        curve = SpringCurve(
            from: fromValue, to: toValue, velocity: .zero,
            mass: mass, stiffness: stiffness, damping: damping,
            threshold: keyPath.restThreshold)
    }
}

/// Compound-frame counterpart of `SpringAnimation`: each edge runs an
/// independent oscillator with shared spring parameters, settling when the
/// slowest edge does. Mirrors `animation.SpringFrameAnimation`.
package struct SpringFrameAnimation: Equatable, Sendable {
    package var keyPath: RenderAnimationKeyPath
    package var beginTime: Double = 0
    var curve: SpringCurve<Frame>

    package var fromValue: Frame { curve.from }
    package var toValue: Frame { curve.to }

    package init(
        keyPath: RenderAnimationKeyPath, fromValue: Frame, toValue: Frame,
        mass: Float = 1.0, stiffness: Float = 784.0, damping: Float = 56.0,
        initialVelocity: Frame = .zero,
        beginTime: Double = 0
    ) {
        self.keyPath = keyPath
        self.beginTime = beginTime
        curve = SpringCurve(
            from: fromValue, to: toValue, velocity: initialVelocity,
            mass: mass, stiffness: stiffness, damping: damping,
            threshold: keyPath.restThreshold)
    }
}

// MARK: - Animation union

/// One of the animation variants. Each is a pure function of its parameters,
/// its begin time, and the presentation time it is evaluated at. Mirrors
/// `animation.Animation`.
package enum Animation: Equatable, Sendable {
    case basic(BasicAnimation)
    case spring(SpringAnimation)
    case scroll(ScrollAnimation)
    case basicFrame(BasicFrameAnimation)
    case springFrame(SpringFrameAnimation)
    case basicTransform(BasicTransformAnimation)
    case springTransform(SpringTransformAnimation)

    package var keyPath: RenderAnimationKeyPath {
        switch self {
        case .basic(let a): return a.keyPath
        case .scroll(let a): return a.keyPath
        case .spring(let a): return a.keyPath
        case .basicFrame(let a): return a.keyPath
        case .springFrame(let a): return a.keyPath
        case .basicTransform(let a): return a.keyPath
        case .springTransform(let a): return a.keyPath
        }
    }

    package var beginTime: Double {
        switch self {
        case .basic(let a): return a.beginTime
        case .scroll(let a): return a.beginTime
        case .spring(let a): return a.beginTime
        case .basicFrame(let a): return a.beginTime
        case .springFrame(let a): return a.beginTime
        case .basicTransform(let a): return a.beginTime
        case .springTransform(let a): return a.beginTime
        }
    }

    /// Seconds from begin until the animation reaches its final value.
    package var activeDuration: Double {
        switch self {
        case .basic(let a): return max(a.duration, 0)
        case .scroll(let a): return a.track.duration
        case .basicFrame(let a): return max(a.duration, 0)
        case .basicTransform(let a): return max(a.duration, 0)
        case .spring(let a): return a.curve.settlingDuration
        case .springFrame(let a): return a.curve.settlingDuration
        case .springTransform(let a): return a.curve.settlingDuration
        }
    }

    /// A conservative range for one coordinate throughout this motion.
    /// Spring energy can only decrease. For displacement x and velocity v,
    /// x² + (v / naturalFrequency)² bounds every later squared displacement.
    package func range(of component: Int) -> ClosedRange<Float>? {
        func spring<T>(_ curve: SpringCurve<T>) -> ClosedRange<Float>? {
            let to = curve.to[component: component]
            let x = Double(curve.from[component: component]) - Double(to)
            let v = Double(curve.velocity[component: component]) / curve.motion.naturalFrequency
            let radius = Float((x * x + v * v).squareRoot())
            guard radius.isFinite, to.isFinite else { return nil }
            return (to - radius)...(to + radius)
        }
        func basic(_ from: Float, _ to: Float, _ timing: TimingFunction) -> ClosedRange<Float>? {
            guard from.isFinite, to.isFinite, (0...1).contains(timing.c1y),
                (0...1).contains(timing.c2y)
            else { return nil }
            return min(from, to)...max(from, to)
        }
        switch self {
        case .spring(let a): return spring(a.curve)
        case .springTransform(let a): return spring(a.curve)
        case .basic(let a): return basic(a.fromValue, a.toValue, a.timingFunction)
        case .basicTransform(let a):
            return basic(
                a.fromValue[component: component], a.toValue[component: component],
                a.timingFunction)
        default: return nil
        }
    }

    /// The value at presentation time `time`, in seconds, and whether the
    /// animation has finished by then.
    package func evaluate(at time: Double) -> AnimationResult {
        let elapsed = max(0, time - beginTime)
        return AnimationResult(value: value(atElapsed: elapsed), done: elapsed >= activeDuration)
    }

    /// The value `elapsed` seconds after begin.
    func value(atElapsed elapsed: Double) -> AnimationValue {
        switch self {
        case .basic(let a): return .scalar(a.value(atElapsed: elapsed))
        case .scroll(let a): return .scalar(a.value(atElapsed: elapsed))
        case .basicFrame(let a): return .frame(a.value(atElapsed: elapsed))
        case .basicTransform(let a): return .transform(a.value(atElapsed: elapsed))
        case .spring(let a): return .scalar(a.curve.value(atElapsed: elapsed))
        case .springFrame(let a): return .frame(a.curve.value(atElapsed: elapsed))
        case .springTransform(let a): return .transform(a.curve.value(atElapsed: elapsed))
        }
    }

    /// The rate of change at presentation time `time`, per second: exact for
    /// springs, and from a millisecond either side for timed curves.
    func velocity(at time: Double) -> AnimationValue {
        let elapsed = max(0, time - beginTime)
        switch self {
        case .spring(let a): return .scalar(a.curve.velocity(atElapsed: elapsed))
        case .springFrame(let a): return .frame(a.curve.velocity(atElapsed: elapsed))
        case .springTransform(let a): return .transform(a.curve.velocity(atElapsed: elapsed))
        case .basic(let a): return .scalar(timedRate(at: elapsed, of: a.value(atElapsed:)))
        case .scroll(let a): return .scalar(timedRate(at: elapsed, of: a.exactValue(atElapsed:)))
        case .basicFrame(let a): return .frame(timedRate(at: elapsed, of: a.value(atElapsed:)))
        case .basicTransform(let a):
            return .transform(timedRate(at: elapsed, of: a.value(atElapsed:)))
        }
    }

    /// The rate of change of a timed curve `elapsed` seconds after begin, from
    /// its values a millisecond either side.
    private func timedRate<Value: AnimationComponents>(
        at elapsed: Double, of value: (Double) -> Value
    ) -> Value {
        guard elapsed < activeDuration else { return .zero }
        let step = 0.001
        let start = max(0, elapsed - step)
        let end = min(activeDuration, elapsed + step)
        let span = Float(end - start)
        guard span > 0 else { return .zero }
        let before = value(start)
        let after = value(end)
        return Value { (after[component: $0] - before[component: $0]) / span }
    }

    package mutating func setBeginTime(_ beginTimeS: Double) {
        switch self {
        case .basic(var a):
            a.beginTime = beginTimeS
            self = .basic(a)
        case .scroll(var a):
            a.beginTime = beginTimeS
            self = .scroll(a)
        case .spring(var a):
            a.beginTime = beginTimeS
            self = .spring(a)
        case .basicFrame(var a):
            a.beginTime = beginTimeS
            self = .basicFrame(a)
        case .springFrame(var a):
            a.beginTime = beginTimeS
            self = .springFrame(a)
        case .basicTransform(var a):
            a.beginTime = beginTimeS
            self = .basicTransform(a)
        case .springTransform(var a):
            a.beginTime = beginTimeS
            self = .springTransform(a)
        }
    }

    /// Start from the presented state of the animation this one interrupts:
    /// its value and, for a spring, its velocity. Values of another kind are
    /// ignored.
    mutating func continueFrom(value: AnimationValue, velocity: AnimationValue) {
        switch (self, value, velocity) {
        case (.basic(var a), .scalar(let from), _):
            a.fromValue = from
            self = .basic(a)
        case (.basicFrame(var a), .frame(let from), _):
            a.fromValue = from
            self = .basicFrame(a)
        case (.basicTransform(var a), .transform(let from), _):
            a.fromValue = from
            self = .basicTransform(a)
        case (.spring(var a), .scalar(let from), .scalar(let rate)):
            a.curve.restart(from: from, velocity: rate)
            self = .spring(a)
        case (.springFrame(var a), .frame(let from), .frame(let rate)):
            a.curve.restart(from: from, velocity: rate)
            self = .springFrame(a)
        case (.springTransform(var a), .transform(let from), .transform(let rate)):
            a.curve.restart(from: from, velocity: rate)
            self = .springTransform(a)
        default:
            break
        }
    }

    var finalValue: AnimationValue {
        switch self {
        case .basic(let a): return .scalar(a.toValue)
        case .scroll(let a): return .scalar(a.value(atElapsed: a.track.duration))
        case .spring(let a): return .scalar(a.toValue)
        case .basicFrame(let a): return .frame(a.toValue)
        case .springFrame(let a): return .frame(a.toValue)
        case .basicTransform(let a): return .transform(a.toValue)
        case .springTransform(let a): return .transform(a.toValue)
        }
    }

    var initialValue: AnimationValue {
        switch self {
        case .basic(let a): return .scalar(a.fromValue)
        case .scroll(let a): return .scalar(a.value(atElapsed: 0))
        case .spring(let a): return .scalar(a.fromValue)
        case .basicFrame(let a): return .frame(a.fromValue)
        case .springFrame(let a): return .frame(a.fromValue)
        case .basicTransform(let a): return .transform(a.fromValue)
        case .springTransform(let a): return .transform(a.fromValue)
        }
    }
}

// MARK: - Records + events

/// One in-flight animation bound to a layer slot. Mirrors
/// `animation.AnimationRecord`.
package struct AnimationRecord: Equatable, Sendable {
    package var id: AnimationID
    package var layerId: UInt64
    package var keyPath: RenderAnimationKeyPath
    package var slotKey: AnimationSlotKey
    package var completionToken: CompletionToken
    package var transactionId: UInt64
    /// Whether the animation begins at the first presentation time that
    /// evaluates it, as every committed animation does.
    package var beginTimePending: Bool
    package var animation: Animation
    /// The running animation this one replaced on its slot, until this one's
    /// begin time resolves: it then starts from that animation's presented
    /// value and velocity at its begin time, so interrupted motion stays
    /// continuous.
    package internal(set) var interrupted: Animation?
    /// Whether `interrupted` had not begun either, so it begins with this one.
    var interruptedBeginPending = false

    package init(
        id: AnimationID, layerId: UInt64, animation: Animation,
        completionToken: CompletionToken = .none, transactionId: UInt64 = 0,
        slotKey: AnimationSlotKey? = nil,
        beginTimePending: Bool = false
    ) {
        let keyPath = animation.keyPath
        self.id = id
        self.layerId = layerId
        self.keyPath = keyPath
        self.slotKey = slotKey ?? keyPath
        self.completionToken = completionToken
        self.transactionId = transactionId
        self.beginTimePending = beginTimePending
        self.animation = animation
    }
}

/// Why an animation stopped. Mirrors `animation.AnimationStopReason`.
package enum AnimationStopReason: Equatable, Sendable {
    case completed
    case replaced
    case removed
    case layerRemoved
    case targetMissing
    case cancelledBeforeStart
}

/// Lifecycle event emitted by the engine for transaction-completion matching.
/// Mirrors `animation.AnimationEvent`.
package enum AnimationEvent: Equatable, Sendable {
    case started(
        animationId: AnimationID, layerId: UInt64, keyPath: RenderAnimationKeyPath,
        completionToken: CompletionToken, transactionId: UInt64)
    case stopped(
        animationId: AnimationID, layerId: UInt64, keyPath: RenderAnimationKeyPath,
        completionToken: CompletionToken, transactionId: UInt64,
        finished: Bool, reason: AnimationStopReason)
}

/// Renderer-side request to remove one property animation.
package struct AnimationRemoval: Equatable, Sendable {
    package var layerId: UInt64
    package var keyPath: RenderAnimationKeyPath

    package init(layerId: UInt64, keyPath: RenderAnimationKeyPath) {
        self.layerId = layerId
        self.keyPath = keyPath
    }
}

package enum PresentationCompletionOutcome: Equatable, Sendable {
    case completed
    case cancelled
    case superseded
    case failed
}

package struct PresentationCompletionEvent: Equatable, Sendable {
    package var token: UInt64
    package var outcome: PresentationCompletionOutcome

    package init(token: UInt64, outcome: PresentationCompletionOutcome) {
        self.token = token
        self.outcome = outcome
    }
}

// MARK: - Per-layer mutation (write / commit / clear / rebuild)

extension Layer {
    /// Add a record, replacing any on its slot: the new record continues
    /// from the replaced one's presented value and velocity at its begin
    /// time. Returns whether it replaced one. Mirrors `addAnimationToLayer`.
    @discardableResult
    mutating func addAnimation(_ record: AnimationRecord, events: inout [AnimationEvent]) -> Bool {
        for i in animations.indices where animations[i].slotKey == record.slotKey {
            var next = record
            next.interrupted = animations[i].animation
            next.interruptedBeginPending = animations[i].beginTimePending
            if !next.beginTimePending { next.resolveBegin(at: next.animation.beginTime) }
            events.append(
                .stopped(
                    animationId: animations[i].id, layerId: animations[i].layerId,
                    keyPath: animations[i].keyPath, completionToken: animations[i].completionToken,
                    transactionId: animations[i].transactionId, finished: false, reason: .replaced))
            animations[i] = next
            events.append(
                .started(
                    animationId: next.id, layerId: next.layerId, keyPath: next.keyPath,
                    completionToken: next.completionToken, transactionId: next.transactionId))
            return true
        }
        animations.append(record)
        events.append(
            .started(
                animationId: record.id, layerId: record.layerId, keyPath: record.keyPath,
                completionToken: record.completionToken, transactionId: record.transactionId))
        return false
    }

    mutating func removeAnimation(
        for keyPath: RenderAnimationKeyPath,
        reason: AnimationStopReason = .removed,
        events: inout [AnimationEvent]
    ) {
        var removedTransform = false
        var index = animations.count
        while index > 0 {
            index -= 1
            guard animations[index].slotKey == keyPath else { continue }
            let record = animations.remove(at: index)
            removedTransform = removedTransform || record.keyPath.isTransformComponent
            events.append(
                .stopped(
                    animationId: record.id,
                    layerId: record.layerId,
                    keyPath: record.keyPath,
                    completionToken: record.completionToken,
                    transactionId: record.transactionId,
                    finished: false,
                    reason: reason
                ))
        }
        if removedTransform {
            rebuildTransformOverride(
                componentValues: animations.reduce(into: [:]) { values, record in
                    values[record.keyPath] = record.animation.initialValue.scalarOrZero
                })
        } else {
            clearOverrideField(keyPath)
        }
    }

    /// Seed the layer's override to the record's initial value (so a sample
    /// before the first evaluation already shows the animation's start).
    /// Mirrors `seedAnimationStartValueOnLayer`.
    mutating func seedAnimationStartValue(_ record: AnimationRecord) {
        if record.keyPath.isTransformComponent {
            rebuildTransformOverride(
                componentValues: animations.reduce(into: [:]) { values, record in
                    values[record.keyPath] = record.animation.initialValue.scalarOrZero
                })
        } else {
            writeAnimatedField(record.keyPath, record.animation.initialValue)
        }
    }

    /// Evaluate every record on this layer at presentation time `time`,
    /// applying values, committing those that finished, and firing their
    /// completion events. Evaluation depends only on `time`, so surfaces
    /// presenting at different times evaluate the same layer at their own.
    /// Returns true when any record is still active.
    mutating func evaluateAnimations(at time: Double, events: inout [AnimationEvent]) -> Bool {
        if animations.isEmpty { return false }

        var anyActive = false
        var transformTouched = false
        var componentValues: [RenderAnimationKeyPath: Float] = [:]
        var i = 0
        while i < animations.count {
            if animations[i].beginTimePending {
                animations[i].resolveBegin(at: time)
            }
            let result = animations[i].animation.evaluate(at: time)
            let keyPath = animations[i].keyPath
            let isTransform = keyPath.isTransformComponent
            if result.done {
                let record = animations[i]
                commitModelField(keyPath, record.animation.finalValue)
                if isTransform {
                    transformTouched = true
                } else {
                    clearOverrideField(keyPath)
                }
                animations.swapAt(i, animations.count - 1)
                animations.removeLast()
                events.append(
                    .stopped(
                        animationId: record.id, layerId: record.layerId, keyPath: record.keyPath,
                        completionToken: record.completionToken,
                        transactionId: record.transactionId,
                        finished: true, reason: .completed))
            } else {
                if isTransform {
                    transformTouched = true
                    componentValues[keyPath] = result.value.scalarOrZero
                } else {
                    writeAnimatedField(keyPath, result.value)
                }
                anyActive = true
                i += 1
            }
        }
        if transformTouched { rebuildTransformOverride(componentValues: componentValues) }
        return anyActive
    }

    /// Write an active animation's value into the presentation override.
    /// Mirrors `writeAnimatedField`.
    private mutating func writeAnimatedField(
        _ keyPath: RenderAnimationKeyPath, _ value: AnimationValue
    ) {
        switch keyPath {
        case .positionX:
            var ov = presentation.override_ ?? PresentationOverride()
            let y = axis(ov.position?.y, model.properties.position.y, animated: .positionY)
            ov.position = Point2D(x: value.scalarOrZero, y: y)
            presentation.override_ = ov
        case .positionY:
            var ov = presentation.override_ ?? PresentationOverride()
            let x = axis(ov.position?.x, model.properties.position.x, animated: .positionX)
            ov.position = Point2D(x: x, y: value.scalarOrZero)
            presentation.override_ = ov
        case .anchorPointX:
            var ov = presentation.override_ ?? PresentationOverride()
            let y = axis(ov.anchorPoint?.y, model.properties.anchorPoint.y, animated: .anchorPointY)
            ov.anchorPoint = Point2D(x: value.scalarOrZero, y: y)
            presentation.override_ = ov
        case .anchorPointY:
            var ov = presentation.override_ ?? PresentationOverride()
            let x = axis(ov.anchorPoint?.x, model.properties.anchorPoint.x, animated: .anchorPointX)
            ov.anchorPoint = Point2D(x: x, y: value.scalarOrZero)
            presentation.override_ = ov
        case .opacity:
            var ov = presentation.override_ ?? PresentationOverride()
            ov.opacity = value.scalarOrZero
            presentation.override_ = ov
        case .transform:
            guard case .transform(let transform) = value else { break }
            var ov = presentation.override_ ?? PresentationOverride()
            ov.transform = transform
            presentation.override_ = ov
        case .boundsWidth:
            var ov = presentation.override_ ?? PresentationOverride()
            let h = axis(ov.bounds?.h, model.properties.bounds.h, animated: .boundsHeight)
            ov.bounds = Bounds(w: value.scalarOrZero, h: h)
            presentation.override_ = ov
        case .boundsHeight:
            var ov = presentation.override_ ?? PresentationOverride()
            let w = axis(ov.bounds?.w, model.properties.bounds.w, animated: .boundsWidth)
            ov.bounds = Bounds(w: w, h: value.scalarOrZero)
            presentation.override_ = ov
        case .scrollOffsetX:
            var ov = presentation.override_ ?? PresentationOverride()
            let y = axis(
                ov.scrollOffset?.y, model.properties.scrollOffset.y, animated: .scrollOffsetY)
            ov.scrollOffset = Point2D(x: value.scalarOrZero, y: y)
            presentation.override_ = ov
        case .scrollOffsetY:
            var ov = presentation.override_ ?? PresentationOverride()
            let x = axis(
                ov.scrollOffset?.x, model.properties.scrollOffset.x, animated: .scrollOffsetX)
            ov.scrollOffset = Point2D(x: x, y: value.scalarOrZero)
            presentation.override_ = ov
        case .frame:
            if case .frame(let f) = value {
                var ov = presentation.override_ ?? PresentationOverride()
                ov.position = Point2D(x: f.left, y: f.top)
                ov.bounds = Bounds(w: f.right - f.left, h: f.bottom - f.top)
                presentation.override_ = ov
            }
        case .cornerRadius:
            var ov = presentation.override_ ?? PresentationOverride()
            ov.cornerRadiusUniform = value.scalarOrZero
            presentation.override_ = ov
        case .transformScaleX, .transformScaleY, .transformScaleZ,
            .transformRotationX, .transformRotationY, .transformRotationZ,
            .transformTranslationX, .transformTranslationY, .transformTranslationZ:
            break  // handled by rebuildTransformOverride
        }
    }

    /// Commit an animation's final value to the model on completion. Mirrors
    /// `commitModelField`.
    private mutating func commitModelField(
        _ keyPath: RenderAnimationKeyPath, _ value: AnimationValue
    ) {
        switch keyPath {
        case .positionX: model.properties.position.x = value.scalarOrZero
        case .positionY: model.properties.position.y = value.scalarOrZero
        case .anchorPointX: model.properties.anchorPoint.x = value.scalarOrZero
        case .anchorPointY: model.properties.anchorPoint.y = value.scalarOrZero
        case .opacity: model.properties.opacity = value.scalarOrZero
        case .transform:
            if case .transform(let transform) = value {
                model.properties.transform = transform
            }
        case .boundsWidth: model.properties.bounds.w = value.scalarOrZero
        case .boundsHeight: model.properties.bounds.h = value.scalarOrZero
        case .scrollOffsetX: model.properties.scrollOffset.x = value.scalarOrZero
        case .scrollOffsetY: model.properties.scrollOffset.y = value.scalarOrZero
        case .frame:
            if case .frame(let f) = value {
                model.properties.position = Point2D(x: f.left, y: f.top)
                let newBounds = Bounds(w: f.right - f.left, h: f.bottom - f.top)
                model.properties.bounds = newBounds
                if var clip = model.properties.clip {
                    clip.rect.2 = newBounds.w
                    clip.rect.3 = newBounds.h
                    model.properties.clip = clip
                }
            }
        case .cornerRadius:
            // Commit the final radius uniformly to all four corners. Any prior
            // per-corner asymmetry is lost — the animation is scalar-uniform.
            let r = value.scalarOrZero
            var vs = model.visualStyle ?? VisualStyle(cornerRadii: (r, r, r, r))
            vs.cornerRadii = (r, r, r, r)
            model.visualStyle = vs
        case .transformScaleX, .transformScaleY, .transformScaleZ,
            .transformRotationX, .transformRotationY, .transformRotationZ,
            .transformTranslationX, .transformTranslationY, .transformTranslationZ:
            break
        }
    }

    /// The presented value of one axis of a two-axis field: its override
    /// while an animation drives it, else the model.
    private func axis(_ presented: Float?, _ model: Float, animated keyPath: RenderAnimationKeyPath)
        -> Float
    {
        animates(keyPath, besides: nil) ? (presented ?? model) : model
    }

    /// Whether an active animation other than one on `excluded` drives
    /// `keyPath`, directly or through a frame animation.
    private func animates(
        _ keyPath: RenderAnimationKeyPath, besides excluded: RenderAnimationKeyPath?
    ) -> Bool {
        animations.contains { record in
            guard record.keyPath != excluded else { return false }
            switch record.keyPath {
            case keyPath: return true
            case .frame:
                switch keyPath {
                case .positionX, .positionY, .boundsWidth, .boundsHeight: return true
                default: return false
                }
            default: return false
            }
        }
    }

    /// Clear one override field on completion, collapsing the override to nil
    /// when fully empty. Mirrors `clearOverrideField`.
    private mutating func clearOverrideField(_ keyPath: RenderAnimationKeyPath) {
        guard var ov = presentation.override_ else { return }
        // A two-axis field keeps the axis another animation still drives and
        // returns the cleared axis to the model.
        let p = model.properties
        func point(
            _ value: Point2D?, _ model: Point2D, _ x: RenderAnimationKeyPath,
            _ y: RenderAnimationKeyPath
        ) -> Point2D? {
            let keepX = animates(x, besides: keyPath)
            let keepY = animates(y, besides: keyPath)
            guard let value, keepX || keepY else { return nil }
            return Point2D(x: keepX ? value.x : model.x, y: keepY ? value.y : model.y)
        }
        func bounds(_ value: Bounds?) -> Bounds? {
            let keepW = animates(.boundsWidth, besides: keyPath)
            let keepH = animates(.boundsHeight, besides: keyPath)
            guard let value, keepW || keepH else { return nil }
            return Bounds(w: keepW ? value.w : p.bounds.w, h: keepH ? value.h : p.bounds.h)
        }
        switch keyPath {
        case .positionX, .positionY:
            ov.position = point(ov.position, p.position, .positionX, .positionY)
        case .anchorPointX, .anchorPointY:
            ov.anchorPoint = point(ov.anchorPoint, p.anchorPoint, .anchorPointX, .anchorPointY)
        case .opacity: ov.opacity = nil
        case .transform: ov.transform = nil
        case .boundsWidth, .boundsHeight: ov.bounds = bounds(ov.bounds)
        case .scrollOffsetX, .scrollOffsetY:
            ov.scrollOffset = point(
                ov.scrollOffset, p.scrollOffset, .scrollOffsetX, .scrollOffsetY)
        case .frame:
            ov.position = point(ov.position, p.position, .positionX, .positionY)
            ov.bounds = bounds(ov.bounds)
        case .cornerRadius: ov.cornerRadiusUniform = nil
        case .transformScaleX, .transformScaleY, .transformScaleZ,
            .transformRotationX, .transformRotationY, .transformRotationZ,
            .transformTranslationX, .transformTranslationY, .transformTranslationZ:
            break
        }
        presentation.override_ = ov.isEmpty ? nil : ov
    }

    /// Rebuild the combined transform override from the transform-component
    /// values of this layer's active animations. Mirrors
    /// `rebuildTransformOverride`.
    private mutating func rebuildTransformOverride(
        componentValues: [RenderAnimationKeyPath: Float]
    ) {
        var tx: Float = 0
        var ty: Float = 0
        var tz: Float = 0
        var sx: Float = 1
        var sy: Float = 1
        var sz: Float = 1
        var rx: Float = 0
        var ry: Float = 0
        var rz: Float = 0
        var hasTransform = false

        for (keyPath, value) in componentValues {
            switch keyPath {
            case .transformScaleX:
                sx = value
                hasTransform = true
            case .transformScaleY:
                sy = value
                hasTransform = true
            case .transformScaleZ:
                sz = value
                hasTransform = true
            case .transformRotationX:
                rx = value
                hasTransform = true
            case .transformRotationY:
                ry = value
                hasTransform = true
            case .transformRotationZ:
                rz = value
                hasTransform = true
            case .transformTranslationX:
                tx = value
                hasTransform = true
            case .transformTranslationY:
                ty = value
                hasTransform = true
            case .transformTranslationZ:
                tz = value
                hasTransform = true
            default: break
            }
        }

        var ov = presentation.override_ ?? PresentationOverride()
        ov.componentTransform =
            hasTransform
            ? M44.translate(tx, ty, tz)
                .concat(M44.rotateX(rx))
                .concat(M44.rotateY(ry))
                .concat(M44.rotateZ(rz))
                .concat(M44.scale(sx, sy, sz))
            : nil
        presentation.override_ = ov.isEmpty ? nil : ov
    }
}

extension AnimationRecord {
    /// Begin at `time`, continuing from the animation this one interrupted.
    mutating func resolveBegin(at time: Double) {
        animation.setBeginTime(time)
        beginTimePending = false
        guard var replaced = interrupted else { return }
        if interruptedBeginPending { replaced.setBeginTime(time) }
        let presented = replaced.evaluate(at: time).value
        animation.continueFrom(value: presented, velocity: replaced.velocity(at: time))
        interrupted = nil
        interruptedBeginPending = false
    }
}
