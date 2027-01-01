package import BitmeadowAnimation
internal import BitmeadowComposition
internal import BitmeadowGraphics

/// An existing layer changing from one painting to another. Keep the
/// journal compact and share its buffer with the committed batch.
package struct LayerPaintReplacement: Sendable {
    package let layer: LayerID
    package let paint: PaintContent
    package let damage: GeometryRect?

    package init(layer: LayerID, paint: PaintContent, damage: GeometryRect?) {
        self.layer = layer
        self.paint = paint
        self.damage = damage
    }
}

/// Isolated frame writes with no implicit action. Mixed properties and
/// animated writes keep their order in the general property journal.
package struct LayerPlacement: Sendable {
    package let layer: LayerID
    package let frame: GeometryRect
    package let clipped: Bool

    package init(layer: LayerID, frame: GeometryRect, clipped: Bool) {
        self.layer = layer
        self.frame = frame
        self.clipped = clipped
    }
}

package struct LayerTransactionBatch: Sendable {
    package var contextID: ContextID
    package var transactionID: UInt64
    package var groupID: UInt64
    package var groupSequence: UInt32
    package var revision: UInt32
    package var completionToken: UInt64
    package var created: [(LayerID, LayerDescriptor)]
    package var inserted: [(layer: LayerID, parent: LayerID?, index: UInt32)]
    package var removed: [LayerID]
    package var detached: [LayerID]
    package var propertyUpdates: [(layer: LayerID, properties: LayerPropertyUpdate)]
    package var paintReplacements: [LayerPaintReplacement]
    package var placements: [LayerPlacement]
    package var animationsAdded: [(layer: LayerID, animation: Animation)]
    package var animationsRemoved: [(layer: LayerID, keyPath: LayerAnimationKeyPath)]
    /// What properties follow from now on, in order; nil means nothing.
    package var linkChanges: [(layer: LayerID, property: LinkedProperty, link: PropertyLink?)]
}

@MainActor
package protocol CommitSink: AnyObject {
    var resourceHostHandle: UInt64 { get }
    var runtimeHost: LayerRuntimeHost { get }

    /// A throw leaves the producer responsible for its rejected completions.
    func commit(_ transaction: LayerTransactionBatch) throws(LayerError)
}

@MainActor
package final class InMemoryCommitSink: CommitSink, ~Sendable {
    package private(set) var transactions: [LayerTransactionBatch] = []
    package let resourceHostHandle: UInt64 = 0
    package let runtimeHost: LayerRuntimeHost

    package init(runtimeHost: LayerRuntimeHost = .inMemory()) {
        self.runtimeHost = runtimeHost
    }

    package func commit(_ transaction: LayerTransactionBatch) throws(LayerError) {
        transactions.append(transaction)
        runtimeHost.presentationCompletions.resolve(
            rawToken: transaction.completionToken,
            result: .completed)
        for (_, animation) in transaction.animationsAdded {
            runtimeHost.presentationCompletions.resolve(
                rawToken: animation.completionToken,
                result: .completed)
        }
    }
}

package typealias Transaction = LayerTransaction

