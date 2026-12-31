package import RenderModel

/// GPU-independent generation state and targeted invalidation graph.
package struct ImageResidencyLedger {
    struct Entry: Sendable, Equatable {
        var source: ImageSource
        var phase: ImageResourcePhase
        var version: UInt64
        var outputConsumers: Set<UInt64>
    }

    private(set) var entries: [UInt64: Entry] = [:]
    private(set) var outputRevisions: [UInt64: UInt64] = [:]
    private var nextVersion: UInt64 = 1

    package init() {}

    @discardableResult
    package mutating func registerNew(handle: UInt64, source: ImageSource) -> Bool {
        guard handle != 0, entries[handle] == nil else { return false }
        entries[handle] = Entry(
            source: source,
            phase: .registered(generation: 1),
            version: allocateVersion(),
            outputConsumers: [])
        return true
    }

    package mutating func consume(handle: UInt64, outputID: UInt64) {
        guard entries[handle] != nil else { return }
        entries[handle]!.outputConsumers.insert(outputID)
    }

    package func source(for handle: UInt64) -> ImageSource? {
        entries[handle]?.source
    }

    package func phase(for handle: UInt64) -> ImageResourcePhase? {
        entries[handle]?.phase
    }

    package func failure(for handle: UInt64) -> ImageDecodeFailure? {
        guard case .failed(_, let reason) = entries[handle]?.phase
        else { return nil }
        return reason
    }

    package func consumers(of handles: some Sequence<UInt64>) -> Set<UInt64> {
        var result = Set<UInt64>()
        for handle in handles {
            if let entry = entries[handle] { result.formUnion(entry.outputConsumers) }
        }
        return result
    }

    package func outputRevision(_ outputID: UInt64) -> UInt64 {
        outputRevisions[outputID] ?? 0
    }

    package func dependencies(for handles: [UInt64]) -> PaintImageDependencies {
        PaintImageDependencies(
            versions: handles.map { handle in
                guard let entry = entries[handle] else {
                    return ImageDependencyVersion(
                        handle: handle,
                        version: 0,
                        phase: .registered(generation: 0))
                }
                return ImageDependencyVersion(
                    handle: handle,
                    version: entry.version,
                    phase: entry.phase)
            })
    }

    @discardableResult
    package mutating func beginDecoding(handle: UInt64, generation: UInt64) -> Bool {
        guard entries[handle]?.phase == .registered(generation: generation) else { return false }
        entries[handle]!.phase = .decoding(generation: generation)
        return true
    }

    @discardableResult
    package mutating func finishReady(handle: UInt64, generation: UInt64) -> Set<UInt64> {
        guard entries[handle]?.phase == .decoding(generation: generation) else { return [] }
        entries[handle]!.phase = .ready(generation: generation)
        return invalidateConsumers(handle)
    }

    /// The upload that made `handle` ready never ran, so the image is decoded
    /// but not resident: it awaits its upload again, and what drew it redraws.
    @discardableResult
    package mutating func returnToDecoding(handle: UInt64, generation: UInt64) -> Set<UInt64> {
        guard entries[handle]?.phase == .ready(generation: generation) else { return [] }
        entries[handle]!.phase = .decoding(generation: generation)
        return invalidateConsumers(handle)
    }

    @discardableResult
    package mutating func finishFailed(
        handle: UInt64, generation: UInt64, reason: ImageDecodeFailure
    ) -> Set<UInt64> {
        guard entries[handle]?.phase == .decoding(generation: generation) else { return [] }
        entries[handle]!.phase = .failed(generation: generation, reason: reason)
        return invalidateConsumers(handle)
    }

    @discardableResult
    package mutating func failCurrent(
        handle: UInt64, reason: ImageDecodeFailure
    ) -> Set<UInt64> {
        guard let phase = entries[handle]?.phase else { return [] }
        entries[handle]!.phase = .failed(generation: phase.generation, reason: reason)
        return invalidateConsumers(handle)
    }

    @discardableResult
    package mutating func retry(_ handle: UInt64) -> UInt64? {
        guard let entry = entries[handle] else { return nil }
        let generation = nextGeneration(after: entry.phase.generation)
        entries[handle]!.phase = .registered(generation: generation)
        invalidateConsumers(handle)
        return generation
    }

    @discardableResult
    package mutating func replace(_ handle: UInt64, with source: ImageSource) -> UInt64? {
        guard let entry = entries[handle] else { return nil }
        let generation = nextGeneration(after: entry.phase.generation)
        entries[handle]!.source = source
        entries[handle]!.phase = .registered(generation: generation)
        invalidateConsumers(handle)
        return generation
    }

    @discardableResult
    package mutating func evict(_ handle: UInt64) -> Set<UInt64> {
        guard let entry = entries.removeValue(forKey: handle)
        else { return [] }
        let revision = allocateVersion()
        for outputID in entry.outputConsumers {
            outputRevisions[outputID] = revision
        }
        return entry.outputConsumers
    }

    package mutating func removeAll() {
        entries.removeAll()
        outputRevisions.removeAll()
    }

    @discardableResult
    private mutating func invalidateConsumers(_ handle: UInt64) -> Set<UInt64> {
        guard entries[handle] != nil else { return [] }
        let revision = allocateVersion()
        entries[handle]!.version = revision
        let consumers = entries[handle]!.outputConsumers
        for outputID in consumers {
            outputRevisions[outputID] = revision
        }
        return consumers
    }

    private func nextGeneration(after generation: UInt64) -> UInt64 {
        let next = generation &+ 1
        precondition(next != 0, "image resource generation exhausted")
        return next
    }

    private mutating func allocateVersion() -> UInt64 {
        let version = nextVersion
        nextVersion &+= 1
        precondition(nextVersion != 0, "image resource version exhausted")
        return version
    }
}
