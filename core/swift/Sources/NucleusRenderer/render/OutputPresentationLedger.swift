struct OutputPresentationInvalidation: Sendable, Equatable {
    var treeRevisionChanged: Bool
    var lockGenerationChanged: Bool
    var resourceGenerationChanged: Bool

    /// Composition-time state and asynchronously resolved resources are not
    /// represented by retained layer damage. Until they carry exact dirty
    /// regions, their transition must repaint the complete output accumulator.
    var forceFullDamage: Bool {
        lockGenerationChanged || resourceGenerationChanged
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

    struct Entry: Equatable {
        var treeRevision: UInt64 = 0
        var lockGeneration: UInt64 = 0
        var resourceGeneration: UInt64 = 0
    }

    private(set) var entries: [UInt64: Entry] = [:]

    mutating func attach(_ outputID: UInt64) {
        entries[outputID] = Entry()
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
                resourceGeneration, outputID: outputID))
    }

    mutating func acknowledge(
        _ outputID: UInt64,
        treeRevision: UInt64,
        lockGeneration: UInt64,
        resourceGeneration: UInt64
    ) {
        entries[outputID] = Entry(
            treeRevision: treeRevision,
            lockGeneration: lockGeneration,
            resourceGeneration: resourceGeneration)
    }

    func allPresented(_ outputIDs: [UInt64], treeRevision: UInt64) -> Bool {
        outputIDs.allSatisfy {
            !needsTreeRevision(treeRevision, outputID: $0)
        }
    }

    mutating func removeAll() {
        entries.removeAll()
    }
}
