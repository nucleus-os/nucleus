package import NucleusAnimation

extension LayerTree {
    /// A scroll session receives input independently of the presentation clock.
    var samplesInput: Bool {
        for id in layers.animated {
            for record in get(id)?.animations ?? [] {
                if case .scroll(let scroll) = record.animation,
                    case .session = scroll.track.source
                {
                    return true
                }
            }
        }
        return false
    }

    /// The tree as a frame at `time` shows it. This one keeps its values.
    func samplingAnimations(at time: UInt64) -> LayerTree {
        var copy = self
        var events: [AnimationEvent] = []
        for index in layers.animated.sorted() {
            copy.layers.update(index) { node in
                _ = node.evaluateAnimations(at: Double(time) / 1_000_000_000, events: &events)
            }
        }
        copy.resolveLinks(touching: layers.animated, at: time)
        return copy
    }
}

/// One immutable publication. The model holds semantic handles only.
/// Client uses, callbacks and GPU resources stay with their owners.
package struct RenderSnapshot: Sendable {
    /// Revision numbers are local to one publishing store.
    package final class Source: Sendable {}
    package fileprivate(set) var lease: SnapshotLease?
    package let source: Source
    package let revision: UInt64
    package let baseRevision: UInt64?
    package let presentationNs: UInt64?
    package let tree: LayerTree
    package let changed: Set<UInt64>
    package let damage: [UInt64: DamageState]
    package let rootContexts: [UInt64: [ContextID]]
    package let rootLayers: [UInt64: [UInt64]]
    package let lockComposition: [UInt64: Set<ContextID>]?
    package let lockGeneration: UInt64

    /// Sample only the presentation copy. The publishing store still owns
    /// animation lifecycle, transaction completion and the model values.
    /// Keep the publisher's identity and delta. Sampling writes into the
    /// copy's drained layer table, so its own edits stay separate.
    package func samplingAnimations(at time: UInt64) -> RenderSnapshot? {
        guard isAnimating, time != presentationNs || tree.samplesInput else { return nil }
        return RenderSnapshot(
            lease: lease, source: source, revision: revision,
            baseRevision: baseRevision, presentationNs: time,
            tree: tree.samplingAnimations(at: time),
            changed: changed, damage: damage,
            rootContexts: rootContexts, rootLayers: rootLayers,
            lockComposition: lockComposition, lockGeneration: lockGeneration)
    }

    /// Whether later times show something else. A scene already evaluated for
    /// a frame needs no sample for it, yet the frame after does.
    package var isAnimating: Bool { !tree.layers.animated.isEmpty || tree.isLooping }

    /// The scrolls that fingers hold, when nothing else moves. Only input
    /// changes what such a scene shows. Empty when time does.
    package var heldScrolls: [any ScrollOffsetSource] {
        guard !tree.isLooping else { return [] }
        var held: [any ScrollOffsetSource] = []
        for id in tree.layers.animated {
            for record in tree.get(id)?.animations ?? [] {
                guard case .scroll(let scroll) = record.animation,
                    case .session(let source, _, _) = scroll.track.source, source.end == nil
                else { return [] }
                held.append(source)
            }
        }
        return held
    }

    package func allowedContexts(on output: UInt64) -> Set<ContextID>? {
        lockComposition.map { $0[output] ?? [] }
    }
}

/// One scene published for a renderer, with what publishing it took. The
/// scene names the revision, what each output shows of it, its lock
/// composition and which lock composition that is; nothing the renderer holds
/// can widen what it may show. The renderer adopts every publication made for
/// it, in order, because each carries only the damage since the one before.
package struct ScenePublication: Sendable {
    package let scene: RenderSnapshot
    package let elapsedNs: UInt64

    package init(scene: RenderSnapshot, elapsedNs: UInt64) {
        self.scene = scene
        self.elapsedNs = elapsedNs
    }

    /// The publication as a frame at `time` shows it. Nil when that is what
    /// it holds.
    package func sampled(at time: UInt64) -> ScenePublication? {
        guard let scene = scene.samplingAnimations(at: time) else { return nil }
        return ScenePublication(scene: scene, elapsedNs: 0)
    }
}

