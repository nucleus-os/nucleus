package import Layers
internal import TimeConversion
#if canImport(Tracy)
internal import Tracy
#endif

public import NucleusGeometry
public import NucleusAnimation

/// A view property the compositor can interpolate without invoking main-actor
/// setters on every frame.
public enum AnimatableProperty: Sendable, Equatable {
    case opacity
    case cornerRadius
    case positionX
    case positionY
    case boundsWidth
    case boundsHeight
    case scrollOffsetX
    case scrollOffsetY

    package var keyPath: Layers.LayerAnimationKeyPath {
        switch self {
        case .opacity: .opacity
        case .cornerRadius: .cornerRadius
        case .positionX: .positionX
        case .positionY: .positionY
        case .boundsWidth: .boundsW
        case .boundsHeight: .boundsH
        case .scrollOffsetX: .scrollOffsetX
        case .scrollOffsetY: .scrollOffsetY
        }
    }
}

/// The timing the UI and the renderer share for one motion.
struct PresentedMotion: Equatable {
    var id: UInt64
    var beginNanoseconds: UInt64
    var durationNanoseconds: UInt64
    var curve: NucleusAnimation.AnimationCurve
    /// The part of the way the renderer may go by itself.
    var limit: Double
}

package enum ViewAnimationOperation: Sendable, Equatable {
    case add(Animation)
    case remove(Layers.LayerAnimationKeyPath)
}

package struct ViewAnimationRequest: Sendable, Equatable {
    package var generation: UInt64
    package var operation: ViewAnimationOperation
}

/// How an animation moves between its endpoints.
public struct AnimationTiming: Sendable, Equatable {
    public var duration: Double
    public var curve: NucleusAnimation.AnimationCurve

    public init(
        duration: Double,
        curve: NucleusAnimation.AnimationCurve = .bezier(.default)
    ) {
        precondition(
            duration.isFinite && duration >= 0,
            "animation duration must be finite and nonnegative"
        )
        self.duration = duration
        self.curve = curve
    }

    public static let fast = AnimationTiming(duration: 0.10)
    public static let standard = AnimationTiming(duration: 0.20)
    public static let slow = AnimationTiming(duration: 0.40)

    public static func spring(
        duration: Double = 0.4,
        _ curve: SpringCurve = .snappy
    ) -> AnimationTiming {
        AnimationTiming(duration: duration, curve: .spring(curve))
    }
}

/// Exactly one terminal result for an accepted or skipped animation request.
public enum AnimationOutcome: Sendable, Equatable {
    case completed
    case cancelled
    case superseded
    case skippedReducedMotion
    case failed
}

/// Main-actor animation ownership token.
///
/// The handle stays pending until the renderer acknowledges a frame containing
/// the animation's terminal state. Calling `cancel()` authors a removal request;
/// it does not invent a producer-side deadline.
@MainActor
public final class AnimationHandle: ~Sendable {
    public let id: UInt64
    public private(set) var outcome: AnimationOutcome?
    public var isFinished: Bool { outcome != nil }

    package private(set) var isPublished = false
    package private(set) var presentationToken: PresentationCompletionToken?
    #if canImport(Tracy)
    private let startedAt = ContinuousClock.now
    #endif
    private var cancellation: (@MainActor () -> Void)?
    private var completionCallbacks: [@MainActor (AnimationOutcome) -> Void] = []

    package init(id: UInt64) {
        self.id = id
    }

    package func install(
        token: PresentationCompletionToken,
        cancellation: @escaping @MainActor () -> Void
    ) {
        precondition(presentationToken == nil, "animation handle installed twice")
        presentationToken = token
        self.cancellation = cancellation
    }

    package func installLocalCancellation(
        _ cancellation: @escaping @MainActor () -> Void
    ) {
        precondition(self.cancellation == nil, "animation handle installed twice")
        self.cancellation = cancellation
    }

    public func cancel() {
        guard outcome == nil else { return }
        cancellation?()
    }

    @discardableResult
    public func onCompletion(
        _ callback: @escaping @MainActor (AnimationOutcome) -> Void
    ) -> Self {
        if let outcome {
            callback(outcome)
        } else {
            completionCallbacks.append(callback)
        }
        return self
    }

    package func markPublished() {
        isPublished = true
    }

