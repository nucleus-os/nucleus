#if canImport(Metal)
internal import GPUCore
internal import Synchronization

// Slots with identical indices on different devices must never alias. Only allocation
// takes an atomic ticket. Binding still uses a local comparison.
private let nextGeneration = Atomic<UInt64>(1)

private func allocateGeneration() -> UInt64 {
    let value = nextGeneration.wrappingAdd(1, ordering: .relaxed).oldValue
    precondition(value != 0, "Metal allocation identity exhausted")
    return value
}

struct Registry<Kind: GPUResourceKind, Entry> {
    private(set) var entries: [Entry?] = []
    private var generations: [UInt64] = []
    private var free: [UInt32] = []

    mutating func insert(_ entry: Entry) -> GPUHandle<Kind> {
        let generation = allocateGeneration()
        if let index = free.popLast() {
            generations[Int(index)] = generation
            entries[Int(index)] = entry
            return GPUHandle(index: index, generation: generation)
        }
        entries.append(entry)
        generations.append(generation)
        return GPUHandle(index: UInt32(entries.count - 1), generation: generation)
    }

    func contains(_ handle: GPUHandle<Kind>) -> Bool {
        let i = Int(handle.index)
        return i < entries.count && generations[i] == handle.generation && entries[i] != nil
    }

    /// The live entry behind `handle`. Traps on a dead or stale handle: binding a resource whose
    /// owner was dropped frames ago is a use-after-free.
    subscript(handle: GPUHandle<Kind>) -> Entry {
        _read {
            let i = Int(handle.index)
            precondition(
                contains(handle),
                "dead \(Kind.kind) handle \(handle.index)/\(handle.generation)")
            yield entries[i]!
        }
        _modify {
            let i = Int(handle.index)
            precondition(
                contains(handle),
                "dead \(Kind.kind) handle \(handle.index)/\(handle.generation)")
            yield &entries[i]!
        }
    }

    /// A slot with no entry yet, for a resource the device swaps itself (the surface image).
    mutating func reserve() -> GPUHandle<Kind> {
        let generation = allocateGeneration()
        entries.append(nil)
        generations.append(generation)
        return GPUHandle(index: UInt32(entries.count - 1), generation: generation)
    }

    /// Replaces the entry of a slot the device manages itself (the surface image).
    mutating func set(_ handle: GPUHandle<Kind>, _ entry: Entry?) {
        entries[Int(handle.index)] = entry
    }

    /// Removes the entry, if `index`/`generation` still name it, and frees the slot.
    mutating func remove(index: UInt32, generation: UInt64) -> Entry? {
        let i = Int(index)
        guard i < entries.count, generations[i] == generation, let entry = entries[i] else {
            return nil
        }
        entries[i] = nil
        free.append(index)
        return entry
    }

    var liveCount: Int { entries.count { $0 != nil } }
}
#endif