/// One owner per tree. Only the immutable source token crosses with a
/// revision. Publication itself needs no application executor or clock.
package struct RenderPublication: ~Copyable {
    private let source = RenderSnapshot.Source()
    private var drainedRevision: UInt64?

    package init() {}

    package mutating func publish(
        _ tree: inout LayerTree, revision: UInt64, presentationNs: UInt64? = nil,
        rootContexts: [UInt64: [ContextID]] = [:],
        rootLayers: [UInt64: [UInt64]] = [:],
        lockComposition: [UInt64: Set<ContextID>]? = nil,
        lockGeneration: UInt64 = 0
    ) -> RenderSnapshot {
        var damage: [UInt64: DamageState] = [:]
        let base = drainedRevision
        let changed = drainDamage(&tree, revision: revision) { damage[$0] = $1 }
        return RenderSnapshot(
            source: source,
            revision: revision, baseRevision: base, presentationNs: presentationNs,
            tree: tree, changed: changed, damage: damage,
            rootContexts: rootContexts, rootLayers: rootLayers,
            lockComposition: lockComposition, lockGeneration: lockGeneration)
    }

    fileprivate mutating func drainDamage(
        _ tree: inout LayerTree, revision: UInt64, _ consume: (UInt64, DamageState) -> Void
    ) -> Set<UInt64> {
        guard drainedRevision != revision else { return [] }
        drainedRevision = revision
        return tree.layers.drainChanges(consume)
    }
}

