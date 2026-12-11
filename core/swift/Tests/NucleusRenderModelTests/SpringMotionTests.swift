import Testing

@testable import NucleusRenderModel

/// Springs are closed-form functions of time, and the retained tree evaluates
/// them at whatever presentation a surface targets.
@MainActor
@Suite struct SpringMotionTests {
    /// Integrate x'' = -(k x + c x') / m with fourth-order Runge-Kutta at a
    /// tenth of a millisecond: an independent reference for the closed form.
    private func integrate(
        mass: Double, stiffness: Double, damping: Double, x0: Double, v0: Double, until t: Double
    ) -> (Double, Double) {
        func acceleration(_ x: Double, _ v: Double) -> Double {
            -(stiffness * x + damping * v) / mass
        }
        var x = x0
        var v = v0
        let h = 0.0001
        var time = 0.0
        while time < t - h / 2 {
            let k1x = v
            let k1v = acceleration(x, v)
            let k2x = v + h / 2 * k1v
            let k2v = acceleration(x + h / 2 * k1x, v + h / 2 * k1v)
            let k3x = v + h / 2 * k2v
            let k3v = acceleration(x + h / 2 * k2x, v + h / 2 * k2v)
            let k4x = v + h * k3v
            let k4v = acceleration(x + h * k3x, v + h * k3v)
            x += h / 6 * (k1x + 2 * k2x + 2 * k3x + k4x)
            v += h / 6 * (k1v + 2 * k2v + 2 * k3v + k4v)
            time += h
        }
        return (x, v)
    }

    @Test(arguments: [2.0, 20.0, 40.0, 90.0])
    func closedFormMatchesIntegrationAcrossDampingRatios(damping: Double) {
        // Stiffness 100 and mass 1: ratios 0.1, 1 (critical), 2, and 4.5.
        let motion = SpringMotion(mass: 1, stiffness: 100, damping: Float(damping))
        for t in [0.0, 0.05, 0.13, 0.4, 1.1] {
            let exact = motion.state(displacement: -100, velocity: 250, at: t)
            let reference = integrate(
                mass: 1, stiffness: 100, damping: damping, x0: -100, v0: 250, until: t)
            #expect(abs(exact.displacement - reference.0) < 1e-3, "x at \(t)")
            #expect(abs(exact.velocity - reference.1) < 1e-2, "v at \(t)")
        }
    }

    /// The displacement and the travel the velocity still carries.
    private func reach(_ motion: SpringMotion, at t: Double) -> Double {
        let state = motion.state(displacement: -100, velocity: 250, at: t)
        return max(abs(state.displacement), abs(state.velocity) / 10)
    }

    @Test(arguments: [2.0, 20.0, 40.0, 90.0])
    func aSettledSpringStaysWithinItsThreshold(damping: Double) {
        // Stiffness 100 and mass 1: a natural frequency of 10 per second.
        let motion = SpringMotion(mass: 1, stiffness: 100, damping: Float(damping))
        let settle = motion.settlingDuration(displacement: -100, velocity: 250, threshold: 0.01)
        #expect(settle.isFinite && settle > 0)
        var t = settle
        while t < settle + 2 {
            #expect(reach(motion, at: t) <= 0.01, "at \(t)")
            t += 0.003
        }
    }

    /// A spring rests once nothing is left to see: a window's motion ends
    /// with its last visible frame, not refreshes later.
    @Test(arguments: [20.0, 40.0, 90.0])
    func aSpringThatStopsMovingRestsWithinARefresh(damping: Double) {
        let motion = SpringMotion(mass: 1, stiffness: 100, damping: Float(damping))
        let settle = motion.settlingDuration(displacement: -100, velocity: 250, threshold: 0.01)
        #expect(reach(motion, at: settle - 1.0 / 120) > 0.01)
    }

    private func store() -> RetainedTreeStore {
        let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
        var transaction = Transaction(contextId: ContextID(raw: 1))
        var root = LayerCreated(nodeId: 1, kind: .container)
        root.bounds = Bounds(w: 200, h: 200)
        transaction.created.append(root)
        transaction.inserted.append(LayerInserted(nodeId: 1, parentId: 0, index: 0))
        store.ingest(transaction)
        store.markPresented()
        return store
    }

    private func spring(id: UInt64, to target: Float) -> AnimationRecord {
        AnimationRecord(
            id: AnimationID(raw: id), layerId: 1,
            animation: .spring(SpringAnimation(keyPath: .positionX, fromValue: 0, toValue: target)),
            beginTimePending: true)
    }

    private func positionX(_ store: RetainedTreeStore) -> Float {
        store.snapshot().get(1)?.effectivePosition().x ?? .nan
    }