    package func resolve(_ outcome: AnimationOutcome) {
        guard self.outcome == nil else { return }
        self.outcome = outcome
        #if canImport(Tracy)
        let nanoseconds = saturatingNanoseconds(startedAt.duration(to: ContinuousClock.now))
        Trace.plot(
            "swift.nucleus.animation.completion_latency_ns",
            nanoseconds)
        #endif
        cancellation = nil
        let callbacks = completionCallbacks
        completionCallbacks.removeAll(keepingCapacity: false)
        for callback in callbacks {
            callback(outcome)
        }
    }
}

/// What should happen to a view after a fade-out reaches its terminal frame.
public enum FadeOutDisposition: Sendable, Equatable {
    case none
    case hide
    case removeFromSuperview
}

extension View {
    /// Animate a scalar presentation-safe property.
    ///
    /// The final model value is assigned eagerly. The renderer temporarily
    /// overrides presentation from `from` to `to`, then acknowledges the
    /// handle after that terminal state is presented.
    @discardableResult
    public func animate(
        _ property: AnimatableProperty,
        from: Double,
        to: Double,
        timing: AnimationTiming = .standard,
        id requestedID: UInt64 = 0,
        completion: (@MainActor (AnimationOutcome) -> Void)? = nil
    ) -> AnimationHandle {
        precondition(
            from.isFinite && to.isFinite,
            "animation endpoints must be finite"
        )
        validate(timing)
        let keyPath = property.keyPath
        let animationID =
            requestedID == 0
            ? uiContext.allocateAnimationID()
            : requestedID
        let handle = makeAnimationHandle(
            id: animationID,
            keyPath: keyPath,
            completion: completion
        )

        uiContext.withActionPolicy(.none) {
            assignModelValue(to, for: property)
        }

        let duration = uiContext.effectiveAnimationDuration(timing.duration)
        guard duration > 0 else {
            completeWithoutPresentation(
                handle,
                result: .skippedReducedMotion
            )
            return handle
        }

        let animation = Animation.scalar(
            keyPath: keyPath,
            from: from,
            to: to,
            duration: duration,
            curve: timing.curve,
            id: animationID,
            completionToken: handle.presentationToken?.rawValue ?? 0
        )
        let generation = recordMutation(.animation)
        activeAnimations.requests[keyPath] = ViewAnimationRequest(
            generation: generation,
            operation: .add(animation)
        )
        return handle
    }

    /// Animate the view's complete 4×4 transform as one typed compositor slot.
    @discardableResult
    public func animateTransform(
        from: Transform,
        to: Transform,
        timing: AnimationTiming = .standard,
        id requestedID: UInt64 = 0,
        completion: (@MainActor (AnimationOutcome) -> Void)? = nil
    ) -> AnimationHandle {
        precondition(
            from.isFinite && to.isFinite,
            "transform animation endpoints must be finite"
        )
        validate(timing)
        let animationID =
            requestedID == 0
            ? uiContext.allocateAnimationID()
            : requestedID
        let handle = makeAnimationHandle(
            id: animationID,
            keyPath: .transform,
            completion: completion
        )

        uiContext.withActionPolicy(.none) {
            transform = to
        }

        let duration = uiContext.effectiveAnimationDuration(timing.duration)
        guard duration > 0 else {
            completeWithoutPresentation(
                handle,
                result: .skippedReducedMotion
            )
            return handle
        }

        let animation = Animation.transform(
            from: from,
            to: to,
            duration: duration,
            curve: timing.curve,
            id: animationID,
            completionToken: handle.presentationToken?.rawValue ?? 0
        )
        let generation = recordMutation(.animation)
        activeAnimations.requests[.transform] = ViewAnimationRequest(
            generation: generation,
            operation: .add(animation)
        )
        return handle
    }

    /// Let the renderer move `property` between the UI's frames, on the clock
    /// and curve the UI itself follows. The model keeps what the UI sets.
    func presentMotion(
        _ property: AnimatableProperty, from: Double, to: Double, along motion: PresentedMotion
    ) {
        var animation = Animation.scalar(
            keyPath: property.keyPath, from: from, to: to,
            duration: Double(motion.durationNanoseconds) / 1_000_000_000,
            curve: motion.curve, id: motion.id)
        animation.beginNanoseconds = motion.beginNanoseconds
        animation.limit = motion.limit
        activeAnimations.requests[property.keyPath] = ViewAnimationRequest(
            generation: recordMutation(.animation), operation: .add(animation))
    }