/// Owns the authoritative `LayerTree` and the present-demand bookkeeping the
/// frame loop reads.
@MainActor
package final class RetainedTreeStore {
    private var publication = RenderPublication()
    private let storage: SnapshotStorage
    package var snapshotUsage: SnapshotUsage { storage.usage }
    package var publicationWake: (@Sendable () -> Void)? {
        get { storage.wake }
        set { storage.wake = newValue }
    }

    @discardableResult
    package func reclaimSnapshots() -> Int { storage.reclaim() }

    /// Service a release batch before acquiring an expiring presentation
    /// target. This does not reserve a revision. Only publish consumes it.
    package func canPublish() -> Bool { storage.admit() }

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
    private var lastSample: (time: UInt64, revision: UInt64)?
    /// When the frame prepared last is seen.
    private var frameNs: UInt64 = 0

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

    /// How many readers hold a revision of their own at a time, such as the
    /// frame each display is given. Each has room for one, so none keeps
    /// another from the scene.
    package var readers: Int {
        get { storage.readers }
        set { storage.readers = newValue }
    }

    package init(
        resourceHost: SwiftResourceHost, limits: SnapshotLimits = SnapshotLimits()
    ) {
        storage = SnapshotStorage(host: resourceHost, limits: limits)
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
            tree.layers.update(index) { node in
                if !node.addAnimation(record, events: &lifecycleEvents) {
                    node.seedAnimationStartValue(record)
                }
                node.damage.flags.property = true
            }
        }
        for removal in txn.animationsRemoved {
            guard let index = tree.layers.index(forKey: removal.layerId) else {
                continue
            }
            tree.layers.update(index) { node in
                node.removeAnimation(
                    for: removal.keyPath,
                    events: &lifecycleEvents
                )
                node.damage.flags.property = true
            }
        }
        if !txn.animationsAdded.isEmpty || !txn.animationsRemoved.isEmpty {
            tree.resolveLinks(touching: tree.layers.changed)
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
        for id in tree.layers.changed where tree.layers[id]?.damage.flags.any() == true {
            return true
        }
        return false
    }

    /// True when any retained node has an in-flight animation, or a loop
    /// shows. Continuous
    /// animation demand drives the frame loop independently of committed-content
    /// damage. Mirrors `RenderServer.hasActiveAnimations`.
    package var hasActiveAnimations: Bool {
        !tree.layers.animated.isEmpty || tree.isLooping
    }

    /// Earliest instant any track needs another sample. A pending start
    /// or a visible loop needs the next frame.
    package var nextAnimationStartNanoseconds: UInt64 {
        if tree.isLooping { return 0 }
        var begin = Double.infinity
        for id in tree.layers.animated {
            for record in tree.get(id)?.animations ?? [] {
                if record.beginTimePending { return 0 }
                begin = min(begin, record.animation.beginTime)
            }
        }
        return UInt64(exactly: (begin * 1_000_000_000).rounded(.down)) ?? 0
    }

    /// When the first of the running animations ends, in nanoseconds on the
    /// presentation clock. Renderers sample animations by themselves, so until
    /// then a publisher has nothing to add. An animation that no evaluation has
    /// started yet does not count.
    package var nextAnimationEndNanoseconds: UInt64? {
        // A closure here, `??` included, would check for the main actor when it
        // runs and link the task runtime into programs that have no tasks.
        var end = Double.infinity
        for index in tree.layers.animated {
            guard let layer = tree.layers[index] else { continue }
            for record in layer.animations where !record.beginTimePending {
                // Fingers hold a scroll for as long as they like, without end.
                let next = record.animation.beginTime + record.animation.activeDuration
                if next < end { end = next }
            }
        }
        guard end.isFinite else { return nil }
        // Rounded up, so that an evaluation at this time finds it over.
        return UInt64(max(0, (end * 1_000_000_000).rounded(.up))) + 1_000
    }

    /// Prepare for a frame at `presentationNs`. Renderers sample animations by
    /// themselves, so the tree changes only when one starts or ends by then.
    /// An animation starts with the first frame that can show it.
    package func prepareFrame(atPresentationNs presentationNs: UInt64) {
        frameNs = presentationNs
        for index in tree.layers.animated {
            guard let layer = tree.layers[index] else { continue }
            for record in layer.animations {
                if !record.beginTimePending {
                    let end = record.animation.beginTime + record.animation.activeDuration
                    if end * 1_000_000_000 > Double(presentationNs) { continue }
                }
                evaluateAnimations(atPresentationNs: presentationNs)
                return
            }
        }
    }

    /// The tree as the frame prepared last shows it.
    package var presentedTree: LayerTree {
        guard hasActiveAnimations else { return tree }
        if lastSample?.time == frameNs, !tree.samplesInput { return tree }
        return tree.samplingAnimations(at: frameNs)
    }

    /// Write what the frame prepared last shows into the tree, for a reader
    /// that takes no time of its own.
    package func settleOnPreparedFrame() {
        if hasActiveAnimations { evaluateAnimations(atPresentationNs: frameNs) }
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
        if let sample = lastSample, sample.time == presentationNs, sample.revision == revision {
            return hasActiveAnimations
        }
        defer { lastSample = (presentationNs, revision) }
        let presentTimeS = Double(presentationNs) / 1_000_000_000.0

        var anyActive = false
        var animated = false
        let firstNewEvent = animationEvents.count
        // Completion can remove the current ID from the active set.
        let evaluated = tree.layers.animated
        for index in evaluated.sorted() {
            tree.layers.update(index) { node in
                let active = node.evaluateAnimations(
                    at: presentTimeS, events: &animationEvents)
                // Evaluation wrote presentation overrides / model values; mark the
                // node dirty so the frame loop re-composites it.
                node.damage.flags.property = true
                animated = true
                if active { anyActive = true }
            }
        }
        // What loops moves with the time alone.
        if tree.resolveLinks(touching: evaluated, at: presentationNs) { animated = true }
        processAnimationLifecycle(animationEvents[firstNewEvent...])
        // Every evaluation that animated a layer presents new values, the one
        // that completes an animation included, so every output must draw it.
        if animated {
            revision &+= 1
            presentDirty = true
        }
        return anyActive || tree.isLooping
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
        let firstNewEvent = animationEvents.count
        tree.layers.update(index) { node in
            let replaced = node.addAnimation(record, events: &animationEvents)
            // A replacing record keeps showing the replaced one's value until its
            // first evaluation continues from it.
            if seedStartValue && !replaced { node.seedAnimationStartValue(record) }
            node.damage.flags.property = true
        }
        tree.resolveLinks(touching: [layerId])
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

    /// Transfer the delta once, independently of output readiness. The
    /// published tree remains a complete baseline for a newly bound output.
    /// A nil result leaves the revision, damage and obligations undrained.
    package func publish(
        rootContexts: [UInt64: [ContextID]] = [:],
        rootLayers: [UInt64: [UInt64]] = [:],
        lockComposition: [UInt64: Set<ContextID>]? = nil,
        lockGeneration: UInt64 = 0
    ) -> RenderSnapshot? {
        guard storage.admit() else { return nil }
        var snapshot = publication.publish(
            &tree, revision: revision, presentationNs: lastSample?.time,
            rootContexts: rootContexts, rootLayers: rootLayers,
            lockComposition: lockComposition, lockGeneration: lockGeneration)
        snapshot.lease = storage.capture(snapshot)
        return snapshot
    }

    /// Finish producer bookkeeping once every output has caught up.
    package func markPresented() {
        presentDirty = false
        let changes = publication.drainDamage(&tree, revision: revision) { _, _ in }
        storage.trackImages(changes, in: tree)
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
