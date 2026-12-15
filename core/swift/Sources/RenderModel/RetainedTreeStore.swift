// The Swift `LayerTree` becomes the authoritative scene the compositor presents.
// `RetainedTreeStore` is its live owner: it folds committed render-layer
// `Transaction`s into the tree through `TransactionApplier.apply`, tracks a
// monotonic revision and an aggregate present-dirty flag, and hands the current
// tree to the `FrameDriver` walk. The producer feed writes it and the renderer
// reads it.
//
// It runs on the compositor's main actor, the same executor the rest of the
// runtime services use, so ingest (driven by the producer's commit) and the
// per-frame read (driven by the reactor) never cross executors.
//
// The applier accumulates per-node invalidation. The output owner takes
// that damage once per revision and acknowledges it per binding. Producer
// completions remain pending until every binding has caught up.

/// Owns the authoritative `LayerTree` and the present-demand bookkeeping the
/// frame loop reads.
@MainActor
package final class RetainedTreeStore {
    /// The authoritative scene. Read by the frame-plan walk each frame.
    package private(set) var tree = LayerTree()

    /// The version of the values the tree presents. It advances on every
    /// non-empty ingest, every animation added, and every evaluation that
    /// animated a layer, since each changes what a frame shows. Each output
    /// pairs it with the revision it last presented to tell whether it has
    /// anything new to draw.
    package private(set) var revision: UInt64 = 0

    /// True while some output has not presented the latest revision. Set
    /// wherever `revision` advances, cleared by `markPresented` once every
    /// output has presented it. The frame loop keeps outputs due while it is
    /// set.
    package private(set) var presentDirty = false
    private var drainedRevision: UInt64?

    /// Accumulated animation lifecycle events (started on add, stopped on evaluation),
    /// for the producer feed's transaction-completion matching. Drained by
    /// `drainAnimationEvents`.
    package private(set) var animationEvents: [AnimationEvent] = []
    private var activeAnimationsByCompletionToken: [UInt64: Int] = [:]
    private var terminalCompletionsAwaitingPresentation: [UInt64: PresentationCompletionOutcome] =
        [:]
    private var completionObservers: [UInt64: @MainActor (PresentationCompletionEvent) -> Void] =
        [:]
    private var nextCompletionObserverID: UInt64 = 1
    private var nextImplicitAnimationID: UInt64 = 1
    package let resourceHost: SwiftResourceHost

    package init(
        resourceHost: SwiftResourceHost
    ) {
        self.resourceHost = resourceHost
    }

    /// Fold one committed transaction into the authoritative tree. An empty
    /// transaction is a no-op — it neither bumps the revision nor dirties the
    /// present state, matching the queue's coalescing contract.
    @discardableResult
    package func ingest(
        _ incoming: Transaction
    ) -> Result<Void, TransactionApplier.ApplyError> {
        var txn = incoming
        if txn.isEmpty { return .success(()) }
        if !txn.propertyUpdates.isEmpty {
            let implicit = expandImplicitActions(in: txn)
            if !implicit.isEmpty { txn.animationsAdded.append(contentsOf: implicit) }
        }
        var lifecycleEvents: [AnimationEvent] = []
        var diagnostics = TransactionApplier.ApplyDiagnostics()
        let result = TransactionApplier.apply(txn, to: &tree, diagnostics: &diagnostics) { record in
            lifecycleEvents.append(
                .stopped(
                    animationId: record.id,
                    layerId: record.layerId,
                    keyPath: record.keyPath,
                    completionToken: record.completionToken,
                    transactionId: record.transactionId,
                    finished: false,
                    reason: .layerRemoved
                ))
        }
        guard case .success = result else { return result }
        for record in txn.animationsAdded {
            guard let index = tree.layers.index(forKey: record.layerId) else {
                if record.completionToken.raw != 0 {
                    terminalCompletionsAwaitingPresentation[
                        record.completionToken.raw
                    ] = .failed
                }
                continue
            }
            var node = MutableRef(&tree.layers.values[index])
            if !node.value.addAnimation(record, events: &lifecycleEvents) {
                node.value.seedAnimationStartValue(record)
            }
            node.value.damage.flags.property = true
        }
        for removal in txn.animationsRemoved {
            guard let index = tree.layers.index(forKey: removal.layerId) else {
                continue
            }
            var node = MutableRef(&tree.layers.values[index])
            node.value.removeAnimation(
                for: removal.keyPath,
                events: &lifecycleEvents
            )
            node.value.damage.flags.property = true
        }
        animationEvents.append(contentsOf: lifecycleEvents)
        processAnimationLifecycle(lifecycleEvents)
        if txn.completionToken != 0,
            !txn.animationsAdded.contains(where: { @Sendable [token = txn.completionToken] in
                $0.completionToken.raw == token
            })
        {
            mergeTerminalOutcome(.completed, for: txn.completionToken)
        }
        revision &+= 1
        presentDirty = true
        return result
    }

    /// The current authoritative tree. Handed to `PresentationWalk.buildFramePlan`
    /// each frame; value semantics give the walk a stable snapshot even if a
    /// commit lands mid-frame.
    package func snapshot() -> LayerTree { tree }

    /// Producer-authored final value for an animatable property.
    package func modelValue(
        layerID: UInt64,
        keyPath: RenderAnimationKeyPath
    ) -> AnimationValue? {
        guard let layer = tree.layers[layerID] else { return nil }
        return value(for: keyPath, on: layer, usesPresentation: false)
    }

    /// Value currently displayed by the renderer, including any in-flight
    /// presentation override.
    package func presentationValue(
        layerID: UInt64,
        keyPath: RenderAnimationKeyPath
    ) -> AnimationValue? {
        guard let layer = tree.layers[layerID] else { return nil }
        return value(for: keyPath, on: layer, usesPresentation: true)
    }

    /// The ids of every layer currently in the tree (across all contexts) — the
    /// liveness set the renderer reclaims per-layer GPU caches against when a
    /// layer is removed.
    package var liveLayerIDs: Set<UInt64> { Set(tree.layers.keys) }

    /// True when any retained node carries unconsumed invalidation. The aggregate
    /// the render-demand predicate reads alongside `presentDirty`.
    package var hasPendingDamage: Bool {
        for (_, node) in tree.layers where node.damage.flags.any() { return true }
        return false
    }

    /// True when any retained node has an in-flight animation. Continuous
    /// animation demand drives the frame loop independently of committed-content
    /// damage. Mirrors `RenderServer.hasActiveAnimations`.
    package var hasActiveAnimations: Bool {
        for (_, node) in tree.layers where !node.animations.isEmpty { return true }
        return false
    }

    /// Evaluate every layer's in-flight animations at the presentation time
    /// `presentationNs` (nanoseconds on the platform's presentation clock) of
    /// the frame about to render, writing their values to presentation
    /// overrides. An animation whose end that time passes commits its final
    /// value to the model and fires its completion, so completion follows
    /// the latest presentation any surface evaluated. Evaluation depends only
    /// on the time, so each surface or output evaluates at its own target,
    /// in any order. Marks property damage on every node an animation touched
    /// and advances `revision`, so every output draws the new values. Returns
    /// true when any animation is still running.
    @discardableResult
    package func evaluateAnimations(atPresentationNs presentationNs: UInt64) -> Bool {
        let presentTimeS = Double(presentationNs) / 1_000_000_000.0

        var anyActive = false
        var animated = false
        let firstNewEvent = animationEvents.count
        // Snapshot stable indices before taking exclusive MutableRefs. Iterating
        // the dictionary directly would keep an overlapping read access alive;
        // the index snapshot also avoids hashing every already-known key again.
        for index in Array(tree.layers.indices) {
            var node = MutableRef(&tree.layers.values[index])
            guard !node.value.animations.isEmpty else { continue }
            let active = node.value.evaluateAnimations(
                at: presentTimeS, events: &animationEvents)
            // Evaluation wrote presentation overrides / model values; mark the
            // node dirty so the frame loop re-composites it.
            node.value.damage.flags.property = true
            animated = true
            if active { anyActive = true }
        }
        processAnimationLifecycle(animationEvents[firstNewEvent...])
        // Every evaluation that animated a layer presents new values, the one
        // that completes an animation included, so every output must draw it.
        if animated {
            revision &+= 1
            presentDirty = true
        }
        return anyActive
    }

    /// Add (or velocity-preservingly replace) an animation record on a layer and
    /// seed its presentation override to the record's start value. The producer
    /// feed's entry for in-flight animations; also dirties the node. No-op when
    /// the layer is absent. Mirrors `addAnimationToLayer` +
    /// `seedAnimationStartValueOnLayer`.
    package func addAnimation(
        layerId: UInt64, _ record: AnimationRecord, seedStartValue: Bool = true
    ) {
        guard let index = tree.layers.index(forKey: layerId) else { return }
        var node = MutableRef(&tree.layers.values[index])
        let firstNewEvent = animationEvents.count
        let replaced = node.value.addAnimation(record, events: &animationEvents)
        // A replacing record keeps showing the replaced one's value until its
        // first evaluation continues from it.
        if seedStartValue && !replaced { node.value.seedAnimationStartValue(record) }
        node.value.damage.flags.property = true
        processAnimationLifecycle(animationEvents[firstNewEvent...])
        revision &+= 1
        presentDirty = true
    }

    /// Drain the accumulated animation lifecycle events (clearing the buffer).
    /// The producer feed consumes these for transaction-completion matching.
    package func drainAnimationEvents() -> [AnimationEvent] {
        let events = animationEvents
        animationEvents.removeAll(keepingCapacity: true)
        return events
    }

    @discardableResult
    package func addCompletionObserver(
        _ observer: @escaping @MainActor (PresentationCompletionEvent) -> Void
    ) -> UInt64 {
        let id = nextCompletionObserverID
        nextCompletionObserverID &+= 1
        precondition(nextCompletionObserverID != 0, "completion observer space exhausted")
        completionObservers[id] = observer
        return id
    }

    package func removeCompletionObserver(_ id: UInt64) {
        completionObservers[id] = nil
    }

    /// Transfer transient flags to the output owner without completing
    /// animations. New commits can now accrue independent local damage.
    package func takeFrameDamage() -> [UInt64: DamageState] {
        var damage: [UInt64: DamageState] = [:]
        drainDamage { damage[$0] = $1 }
        return damage
    }

    private func drainDamage(_ consume: (UInt64, DamageState) -> Void) {
        guard drainedRevision != revision else { return }
        drainedRevision = revision
        for index in Array(tree.layers.indices) {
            let flags = tree.layers.values[index].damage.flags
            guard flags.any() else { continue }
            if flags.structure || flags.content {
                consume(tree.layers.keys[index], tree.layers.values[index].damage)
            }
            tree.layers.values[index].damage = DamageState()
        }
    }

    /// Finish producer bookkeeping once every output has caught up.
    package func markPresented() {
        presentDirty = false
        drainDamage { _, _ in }
        var completions: [PresentationCompletionEvent] = []
        for token in terminalCompletionsAwaitingPresentation.keys.sorted() {
            guard let outcome = terminalCompletionsAwaitingPresentation[token] else { continue }
            completions.append(PresentationCompletionEvent(token: token, outcome: outcome))
        }
        terminalCompletionsAwaitingPresentation.removeAll(keepingCapacity: true)
        for event in completions {
            for observer in completionObservers.values {
                observer(event)
            }
        }
    }

    private func processAnimationLifecycle(_ events: some Sequence<AnimationEvent>) {
        // A transaction can start or stop many layers under the same token.
        // Fold consecutive events in order before touching the dictionaries.
        var affectedTokens = Set<UInt64>()
        var token: UInt64 = 0
        var count = 0
        var outcome: PresentationCompletionOutcome?

        func flush() {
            guard token != 0 else { return }
            affectedTokens.insert(token)
            activeAnimationsByCompletionToken[token] = count
            if let outcome { mergeTerminalOutcome(outcome, for: token) }
        }

        for event in events {
            let next: UInt64
            let stopped: PresentationCompletionOutcome?
            switch event {
            case .started(_, _, _, let completion, _):
                next = completion.raw
                stopped = nil
            case .stopped(_, _, _, let completion, _, _, let reason):
                next = completion.raw
                stopped = completionOutcome(for: reason)
            }
            guard next != 0 else { continue }
            if next != token {
                flush()
                token = next
                count = activeAnimationsByCompletionToken[token, default: 0]
                outcome = nil
            }
            if let stopped {
                count = max(0, count - 1)
                if let current = outcome,
                    completionPriority(current) >= completionPriority(stopped)
                {
                    continue
                }
                outcome = stopped
            } else {
                count += 1
            }
        }
        flush()
        for token in affectedTokens {
            if activeAnimationsByCompletionToken[token, default: 0] > 0 {
                terminalCompletionsAwaitingPresentation[token] = nil
            } else {
                activeAnimationsByCompletionToken[token] = nil
            }
        }
    }

    private func completionOutcome(
        for reason: AnimationStopReason
    ) -> PresentationCompletionOutcome {
        switch reason {
        case .completed:
            .completed
        case .replaced:
            .superseded
        case .removed, .layerRemoved, .cancelledBeforeStart:
            .cancelled
        case .targetMissing:
            .failed
        }
    }

    private func mergeTerminalOutcome(
        _ outcome: PresentationCompletionOutcome,
        for token: UInt64
    ) {
        guard token != 0 else { return }
        guard let current = terminalCompletionsAwaitingPresentation[token] else {
            terminalCompletionsAwaitingPresentation[token] = outcome
            return
        }
        if completionPriority(outcome) > completionPriority(current) {
            terminalCompletionsAwaitingPresentation[token] = outcome
        }
    }

    private func completionPriority(_ outcome: PresentationCompletionOutcome) -> Int {
        switch outcome {
        case .completed: 0
        case .superseded: 1
        case .cancelled: 2
        case .failed: 3
        }
    }

    private func expandImplicitActions(
        in transaction: Transaction
    ) -> [AnimationRecord] {
        let table = resourceHost.implicitActions
        var records: [AnimationRecord] = []

        for update in transaction.propertyUpdates {
            guard let layer = tree.layers[update.nodeId] else { continue }

            if update.usesDefaultFrameAction,
                let target = update.frame,
                let parameters = table.frameFor(layer.role),
                !transaction.animationsAdded.contains(where: { @Sendable [id = update.nodeId] in
                    $0.layerId == id && $0.slotKey == .frame
                })
            {
                let position = layer.effectivePosition()
                let bounds = layer.effectiveBounds()
                let from = Frame(
                    left: position.x,
                    top: position.y,
                    right: position.x + bounds.w,
                    bottom: position.y + bounds.h
                )
                if from != target {
                    records.append(
                        AnimationRecord(
                            id: allocateImplicitAnimationID(),
                            layerId: update.nodeId,
                            animation: .springFrame(
                                SpringFrameAnimation(
                                    keyPath: .frame,
                                    fromValue: from,
                                    toValue: target,
                                    mass: parameters.mass,
                                    stiffness: parameters.stiffness,
                                    damping: parameters.damping
                                )),
                            completionToken: CompletionToken(
                                raw: transaction.completionToken
                            ),
                            transactionId: transaction.revision,
                            beginTimePending: true
                        ))
                }
            }

            if update.usesDefaultOpacityAction,
                let target = update.opacity,
                let parameters = table.opacityFor(layer.role),
                !transaction.animationsAdded.contains(where: { @Sendable [id = update.nodeId] in
                    $0.layerId == id && $0.slotKey == .opacity
                })
            {
                let from = layer.effectiveOpacity()
                if from != target {
                    records.append(
                        AnimationRecord(
                            id: allocateImplicitAnimationID(),
                            layerId: update.nodeId,
                            animation: .basic(
                                BasicAnimation(
                                    keyPath: .opacity,
                                    fromValue: from,
                                    toValue: target,
                                    duration: parameters.duration,
                                    timingFunction: parameters.timingFunction
                                )),
                            completionToken: CompletionToken(
                                raw: transaction.completionToken
                            ),
                            transactionId: transaction.revision,
                            beginTimePending: true
                        ))
                }
            }
        }
        return records
    }

    private func allocateImplicitAnimationID() -> AnimationID {
        let id = nextImplicitAnimationID
        nextImplicitAnimationID &+= 1
        precondition(
            nextImplicitAnimationID != 0,
            "implicit animation identity exhausted"
        )
        // Reserve the high bit to avoid collisions with ordinary producer IDs.
        return AnimationID(raw: id | (1 << 63))
    }

    private func value(
        for keyPath: RenderAnimationKeyPath,
        on layer: Layer,
        usesPresentation: Bool
    ) -> AnimationValue? {
        let position =
            usesPresentation
            ? layer.effectivePosition()
            : layer.model.properties.position
        let bounds =
            usesPresentation
            ? layer.effectiveBounds()
            : layer.model.properties.bounds
        let anchor =
            usesPresentation
            ? layer.effectiveAnchorPoint()
            : layer.model.properties.anchorPoint
        let scroll =
            usesPresentation
            ? layer.effectiveScrollOffset()
            : layer.model.properties.scrollOffset
        return switch keyPath {
        case .positionX: .scalar(position.x)
        case .positionY: .scalar(position.y)
        case .opacity:
            .scalar(
                usesPresentation
                    ? layer.effectiveOpacity()
                    : layer.model.properties.opacity
            )
        case .transform:
            .transform(
                usesPresentation
                    ? layer.effectiveTransform()
                    : layer.model.properties.transform
            )
        case .anchorPointX: .scalar(anchor.x)
        case .anchorPointY: .scalar(anchor.y)
        case .cornerRadius:
            .scalar(
                usesPresentation
                    ? layer.effectiveCornerRadii().0
                    : layer.model.visualStyle?.cornerRadii.0 ?? 0
            )
        case .boundsWidth: .scalar(bounds.w)
        case .boundsHeight: .scalar(bounds.h)
        case .scrollOffsetX: .scalar(scroll.x)
        case .scrollOffsetY: .scalar(scroll.y)
        case .frame:
            .frame(
                Frame(
                    left: position.x,
                    top: position.y,
                    right: position.x + bounds.w,
                    bottom: position.y + bounds.h
                ))
        case .transformScaleX, .transformScaleY, .transformScaleZ,
            .transformRotationX, .transformRotationY, .transformRotationZ,
            .transformTranslationX, .transformTranslationY,
            .transformTranslationZ:
            nil
        }
    }
}