    /// Show the model's own value of `property` again.
    func endMotion(_ property: AnimatableProperty) {
        activeAnimations.requests[property.keyPath] = ViewAnimationRequest(
            generation: recordMutation(.animation), operation: .remove(property.keyPath))
    }

    /// Stop the current animation for `property`. A published animation
    /// completes as cancelled only after the renderer presents its removal.
    public func removeAnimation(for property: AnimatableProperty) {
        removeAnimation(forKeyPath: property.keyPath)
    }

    public func removeTransformAnimation() {
        removeAnimation(forKeyPath: .transform)
    }

    /// Fade in from transparent to an explicit target. If no target is passed,
    /// the last nonzero opacity remembered by `fadeOut` is restored.
    @discardableResult
    public func fadeIn(
        to targetOpacity: Double? = nil,
        timing: AnimationTiming = .standard,
        completion: (@MainActor (AnimationOutcome) -> Void)? = nil
    ) -> AnimationHandle {
        let target = min(
            max(
                0,
                targetOpacity ?? storedFadeTargetOpacity ?? (alphaValue > 0 ? alphaValue : 1)
            ), 1)
        storedFadeTargetOpacity = target
        isHidden = false
        return animate(
            .opacity,
            from: 0,
            to: target,
            timing: timing,
            completion: completion
        )
    }

    /// Fade to transparent and optionally hide or remove the view only after
    /// the terminal frame is acknowledged.
    @discardableResult
    public func fadeOut(
        timing: AnimationTiming = .standard,
        disposition: FadeOutDisposition = .none,
        completion: (@MainActor (AnimationOutcome) -> Void)? = nil
    ) -> AnimationHandle {
        let start = alphaValue
        if start > 0 {
            storedFadeTargetOpacity = start
        }
        return animate(
            .opacity,
            from: start,
            to: 0,
            timing: timing
        ) { [weak self] outcome in
            guard let self else { return }
            if outcome == .completed || outcome == .skippedReducedMotion {
                switch disposition {
                case .none:
                    break
                case .hide:
                    isHidden = true
                case .removeFromSuperview:
                    removeFromSuperview()
                }
            }
            completion?(outcome)
        }
    }

    package func markAnimationRequestsPublished(through generation: UInt64) {
        guard let animations else { return }
        for request in animations.requests.values
        where request.generation <= generation {
            guard case .add(let animation) = request.operation else { continue }
            animations.handles[animation.id]?.markPublished()
        }
        // The sink may have completed a handle synchronously and its
        // callback may already have authored the next request.
        animations.requests = animations.requests.filter { $0.value.generation > generation }
        if animations.handles.isEmpty && animations.requests.isEmpty { self.animations = nil }
    }

    package func cancelOwnedAnimationHandles() {
        guard let handles = animations?.handles.values else { return }
        animations = nil
        for handle in handles where !handle.isFinished {
            if let token = handle.presentationToken {
                uiContext.runtimeHost.presentationCompletions.resolve(
                    token,
                    result: .cancelled
                )
            } else {
                handle.resolve(.cancelled)
            }
        }
    }

    private func makeAnimationHandle(
        id: UInt64,
        keyPath: Layers.LayerAnimationKeyPath,
        completion: (@MainActor (AnimationOutcome) -> Void)?
    ) -> AnimationHandle {
        precondition(id != 0, "animation id zero is reserved")
        precondition(
            animations?.handles[id] == nil,
            "animation id \(id) is already active on this view"
        )

        if let currentID = animations?.current[keyPath],
            let current = animations?.handles[currentID],
            !current.isPublished
        {
            completeWithoutPresentation(current, result: .superseded)
        }

        let handle = AnimationHandle(id: id)
        if let completion {
            handle.onCompletion(completion)
        }
        let token = uiContext.runtimeHost.presentationCompletions.register {
            [weak self, weak handle] result in
            let outcome = AnimationOutcome(result)
            handle?.resolve(outcome)
            self?.animationHandleDidComplete(id: id, keyPath: keyPath)
        }
        handle.install(token: token) { [weak self, weak handle] in
            guard let self, let handle else { return }
            cancel(handle, keyPath: keyPath)
        }
        activeAnimations.handles[id] = handle
        activeAnimations.current[keyPath] = id
        return handle
    }

