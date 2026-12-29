internal import NucleusComposition

package struct ContextID: RawRepresentable, Hashable, Sendable, Equatable {
    package var rawValue: UInt32

    package init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    package static let root = ContextID(rawValue: NucleusComposition.rootContextId)
    package static let shellOverlay = ContextID(rawValue: NucleusComposition.shellOverlayContextId)
    package static let compositor = ContextID(rawValue: 63)
}

/// Stack of mutation buffers used by ambient and explicit transactions.
/// The bottom of the stack is the implicit ambient buffer. Explicit
/// `Transaction { ... }` blocks push a fresh buffer on entry and pop it
/// on commit / abort. Writes always land on the topmost buffer.
@MainActor
package final class TransactionStack: ~Sendable {
    package var implicit: [LayerMutation] = []
    package var explicit: [[LayerMutation]] = []

    deinit {
        LayerMutation.releaseResourceHandles(in: implicit)
        for mutations in explicit {
            LayerMutation.releaseResourceHandles(in: mutations)
        }
    }

    package func append(_ mutation: LayerMutation) {
        mutation.retainResourceHandles()
        if explicit.isEmpty {
            implicit.append(mutation)
        } else {
            explicit[explicit.count - 1].append(mutation)
        }
    }

    package func pushExplicit() {
        explicit.append([])
    }

    package func popExplicit() -> [LayerMutation] {
        explicit.removeLast()
    }

    package func drainImplicit() -> [LayerMutation] {
        defer { implicit.removeAll() }
        return implicit
    }
}

@MainActor
package final class ActiveGroup: ~Sendable {
    package let id: UInt64
    private var nextSequence: UInt32

    package init(id: UInt64) {
        self.id = id
        self.nextSequence = 1
    }

    package func allocateSequence() -> UInt32 {
        let current = nextSequence
        nextSequence &+= 1
        if nextSequence == 0 {
            nextSequence = 1
        }
        return current
    }
}