    private func ns(_ seconds: Double) -> UInt64 { UInt64(seconds * 1_000_000_000) }

    @Test func surfacesEvaluateTheSameAnimationAtTheirOwnTargets() {
        let store = store()
        store.addAnimation(layerId: 1, spring(id: 1, to: 100))
        store.evaluateAnimations(atPresentationNs: ns(1.0))
        // A surface a half refresh behind another evaluates after it.
        store.evaluateAnimations(atPresentationNs: ns(1.2))
        let ahead = positionX(store)
        store.evaluateAnimations(atPresentationNs: ns(1.2 - 0.0083))
        let behind = positionX(store)

        let reference = SpringAnimation(keyPath: .positionX, fromValue: 0, toValue: 100)
        let expectedAhead = Animation.spring(reference).value(atElapsed: 0.2)
        let expectedBehind = Animation.spring(reference).value(atElapsed: 0.2 - 0.0083)
        #expect(abs(ahead - (expectedAhead.components.first ?? .nan)) < 1e-3)
        #expect(abs(behind - (expectedBehind.components.first ?? .nan)) < 1e-3)
        #expect(ahead != behind)
    }

    @Test func anAxisThatFinishesLeavesItsSiblingOnItsOwnCurve() {
        let store = store()
        // y settles within a fraction of a second; x is still travelling then.
        let x = SpringAnimation(keyPath: .positionX, fromValue: 0, toValue: 10_000)
        let y = SpringAnimation(keyPath: .positionY, fromValue: 0, toValue: 1)
        store.addAnimation(
            layerId: 1,
            AnimationRecord(
                id: AnimationID(raw: 1), layerId: 1, animation: .spring(x),
                beginTimePending: true))
        store.addAnimation(
            layerId: 1,
            AnimationRecord(
                id: AnimationID(raw: 2), layerId: 1, animation: .spring(y),
                beginTimePending: true))
        var elapsed = 0.0
        var xMovingWhenYFinished = false
        while elapsed < 4 {
            store.evaluateAnimations(atPresentationNs: ns(1.0 + elapsed))
            let layer = store.snapshot().get(1)!
            let xActive = layer.animations.contains { $0.keyPath == .positionX }
            let yActive = layer.animations.contains { $0.keyPath == .positionY }
            if !yActive, xActive { xMovingWhenYFinished = true }
            guard xActive else { break }
            let expected = Animation.spring(x).value(atElapsed: elapsed).components[0]
            #expect(abs(layer.effectivePosition().x - expected) < 1e-2, "at \(elapsed)")
            elapsed += 0.004
        }
        #expect(xMovingWhenYFinished)
    }

    @Test func anInterruptingSpringKeepsValueAndVelocityContinuous() {
        let store = store()
        store.addAnimation(layerId: 1, spring(id: 1, to: 100))
        store.evaluateAnimations(atPresentationNs: ns(1.0))
        store.evaluateAnimations(atPresentationNs: ns(1.1))
        let original = store.snapshot().get(1)!.animations[0].animation
        let valueBefore = original.evaluate(at: 1.15).value.components[0]
        let velocityBefore = original.velocity(at: 1.15).components[0]

        // Retarget mid-flight; the replacement begins at the next target.
        store.addAnimation(layerId: 1, spring(id: 2, to: 40))
        store.evaluateAnimations(atPresentationNs: ns(1.15))
        #expect(abs(positionX(store) - valueBefore) < 1e-3)
        let replacement = store.snapshot().get(1)!.animations[0].animation
        #expect(abs(replacement.velocity(at: 1.15).components[0] - velocityBefore) < 1e-2)

        // And it settles at its own target.
        store.evaluateAnimations(atPresentationNs: ns(10))
        #expect(!store.hasActiveAnimations)
        #expect(store.snapshot().get(1)?.model.properties.position.x == 40)
    }

    @Test func anAnimationCompletesOnceAnyTargetPassesItsEnd() {
        let store = store()
        store.addAnimation(
            layerId: 1,
            AnimationRecord(
                id: AnimationID(raw: 1), layerId: 1,
                animation: .basic(
                    BasicAnimation(
                        keyPath: .opacity, fromValue: 0, toValue: 1, duration: 0.5,
                        timingFunction: .linear)),
                beginTimePending: true))
        store.evaluateAnimations(atPresentationNs: ns(1.0))
        #expect(store.evaluateAnimations(atPresentationNs: ns(1.4)))
        // One output targets past the end: the animation completes there.
        #expect(!store.evaluateAnimations(atPresentationNs: ns(1.6)))
        #expect(store.snapshot().get(1)?.model.properties.opacity == 1)
    }
}