@MainActor
package struct LayerTransaction: ~Copyable, ~Sendable {
    package let context: Context
    package var transactionID: UInt64
    package var groupID: UInt64
    package var groupSequence: UInt32
    package var completionToken: UInt64
    package var mutations: [LayerMutation]
    package var paintReplacements: [LayerPaintReplacement] = []
    package var placements: [LayerPlacement] = []
    private var propertyCapacity = 0
    private var completed: Bool

    package init(
        context: Context,
        transactionID: UInt64 = 0,
        groupID: UInt64 = 0,
        groupSequence: UInt32 = 0,
        completionToken: UInt64 = 0
    ) {
        self.context = context
        self.transactionID =
            transactionID == 0
            ? context.nextTransactionID()
            : transactionID
        if groupID == 0, let activeGroup = context.activeGroup {
            self.groupID = activeGroup.id
            self.groupSequence = activeGroup.allocateSequence()
        } else {
            self.groupID = groupID
            self.groupSequence = groupSequence
        }
        self.completionToken = completionToken
        self.mutations = []
        self.completed = false
    }

    deinit {
        // Pending journals own no committed renderer state. Destroying this
        // single-consumption value drops the journal and is the abort path.
    }

    package mutating func createLayer(_ descriptor: LayerDescriptor = LayerDescriptor()) -> Layer {
        let layer = context.makeLayer(descriptor)
        mutations.append(.created(layer.id, descriptor))
        return layer
    }

    package mutating func createLayer(
        id: LayerID, _ descriptor: LayerDescriptor = LayerDescriptor()
    )
        -> Layer
    {
        let layer = context.makeLayer(id: id, descriptor)
        mutations.append(.created(layer.id, descriptor))
        return layer
    }

    package mutating func createExisting(_ layer: Layer) throws(LayerError) {
        try requireSameContext(layer)
        mutations.append(.created(layer.id, layer.descriptor))
    }

    package mutating func insert(
        _ layer: Layer, into parent: Layer? = nil, at index: UInt32 = UInt32.max
    ) throws(LayerError) {
        try requireSameContext(layer)
        if let parent {
            try requireSameContext(parent)
        }
        layer.attach(to: parent, at: index)
        mutations.append(.inserted(layer: layer.id, parent: parent?.id, index: index))
    }

    package mutating func setProperties(_ properties: LayerPropertyUpdate, for layer: Layer)
        throws(LayerError)
    {
        try requireSameContext(layer)
        layer.apply(properties)
        var committedProperties = properties
        if properties.isHidden != nil {
            committedProperties.opacity = layer.descriptor.isHidden ? 0 : layer.descriptor.opacity
        }
        mutations.append(.properties(layer: layer.id, committedProperties))
    }

    package mutating func detach(_ layer: Layer) throws(LayerError) {
        try requireSameContext(layer)
        layer.detach()
        mutations.append(.detached(layer.id))
    }

    package mutating func remove(_ layer: Layer) throws(LayerError) {
        try requireSameContext(layer)
        layer.detach()
        context.layers[layer.id] = nil
        mutations.append(.removed(layer.id))
    }

    package mutating func add(_ animation: Animation, to layer: Layer) throws(LayerError) {
        try requireSameContext(layer)
        mutations.append(.animationAdded(layer: layer.id, animation))
    }

    package mutating func removeAnimation(for keyPath: LayerAnimationKeyPath, from layer: Layer)
        throws(LayerError)
    {
        try requireSameContext(layer)
        mutations.append(.animationRemoved(layer: layer.id, keyPath))
    }

    package mutating func setPaintCommands(
        _ commands: [PaintCommand],
        payload: [UInt8] = [],
        width: Float,
        height: Float,
        for layer: Layer
    ) throws(LayerError) {
        let content = try PaintContent.register(
            commands, payload: payload, width: width, height: height, in: context)
        try setContent(.paint(content), for: layer)
    }

    package mutating func setContent(_ content: LayerContent, for layer: Layer) throws(LayerError) {
        try requireSameContext(layer)
        let update = LayerPropertyUpdate(content: content)
        try setProperties(update, for: layer)
    }

    // The journal and the materialized batch each store the properties.
    // Reserve both once. Each update keeps its place in the journal.
    package mutating func reservePropertyUpdates(_ count: Int) {
        mutations.reserveCapacity(mutations.count + count)
        propertyCapacity = count
    }

    package enum Delivery {
        case paced
        /// The producer retains a tentative model until the sink accepts it.
        case publication
    }

    package mutating func commit(_ delivery: Delivery = .paced) throws(LayerError) {
        let batch = self.materializedBatch()
        #if PUBLICATION_PHASES
        PublicationPhases.end(.materialize)
        #endif
        _ = context.nextRevision()
        try context.submit(batch, delivery: delivery)
        #if PUBLICATION_PHASES
        PublicationPhases.end(.submit)
        #endif
        completed = true
    }

    /// Discards the pending commit batch. Local Swift state is **not**
    /// rolled back — corresponds to `CATransaction`, where calling `commit` /
    /// abandoning the transaction does not undo property writes already
    /// made on the layer model. Once you set `position`, it stays set.
    package mutating func abort() {
        mutations.removeAll()
        paintReplacements.removeAll()
        placements.removeAll()
        completed = true
    }

    // MARK: - Ambient transaction (CATransaction-shaped implicit grouping)

    /// Pushes a tree-mutation or property-update into whatever transaction
    /// is currently active for `context`: the topmost explicit `Transaction`
    /// if one is in scope, otherwise the per-context implicit ambient
    /// buffer.
    ///
    /// Local Swift model state (Layer.descriptor / Layer.parent / Layer.sublayers)
    /// is updated **eagerly at the call site** by the caller — this method
    /// is only responsible for journaling the mutation so the commit sink
    /// receives it on the next commit / flush.
    @MainActor
    package static func appendAmbient(
        _ mutation: LayerMutation, in context: Context
    ) {
        context.transactionStack.append(mutation)
        context.requestFrameForHeldWork()
    }

    /// Flushes the per-context implicit ambient buffer through the
    /// commit sink. Idempotent — a no-op if no implicit work is pending.
    /// Consumers (compositor, tests, future standalone apps) install this
    /// as their event-model flush trigger; the ambient buffer never
    /// auto-commits on its own.
    @MainActor
    package static func flushImplicit(in context: Context) throws(LayerError) {
        let drained = context.transactionStack.drainImplicit()
        if drained.isEmpty {
            return
        }
        var t = LayerTransaction(context: context)
        t.mutations = drained
        try t.commit()
    }

    private func materializedBatch() -> LayerTransactionBatch {
        var created: [(LayerID, LayerDescriptor)] = []
        var inserted: [(layer: LayerID, parent: LayerID?, index: UInt32)] = []
        var removed: [LayerID] = []
        var detached: [LayerID] = []
        var properties: [(layer: LayerID, properties: LayerPropertyUpdate)] = []
        properties.reserveCapacity(propertyCapacity)
        var animationsAdded: [(layer: LayerID, animation: Animation)] = []
        var animationsRemoved: [(layer: LayerID, keyPath: LayerAnimationKeyPath)] = []
        var linkChanges: [(layer: LayerID, property: LinkedProperty, link: PropertyLink?)] = []

        for mutation in mutations {
            switch mutation {
            case .created(let id, let descriptor):
                created.append((id, descriptor))
            case .inserted(let layer, let parent, let index):
                inserted.append((layer, parent, index))
            case .removed(let id):
                removed.append(id)
            case .detached(let id):
                detached.append(id)
            case .properties(let layer, let update):
                properties.append((layer, update))
            case .animationAdded(let layer, let animation):
                animationsAdded.append((layer, animation))
            case .animationRemoved(let layer, let keyPath):
                animationsRemoved.append((layer, keyPath))
            case .linkChanged(let layer, let property, let link):
                linkChanges.append((layer, property, link))
            }
        }

        return LayerTransactionBatch(
            contextID: context.id,
            transactionID: transactionID,
            groupID: groupID,
            groupSequence: groupSequence,
            revision: context.revision,
            completionToken: completionToken,
            created: created,
            inserted: inserted,
            removed: removed,
            detached: detached,
            propertyUpdates: properties,
            paintReplacements: paintReplacements,
            placements: placements,
            animationsAdded: animationsAdded,
            animationsRemoved: animationsRemoved,
            linkChanges: linkChanges
        )
    }

    private func requireSameContext(_ layer: Layer) throws(LayerError) {
        guard layer.context === context else {
            throw .invalidArgument(detail: "layer belongs to another context")
        }
    }

}