@MainActor
package final class Context: ~Sendable {
    package let id: ContextID
    package var commitSink: any CommitSink
    package let runtimeHost: LayerRuntimeHost
    private nonisolated let lifecycleHost: LifecycleHost
    private let releasesContextOnDeinit: Bool
    package var nextLayerOrdinal: UInt32
    package var nextTransactionIDValue: UInt64
    package var revision: UInt32
    package var layers: [LayerID: Layer]
    package let transactionStack: TransactionStack
    package var activeGroup: ActiveGroup?
    /// Requests the host's next frame while the context paces its commits.
    private var frameRequest: (@MainActor () -> Void)?
    /// Batches committed since the last frame, oldest first.
    private var pendingFrameBatches: [LayerTransactionBatch] = []

    /// `commitSink` is required — there is no implicit default. Consumers that
    /// don't link a real host should pass `InMemoryCommitSink()` (the test sink
    /// that captures transactions without forwarding to C).
    private init(
        id: ContextID,
        commitSink: any CommitSink,
        releasesContextOnDeinit: Bool
    ) throws(LayerError) {
        guard id.rawValue != 0 else {
            throw .invalidArgument(detail: "context id must be explicit")
        }
        self.id = id
        self.commitSink = commitSink
        self.runtimeHost = commitSink.runtimeHost
        self.lifecycleHost = commitSink.runtimeHost.lifecycle
        self.releasesContextOnDeinit = releasesContextOnDeinit
        self.nextLayerOrdinal = 1
        self.nextTransactionIDValue = 1
        self.revision = 1
        self.layers = [:]
        self.transactionStack = TransactionStack()
        self.activeGroup = nil
    }

    package convenience init(id: ContextID, commitSink: any CommitSink) throws(LayerError) {
        try self.init(id: id, commitSink: commitSink, releasesContextOnDeinit: false)
    }

    package convenience init(commitSink: any CommitSink) throws(LayerError) {
        let allocator = commitSink.runtimeHost.operations.contextIDAllocator
        let contextID: UInt32
        do {
            contextID = try allocator.reserve()
        } catch let err {
            switch err {
            case .outOfMemory:
                throw LayerError.outOfMemory
            case .contextIDExhausted:
                throw LayerError.invalidHandle(detail: "reserve context id: id space exhausted")
            }
        }
        try self.init(
            id: ContextID(rawValue: contextID), commitSink: commitSink,
            releasesContextOnDeinit: true)
    }

    package convenience init(contextID: UInt32, commitSink: any CommitSink) throws(LayerError) {
        try self.init(id: ContextID(rawValue: contextID), commitSink: commitSink)
    }

    deinit {
        if releasesContextOnDeinit {
            lifecycleHost.contextIDAllocator.release(id.rawValue)
        }
    }

    package func makeLayer(_ descriptor: LayerDescriptor = LayerDescriptor()) -> Layer {
        let layer = Layer(context: self, id: allocateLayerID(), descriptor: descriptor)
        layers[layer.id] = layer
        return layer
    }

    package func nextTransactionID() -> UInt64 {
        let value = nextTransactionIDValue
        nextTransactionIDValue &+= 1
        precondition(nextTransactionIDValue != 0, "layer transaction id space exhausted")
        return value
    }

    package func makeLayer(id: LayerID, _ descriptor: LayerDescriptor = LayerDescriptor()) -> Layer
    {
        precondition(
            layers[id] == nil,
            "duplicate layer identity \(id.rawValue) in context \(self.id.rawValue)")
        precondition(
            UInt32(truncatingIfNeeded: id.rawValue >> 32) == self.id.rawValue,
            "explicit layer identity belongs to another context")
        let layer = Layer(context: self, id: id, descriptor: descriptor)
        layers[layer.id] = layer
        advanceLayerOrdinal(past: id)
        return layer
    }

    package func importExistingLayer(id: LayerID, _ descriptor: LayerDescriptor = LayerDescriptor())
        -> Layer
    {
        precondition(
            UInt32(truncatingIfNeeded: id.rawValue >> 32) == self.id.rawValue,
            "imported layer identity belongs to another context")
        if let layer = layers[id] {
            return layer
        }
        let layer = Layer(context: self, id: id, descriptor: descriptor)
        layers[layer.id] = layer
        advanceLayerOrdinal(past: id)
        return layer
    }

    package func modelState(for id: LayerID) -> LayerDescriptor? {
        layers[id]?.descriptor
    }

    package func transaction(_ body: (inout LayerTransaction) throws -> Void) throws {
        var transaction = LayerTransaction(context: self)
        try body(&transaction)
        try transaction.commit()
    }

    package func allocateLayerID() -> LayerID {
        let ordinal = nextLayerOrdinal
        nextLayerOrdinal &+= 1
        if nextLayerOrdinal == 0 {
            nextLayerOrdinal = 1
        }
        return LayerID(rawValue: (UInt64(id.rawValue) << 32) | UInt64(ordinal))
    }

    private func advanceLayerOrdinal(past id: LayerID) {
        let contextBits = UInt32(truncatingIfNeeded: id.rawValue >> 32)
        guard contextBits == self.id.rawValue else {
            return
        }
        let localID = UInt32(truncatingIfNeeded: id.rawValue)
        if localID >= nextLayerOrdinal {
            nextLayerOrdinal = localID &+ 1
            if nextLayerOrdinal == 0 {
                nextLayerOrdinal = 1
            }
        }
    }

    // MARK: - Frame pacing

    /// The most batches a paced context holds before handing them to its sink.
    /// A scene the platform shows nowhere gets no frames, so its commits must
    /// not accumulate without bound; nothing presents them before its next
    /// frame either way.
    package static let pendingFrameBatchLimit = 64

    /// Pace the context's commits to its host's frames, the way Core Animation
    /// flushes one transaction per update: a commit, or a mutation appended to
    /// the implicit transaction, is held and calls `requestFrame`, and
    /// `flushFrame()` hands everything held to the sink in commit order, so
    /// what changed between two frames publishes at the second.
    /// Passing `nil` stops pacing; the caller flushes what is held first.
    package func paceCommits(requestingFramesWith requestFrame: (@MainActor () -> Void)?) {
        frameRequest = requestFrame
    }

    /// Whether work waits for the next frame.
    package var hasPendingFrameCommits: Bool {
        !pendingFrameBatches.isEmpty || !transactionStack.implicit.isEmpty
    }

    /// Hand what was committed since the last frame to the sink, in commit
    /// order, followed by the implicit transaction. A batch the sink rejects
    /// drops the ones after it and throws.
    package func flushFrame() throws(LayerError) {
        let request = frameRequest
        frameRequest = nil
        defer { frameRequest = request }
        try flushHeldBatches()
        try LayerTransaction.flushImplicit(in: self)
    }

    /// A visual publication ends the wait for earlier explicit commits.
    /// Its producer rolls back provisional layers before failing callbacks.
    func submit(
        _ batch: LayerTransactionBatch, delivery: LayerTransaction.Delivery
    ) throws(LayerError) {
        if delivery == .paced, frameRequest != nil {
            pendingFrameBatches.append(batch)
            if pendingFrameBatches.count >= Self.pendingFrameBatchLimit {
                try flushHeldBatches()
            }
            requestFrameForHeldWork()
            return
        }
        try flushHeldBatches()
        do {
            try commitSink.commit(batch)
        } catch {
            if delivery == .paced { reject(batch) }
            throw error
        }
    }

    private func flushHeldBatches() throws(LayerError) {
        guard !pendingFrameBatches.isEmpty else { return }
        let batches = pendingFrameBatches
        pendingFrameBatches.removeAll(keepingCapacity: true)
        for index in batches.indices {
            do {
                try commitSink.commit(batches[index])
            } catch {
                for rejected in batches[index...] { reject(rejected) }
                throw error
            }
        }
    }

    private func reject(_ batch: LayerTransactionBatch) {
        let completions = runtimeHost.presentationCompletions
        for (_, animation) in batch.animationsAdded {
            completions.resolve(rawToken: animation.completionToken, result: .failed)
        }
        completions.resolve(rawToken: batch.completionToken, result: .failed)
    }

    /// The host coalesces requests until its frame ends, including on failure.
    package func requestFrameForHeldWork() {
        frameRequest?()
    }

    package func nextRevision() -> UInt32 {
        let current = revision
        revision &+= 1
        if revision == 0 {
            revision = 1
        }
        return current
    }

}
