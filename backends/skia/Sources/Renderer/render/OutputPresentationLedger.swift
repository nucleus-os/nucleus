internal import RenderModel

struct OutputPresentationInvalidation: Sendable, Equatable {
    var treeRevisionChanged: Bool
    var lockGenerationChanged: Bool
    var resourceGenerationChanged: Bool
    var lostDamageHistory = false

    /// Composition-time state and asynchronously resolved resources are not
    /// represented by retained layer damage. Until they carry exact dirty
    /// regions, their transition must repaint the complete output accumulator.
    var forceFullDamage: Bool {
        lockGenerationChanged || resourceGenerationChanged || lostDamageHistory
    }
}

struct OutputPresentationLedger {
    /// The per-output render gate: an output records a frame when its tree
    /// revision changed, a composition-time transition forces it, the backend
    /// wants a present, or it has never presented.
    static func shouldRenderOutput(
        hasPendingDamage: Bool, forced: Bool, wantsPresent: Bool, needsInitialFrame: Bool
    ) -> Bool {
        hasPendingDamage || forced || wantsPresent || needsInitialFrame
    }

    struct Binding: Sendable, Equatable {
        let outputID: UInt64
        let generation: UInt64
    }

    private var generation: UInt64 = 0

    struct Entry: Equatable {
        var binding: Binding?
        var publishedRevision: UInt64 = 0
        var treeRevision: UInt64 = 0
        var lockGeneration: UInt64 = 0
        var resourceGeneration: UInt64 = 0
        var damage: [UInt64: DamageState] = [:]
        var fullRepair = false

        mutating func accumulate(_ changes: [UInt64: DamageState], layerCount: Int) {
            guard !fullRepair else { return }
            for (id, next) in changes {
                if next.flags.structure {
                    damage[id, default: DamageState()].flags.structure = true
                }
                if next.flags.content {
                    damage[id, default: DamageState()].markContent(next.localContentRect)
                }
            }
            // A stalled output keeps at most one rectangle per live
            // layer's worth of history, even across unbounded churn.
            if damage.count > layerCount {
                damage.removeAll()
                fullRepair = true
            }
        }
    }

    private(set) var entries: [UInt64: Entry] = [:]

    /// Publish before the readiness gate. A blocked or unscheduled
    /// binding accumulates changes until its own acknowledgement.
    mutating func publish(_ snapshot: RenderSnapshot) {
        for id in entries.keys {
            guard let previous = entries[id]?.publishedRevision, previous < snapshot.revision else {
                continue
            }
            if let base = snapshot.baseRevision, base > previous {
                entries[id]?.damage.removeAll()
                entries[id]?.fullRepair = true
            }
            entries[id]?.publishedRevision = snapshot.revision
            entries[id]?.accumulate(snapshot.damage, layerCount: snapshot.tree.layers.count)
        }
    }

    mutating func attach(_ outputID: UInt64) {
        generation += 1
        entries[outputID] = Entry(binding: Binding(outputID: outputID, generation: generation))
    }

    mutating func detach(_ outputID: UInt64) {
        entries[outputID] = nil
    }

    func needsTreeRevision(_ revision: UInt64, outputID: UInt64) -> Bool {
        entries[outputID, default: Entry()].treeRevision < revision
    }

    func needsLockGeneration(_ generation: UInt64, outputID: UInt64) -> Bool {
        entries[outputID, default: Entry()].lockGeneration < generation
    }

    func needsResourceGeneration(
        _ generation: UInt64,
        outputID: UInt64
    ) -> Bool {
        entries[outputID, default: Entry()].resourceGeneration < generation
    }

    func invalidation(
        outputID: UInt64,
        treeRevision: UInt64,
        lockGeneration: UInt64,
        resourceGeneration: UInt64
    ) -> OutputPresentationInvalidation {
        OutputPresentationInvalidation(
            treeRevisionChanged: needsTreeRevision(
                treeRevision, outputID: outputID),
            lockGenerationChanged: needsLockGeneration(
                lockGeneration, outputID: outputID),
            resourceGenerationChanged: needsResourceGeneration(
                resourceGeneration, outputID: outputID),
            lostDamageHistory: entries[outputID]?.fullRepair == true)
    }

    mutating func acknowledge(
        _ binding: Binding?,
        treeRevision: UInt64,
        lockGeneration: UInt64,
        resourceGeneration: UInt64
    ) {
        guard let binding, let entry = entries[binding.outputID], entry.binding == binding,
            treeRevision == entry.publishedRevision, treeRevision >= entry.treeRevision,
            lockGeneration >= entry.lockGeneration,
            resourceGeneration >= entry.resourceGeneration
        else { return }
        entries[binding.outputID] = Entry(
            binding: binding, publishedRevision: treeRevision,
            treeRevision: treeRevision,
            lockGeneration: lockGeneration,
            resourceGeneration: resourceGeneration)
    }

    /// A late retirement cannot clear newer work. Detaching the final
    /// binding provides no evidence that any output accepted the revision.
    @MainActor
    func finishPresentedRevision(_ revision: UInt64, in store: RetainedTreeStore) -> Bool {
        guard store.revision == revision, !entries.isEmpty,
            allPresented(treeRevision: revision)
        else { return false }
        store.markPresented()
        return true
    }

    func allPresented(treeRevision: UInt64) -> Bool {
        entries.values.allSatisfy { $0.treeRevision >= treeRevision }
    }

    mutating func removeAll() {
        entries.removeAll()
    }
}
