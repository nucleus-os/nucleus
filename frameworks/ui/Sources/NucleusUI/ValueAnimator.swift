internal import TimeConversion
package import NucleusAnimation

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#elseif arch(wasm32)
import WasmLibc
#elseif os(Windows)
import CRT
#endif

/// Semantic identity for one animated value owned by an object.
public struct AnimationPropertyKey: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        precondition(!rawValue.isEmpty, "animation property key cannot be empty")
        self.rawValue = rawValue
    }
}

public enum AnimationRepeatBehavior: Sendable, Equatable {
    case once
    case count(Int)
    case forever
}

/// Whether a value follows accessibility motion speed or actual elapsed time.
public enum AnimationTimeMode: Sendable, Equatable {
    case motionScaled
    case realElapsed
}

public struct ValueAnimationOptions: Sendable, Equatable {
    public var timing: AnimationTiming
    public var repeatBehavior: AnimationRepeatBehavior
    public var autoreverses: Bool
    public var timeMode: AnimationTimeMode

    public init(
        timing: AnimationTiming = .standard,
        repeatBehavior: AnimationRepeatBehavior = .once,
        autoreverses: Bool = false,
        timeMode: AnimationTimeMode = .motionScaled
    ) {
        if case .count(let count) = repeatBehavior {
            precondition(count > 0, "animation repeat count must be positive")
        }
        self.timing = timing
        self.repeatBehavior = repeatBehavior
        self.autoreverses = autoreverses
        self.timeMode = timeMode
    }
}

package struct ValueAnimationSlot: Hashable {
    package var owner: ObjectIdentifier
    package var property: AnimationPropertyKey
}

@MainActor
package final class ValueAnimationRecord: ~Sendable {
    package weak var owner: AnyObject?
    package let slot: ValueAnimationSlot
    package let from: Double
    package let to: Double
    package let durationNanoseconds: UInt64
    package let timingCurve: AnimationCurve
    package let repeatBehavior: AnimationRepeatBehavior
    package let autoreverses: Bool
    package let timeMode: AnimationTimeMode
    package let handle: AnimationHandle
    package let update: @MainActor (Double) -> Void
    package var startNanoseconds: UInt64?

    package init(
        owner: AnyObject,
        slot: ValueAnimationSlot,
        from: Double,
        to: Double,
        durationNanoseconds: UInt64,
        timingCurve: AnimationCurve,
        repeatBehavior: AnimationRepeatBehavior,
        autoreverses: Bool,
        timeMode: AnimationTimeMode,
        handle: AnimationHandle,
        update: @escaping @MainActor (Double) -> Void
    ) {
        self.owner = owner
        self.slot = slot
        self.from = from
        self.to = to
        self.durationNanoseconds = durationNanoseconds
        self.timingCurve = timingCurve
        self.repeatBehavior = repeatBehavior
        self.autoreverses = autoreverses
        self.timeMode = timeMode
        self.handle = handle
        self.update = update
    }
}

extension UIContext {
    /// Install the host's frame request. The context asks for a frame once,
    /// however many times work arrives before it: a value animation, a
    /// per-frame view callback (`View.requestFrames`), a view's mutation or
    /// invalidation, input held for the frame, or a layer commit waiting for
    /// it. A frame that leaves animation work asks for the next.
    public func setFrameRequestHandler(_ handler: (@MainActor () -> Void)?) {
        installFrameRequestHandler(handler, scene: nil)
    }

    func installFrameRequestHandler(_ handler: (@MainActor () -> Void)?, scene: WindowScene?) {
        frameRequestScene = scene
        frameRequestHandler = handler
        frameRequestPending = false
        if handler != nil, needsAnotherFrame { requestFrame() }
    }