    private func cancel(
        _ handle: AnimationHandle,
        keyPath: Layers.LayerAnimationKeyPath
    ) {
        guard !handle.isFinished else { return }
        guard animations?.current[keyPath] == handle.id else {
            return
        }

        let generation = recordMutation(.animation)
        activeAnimations.requests[keyPath] = ViewAnimationRequest(
            generation: generation,
            operation: .remove(keyPath)
        )
        if !handle.isPublished {
            completeWithoutPresentation(handle, result: .cancelled)
        }
    }

    private func removeAnimation(
        forKeyPath keyPath: Layers.LayerAnimationKeyPath
    ) {
        let generation = recordMutation(.animation)
        activeAnimations.requests[keyPath] = ViewAnimationRequest(
            generation: generation,
            operation: .remove(keyPath)
        )
        guard let id = animations?.current[keyPath],
            let handle = animations?.handles[id],
            !handle.isPublished
        else {
            return
        }
        completeWithoutPresentation(handle, result: .cancelled)
    }

    private func completeWithoutPresentation(
        _ handle: AnimationHandle,
        result: PresentationCompletionResult
    ) {
        guard let token = handle.presentationToken else {
            handle.resolve(AnimationOutcome(result))
            return
        }
        uiContext.runtimeHost.presentationCompletions.resolve(
            token,
            result: result)
    }

    private func animationHandleDidComplete(
        id: UInt64,
        keyPath: Layers.LayerAnimationKeyPath
    ) {
        guard let animations else { return }
        animations.handles[id] = nil
        if animations.current[keyPath] == id {
            animations.current[keyPath] = nil
        }
        if animations.handles.isEmpty && animations.requests.isEmpty { self.animations = nil }
    }

    private func assignModelValue(
        _ value: Double,
        for property: AnimatableProperty
    ) {
        switch property {
        case .opacity:
            alphaValue = value
        case .cornerRadius:
            cornerRadius = CornerRadius(value)
        case .positionX:
            frame = Rect(
                x: value,
                y: frame.origin.y,
                width: frame.size.width,
                height: frame.size.height
            )
        case .positionY:
            frame = Rect(
                x: frame.origin.x,
                y: value,
                width: frame.size.width,
                height: frame.size.height
            )
        case .boundsWidth:
            frame = Rect(
                x: frame.origin.x,
                y: frame.origin.y,
                width: max(0, value),
                height: frame.size.height
            )
        case .boundsHeight:
            frame = Rect(
                x: frame.origin.x,
                y: frame.origin.y,
                width: frame.size.width,
                height: max(0, value)
            )
        case .scrollOffsetX:
            boundsOrigin = Point(x: value, y: boundsOrigin.y)
        case .scrollOffsetY:
            boundsOrigin = Point(x: boundsOrigin.x, y: value)
        }
    }

    private func validate(_ timing: AnimationTiming) {
        precondition(
            timing.duration.isFinite && timing.duration >= 0,
            "animation duration must be finite and nonnegative"
        )
        switch timing.curve {
        case .linear:
            break
        case .bezier(let p1x, let p1y, let p2x, let p2y):
            precondition(
                p1x.isFinite && p1y.isFinite && p2x.isFinite && p2y.isFinite,
                "animation Bézier control points must be finite"
            )
        case .spring(let stiffness, let damping, let mass, let initialVelocity):
            precondition(
                mass.isFinite && mass > 0
                    && stiffness.isFinite && stiffness > 0
                    && damping.isFinite && damping >= 0
                    && initialVelocity.isFinite,
                "animation spring parameters are invalid"
            )
        }
    }
}

extension AnimationOutcome {
    fileprivate init(_ result: PresentationCompletionResult) {
        switch result {
        case .completed:
            self = .completed
        case .cancelled:
            self = .cancelled
        case .superseded:
            self = .superseded
        case .skippedReducedMotion:
            self = .skippedReducedMotion
        case .failed:
            self = .failed
        }
    }
}
