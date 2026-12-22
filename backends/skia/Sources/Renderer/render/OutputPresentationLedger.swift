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

    /// A frame handed to the display: what it shows once accepted, and the
    /// damage it repairs, which a refusal leaves to repair.
    struct Offer: Equatable {
        var treeRevision: UInt64
        var lockGeneration: UInt64
        var resourceGeneration: UInt64
        var damage: [UInt64: DamageState]
        var fullRepair: Bool
    }

    struct Entry: Equatable {
        var binding: Binding?
        var publishedRevision: UInt64 = 0
        var treeRevision: UInt64 = 0
        var lockGeneration: UInt64 = 0
        var resourceGeneration: UInt64 = 0
        /// What changed since the frame offered last, or since the one shown
        /// when none is offered.
        var damage: [UInt64: DamageState] = [:]
        var fullRepair = false
        var layerCount = 0
        var offer: Offer?

        mutating func accumulate(_ changes: [UInt64: DamageState]) {
            guard !fullRepair else { return }
            for (id, next) in changes {
                if next.flags.structure {
                    damage[id, default: DamageState()].flags.structure = true
                }
                if next.flags.content {
                    damage[id, default: DamageState()].markContent(
                        next.localContentRects, from: next.paintings)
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
            entries[id]?.layerCount = snapshot.tree.layers.count
            entries[id]?.accumulate(snapshot.damage)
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

    /// The binding already shows these revisions: no frame needs to.
    mutating func acknowledge(
        _ binding: Binding?,
        treeRevision: UInt64,
        lockGeneration: UInt64,
        resourceGeneration: UInt64
    ) {
        offer(
            binding, treeRevision: treeRevision, lockGeneration: lockGeneration,
            resourceGeneration: resourceGeneration)
        settle(binding, accepted: true)
    }

    /// A frame of the latest publication goes to the binding's display. What
    /// changes from now on is damage for the frame after it. A frame of any
    /// other revision repairs no damage this ledger can name, so its offer
    /// proves nothing.
    mutating func offer(
        _ binding: Binding?,
        treeRevision: UInt64,
        lockGeneration: UInt64,
        resourceGeneration: UInt64
    ) {
        guard let binding, var entry = entries[binding.outputID], entry.binding == binding,
            entry.offer == nil,
            treeRevision == entry.publishedRevision, treeRevision >= entry.treeRevision,
            lockGeneration >= entry.lockGeneration,
            resourceGeneration >= entry.resourceGeneration
        else { return }
        entry.offer = Offer(
            treeRevision: treeRevision, lockGeneration: lockGeneration,
            resourceGeneration: resourceGeneration, damage: entry.damage,
            fullRepair: entry.fullRepair)
        entry.damage = [:]
        entry.fullRepair = false
        entries[binding.outputID] = entry
    }

    /// The display's answer to the binding's offered frame. An accepted frame
    /// repaired its damage; a refused one leaves it beside what changed since.
    mutating func settle(_ binding: Binding?, accepted: Bool) {
        guard let binding, var entry = entries[binding.outputID], entry.binding == binding,
            let offer = entry.offer
        else { return }
        entry.offer = nil
        if accepted {
            entry.treeRevision = offer.treeRevision
            entry.lockGeneration = offer.lockGeneration
            entry.resourceGeneration = offer.resourceGeneration
        } else if offer.fullRepair || entry.fullRepair {
            entry.damage = [:]
            entry.fullRepair = true
        } else {
            // What changed since comes after what the frame would have shown.
            let since = entry.damage
            entry.damage = offer.damage
            entry.accumulate(since)
        }
        entries[binding.outputID] = entry
    }

    /// Detaching the final binding provides no evidence that any output
    /// accepted `revision`.
    func everyOutputShows(_ revision: UInt64) -> Bool {
        !entries.isEmpty && entries.values.allSatisfy { $0.treeRevision >= revision }
    }

    mutating func removeAll() {
        entries.removeAll()
    }
}
