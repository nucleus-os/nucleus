package import RenderModel

package struct OutputPresentationInvalidation: Sendable, Equatable {
    package var treeRevisionChanged: Bool
    var lockGenerationChanged: Bool
    var resourceGenerationChanged: Bool
    var lostDamageHistory = false

    /// Composition-time state and asynchronously resolved resources are not
    /// represented by retained layer damage. Until they carry exact dirty
    /// regions, their transition must repaint the complete composition.
    package var forceFullDamage: Bool {
        lockGenerationChanged || resourceGenerationChanged || lostDamageHistory
    }
}

/// Which decoded images a frame could draw, by the count of the context that
/// holds them. Every context counts from the start, so what an output showed
/// of an earlier one's is older than anything a later one holds.
package struct ResourceGeneration: Sendable, Comparable {
    var device: UInt64 = 0
    var images: UInt64 = 0

    package static func < (one: Self, other: Self) -> Bool {
        (one.device, one.images) < (other.device, other.images)
    }
}

/// What each output has shown of the scene, and what it still lacks.
package struct OutputPresentationLedger {
    package struct Binding: Sendable, Equatable {
        package let outputID: UInt64
        package let generation: UInt64
    }

    private var generation: UInt64 = 0

    /// A frame prepared for the display or handed to it: what it shows once
    /// accepted, and the damage it repairs, which is left to repair where the
    /// frame comes to nothing.
    struct Offer: Equatable {
        var treeRevision: UInt64
        var lockGeneration: UInt64
        var resourceGeneration: ResourceGeneration
        var damage: [UInt64: DamageState]
        var fullRepair: Bool
    }

    package struct Entry: Equatable {
        package fileprivate(set) var binding: Binding?
        var publishedRevision: UInt64 = 0
        var treeRevision: UInt64 = 0
        var lockGeneration: UInt64 = 0
        var resourceGeneration = ResourceGeneration()
        /// What changed since the frame offered last, or since the one shown
        /// when none is offered.
        package fileprivate(set) var damage: [UInt64: DamageState] = [:]
        package fileprivate(set) var fullRepair = false
        var layerCount = 0
        var offer: Offer?

        fileprivate mutating func accumulate(_ changes: [UInt64: DamageState]) {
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

    package private(set) var entries: [UInt64: Entry] = [:]

    package init() {}

    /// Publish before the readiness gate. A blocked or unscheduled
    /// binding accumulates changes until its own acknowledgement.
    package mutating func publish(_ snapshot: RenderSnapshot) {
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

    package mutating func attach(_ outputID: UInt64) {
        generation += 1
        entries[outputID] = Entry(binding: Binding(outputID: outputID, generation: generation))
    }

    package mutating func detach(_ outputID: UInt64) {
        entries[outputID] = nil
    }

    func needsTreeRevision(_ revision: UInt64, outputID: UInt64) -> Bool {
        entries[outputID, default: Entry()].treeRevision < revision
    }

    func needsLockGeneration(_ generation: UInt64, outputID: UInt64) -> Bool {
        entries[outputID, default: Entry()].lockGeneration < generation
    }

    func needsResourceGeneration(
        _ generation: ResourceGeneration,
        outputID: UInt64
    ) -> Bool {
        entries[outputID, default: Entry()].resourceGeneration < generation
    }

    package func invalidation(
        outputID: UInt64,
        treeRevision: UInt64,
        lockGeneration: UInt64,
        resourceGeneration: ResourceGeneration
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

    /// A frame of the latest publication is prepared for the binding, and
    /// takes its damage. What changes from now on is damage for the frame after
    /// it. A frame of any other revision repairs no damage this ledger can
    /// name, so its offer proves nothing.
    package mutating func offer(
        _ binding: Binding?,
        treeRevision: UInt64,
        lockGeneration: UInt64,
        resourceGeneration: ResourceGeneration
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
    package mutating func settle(_ binding: Binding?, accepted: Bool) {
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
    package func everyOutputShows(_ revision: UInt64) -> Bool {
        !entries.isEmpty && entries.values.allSatisfy { $0.treeRevision >= revision }
    }

    package mutating func removeAll() {
        entries.removeAll()
    }
}