    /// Animate arbitrary scalar semantic state on the main actor.
    ///
    /// `owner` is weakly observed. Once it is destroyed, no subsequent setter
    /// callback is invoked. A second request for the same owner/property
    /// supersedes the first deterministically.
    @discardableResult
    public func animateValue(
        owner: AnyObject,
        property: AnimationPropertyKey,
        from: Double,
        to: Double,
        options: ValueAnimationOptions = ValueAnimationOptions(),
        update: @escaping @MainActor (Double) -> Void,
        completion: (@MainActor (AnimationOutcome) -> Void)? = nil
    ) -> AnimationHandle {
        precondition(
            from.isFinite && to.isFinite,
            "value animation endpoints must be finite"
        )
        validateValueAnimation(options)

        let id = allocateAnimationID()
        let handle = AnimationHandle(id: id)
        if let completion {
            handle.onCompletion(completion)
        }
        let slot = ValueAnimationSlot(
            owner: ObjectIdentifier(owner),
            property: property
        )
        if let replacedID = valueAnimationSlots[slot] {
            finishValueAnimation(id: replacedID, outcome: .superseded)
        }
        handle.installLocalCancellation { [weak self] in
            self?.finishValueAnimation(id: id, outcome: .cancelled)
        }

        let rawDuration = options.timing.duration
        let duration: Double
        switch options.timeMode {
        case .motionScaled:
            duration = effectiveAnimationDuration(rawDuration)
        case .realElapsed:
            duration = rawDuration
        }

        update(from)
        guard duration > 0 else {
            update(to)
            handle.resolve(
                options.timeMode == .motionScaled
                    && environment.reducesMotion
                    ? .skippedReducedMotion
                    : .completed
            )
            return handle
        }

        let durationNanoseconds = saturatingNanoseconds(seconds: duration, roundToNearest: false)
        let record = ValueAnimationRecord(
            owner: owner,
            slot: slot,
            from: from,
            to: to,
            durationNanoseconds: max(1, durationNanoseconds),
            timingCurve: options.timing.curve,
            repeatBehavior: options.repeatBehavior,
            autoreverses: options.autoreverses,
            timeMode: options.timeMode,
            handle: handle,
            update: update
        )
        record.startNanoseconds = valueAnimationLastPresentationNanoseconds
        valueAnimationRecords[id] = record
        valueAnimationSlots[slot] = id
        requestFrame()
        return handle
    }

    public func cancelAnimations(owner: AnyObject) {
        guard !valueAnimationRecords.isEmpty else { return }
        let ownerID = ObjectIdentifier(owner)
        let ids = valueAnimationRecords.compactMap { id, record in
            record.slot.owner == ownerID ? id : nil
        }
        for id in ids {
            finishValueAnimation(id: id, outcome: .cancelled)
        }
    }

    public func cancelAnimation(
        owner: AnyObject,
        property: AnimationPropertyKey
    ) {
        let slot = ValueAnimationSlot(
            owner: ObjectIdentifier(owner),
            property: property
        )
        guard let id = valueAnimationSlots[slot] else { return }
        finishValueAnimation(id: id, outcome: .cancelled)
    }

    /// Run the context's main-actor frame work at `time`: every per-frame view
    /// callback, then every value animation, sampled at the frame's target, then
    /// one step of preparing content that scroll views may show next.
    /// Returns whether animation work remains, in which case the context has
    /// asked for the next frame.
    @discardableResult
    public func advanceFrame(_ time: FrameTime) -> Bool {
        let now = time.targetPresentationNanoseconds
        let wasRunning = isRunningFrame
        isRunningFrame = true
        frameRequestPending = false
        valueAnimationLastPresentationNanoseconds = now
        deliverFrameCallbacks(time)
        let ids = valueAnimationRecords.keys.sorted()
        for id in ids {
            guard let record = valueAnimationRecords[id] else { continue }
            guard record.owner != nil else {
                finishValueAnimation(id: id, outcome: .cancelled)
                continue
            }
            if record.startNanoseconds == nil {
                record.startNanoseconds = now
            }
            guard let start = record.startNanoseconds else { continue }
            let elapsed = now >= start ? now - start : 0
            sample(record, id: id, elapsedNanoseconds: elapsed)
        }
        prepareContent()
        isRunningFrame = wasRunning
        let remainsActive = needsAnotherFrame
        if remainsActive, !isRunningFrame {
            requestFrame()
        }
        return remainsActive
    }

    /// The clock and curve of a value animation that has begun.
    func presentedMotion(of id: UInt64, limit: Double) -> PresentedMotion? {
        guard let record = valueAnimationRecords[id], let begin = record.startNanoseconds else {
            return nil
        }
        return PresentedMotion(
            id: id, beginNanoseconds: begin, durationNanoseconds: record.durationNanoseconds,
            curve: record.timingCurve, limit: limit)
    }

    /// How far along its curve a value animation is at `nanoseconds`; nil
    /// before it begins and at times the UI has already sampled.
    func progress(of id: UInt64, at nanoseconds: UInt64) -> Double? {
        guard let record = valueAnimationRecords[id], let begin = record.startNanoseconds,
            nanoseconds > max(begin, valueAnimationLastPresentationNanoseconds ?? 0)
        else { return nil }
        let elapsed = Double(nanoseconds - begin) / Double(record.durationNanoseconds)
        return sampleTiming(record.timingCurve, progress: min(1, elapsed))
    }

    package func finishValueAnimation(
        id: UInt64,
        outcome: AnimationOutcome
    ) {
        guard let record = valueAnimationRecords.removeValue(forKey: id) else {
            return
        }
        if valueAnimationSlots[record.slot] == id {
            valueAnimationSlots[record.slot] = nil
        }
        record.handle.resolve(outcome)
    }

    package func finishMotionScaledValueAnimationsForReducedMotion() {
        let ids = valueAnimationRecords.keys.sorted()
        for id in ids {
            guard let record = valueAnimationRecords[id],
                record.timeMode == .motionScaled
            else {
                continue
            }
            if record.owner != nil {
                record.update(record.to)
            }
            finishValueAnimation(id: id, outcome: .skippedReducedMotion)
        }
    }

    private func sample(
        _ record: ValueAnimationRecord,
        id: UInt64,
        elapsedNanoseconds: UInt64
    ) {
        let leg = record.durationNanoseconds
        let iterationDuration: (partialValue: UInt64, overflow: Bool) =
            record.autoreverses
            ? leg.multipliedReportingOverflow(by: 2)
            : (partialValue: leg, overflow: false)
        let iterationNs =
            iterationDuration.overflow
            ? UInt64.max
            : iterationDuration.partialValue
        let iterationLimit: UInt64?
        switch record.repeatBehavior {
        case .once:
            iterationLimit = 1
        case .count(let count):
            iterationLimit = UInt64(count)
        case .forever:
            iterationLimit = nil
        }

        if let iterationLimit {
            let total = iterationNs.multipliedReportingOverflow(
                by: iterationLimit
            )
            let totalNs = total.overflow ? UInt64.max : total.partialValue
            if elapsedNanoseconds >= totalNs {
                record.update(record.autoreverses ? record.from : record.to)
                finishValueAnimation(id: id, outcome: .completed)
                return
            }
        }

        let local =
            iterationNs > 0
            ? elapsedNanoseconds % iterationNs
            : 0
        let reverses = record.autoreverses && local >= leg
        let legElapsed = reverses ? local - leg : local
        let progress = min(
            1,
            Double(legElapsed) / Double(record.durationNanoseconds)
        )
        let eased = sampleTiming(record.timingCurve, progress: progress)
        let directed = reverses ? 1 - eased : eased
        let value = record.from + (record.to - record.from) * directed
        guard value.isFinite else {
            finishValueAnimation(id: id, outcome: .failed)
            return
        }
        record.update(value)
    }

    private func sampleTiming(
        _ curve: AnimationCurve,
        progress: Double
    ) -> Double {
        switch curve {
        case .linear:
            return progress
        case .bezier(let p1x, let p1y, let p2x, let p2y):
            return cubicBezier(
                progress,
                x1: Double(p1x),
                y1: Double(p1y),
                x2: Double(p2x),
                y2: Double(p2y)
            )
        case .spring(
            let authoredStiffness, let authoredDamping, let authoredMass, let authoredVelocity):
            let mass = Double(authoredMass)
            let stiffness = Double(authoredStiffness)
            let damping = Double(authoredDamping)
            let velocity = Double(authoredVelocity)
            let omega0 = (stiffness / mass).squareRoot()
            let zeta = damping / (2 * (stiffness * mass).squareRoot())
            if zeta < 1 {
                let omegaD = omega0 * (1 - zeta * zeta).squareRoot()
                let decay = exp(-zeta * omega0 * progress)
                let coefficient = (zeta * omega0 - velocity) / omegaD
                return 1 - decay * (cos(omegaD * progress) + coefficient * sin(omegaD * progress))
            }
            return 1 - exp(-omega0 * progress)
        }
    }

    private func cubicBezier(
        _ progress: Double,
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double
    ) -> Double {
        func coordinate(_ t: Double, _ a: Double, _ b: Double) -> Double {
            let inverse = 1 - t
            return 3 * inverse * inverse * t * a + 3 * inverse * t * t * b + t * t * t
        }
        var low = 0.0
        var high = 1.0
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if coordinate(middle, x1, x2) < progress {
                low = middle
            } else {
                high = middle
            }
        }
        return coordinate((low + high) / 2, y1, y2)
    }

    private func validateValueAnimation(_ options: ValueAnimationOptions) {
        let timing = options.timing
        precondition(
            timing.duration.isFinite && timing.duration >= 0,
            "value animation duration must be finite and nonnegative"
        )
        switch timing.curve {
        case .linear:
            break
        case .bezier(let p1x, let p1y, let p2x, let p2y):
            precondition(
                p1x.isFinite && p1y.isFinite && p2x.isFinite && p2y.isFinite,
                "value animation Bézier control points must be finite"
            )
        case .spring(let stiffness, let damping, let mass, let initialVelocity):
            precondition(
                mass.isFinite && mass > 0
                    && stiffness.isFinite && stiffness > 0
                    && damping.isFinite && damping >= 0
                    && initialVelocity.isFinite,
                "value animation spring parameters are invalid"
            )
        }
    }

    /// Ask the host for a frame, once until the frame runs. Work arriving
    /// while a frame runs is that frame's own and asks for nothing.
    package func requestFrame() {
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.frameRequests += 1
        #endif
        guard !frameRequestPending, !isRunningFrame else { return }
        frameRequestPending = true
        #if LAYOUT_DIAGNOSTICS
        if frameRequestHandler != nil { ViewLayoutDiagnostics.current.hostNotifications += 1 }
        #endif
        frameRequestHandler?()
    }
}
