// Slot storage behind handles: index + generation, with a free list. Releasing a slot bumps its
// generation, so a stale handle never reaches a reused slot's resource.

#if canImport(Metal)
internal import EngineGPU

struct Registry<Kind: GPUResourceKind, Entry> {
    private(set) var entries: [Entry?] = []
    private var generations: [UInt32] = []
    private var free: [UInt32] = []

    mutating func insert(_ entry: Entry) -> GPUHandle<Kind> {
        if let index = free.popLast() {
            entries[Int(index)] = entry
            return GPUHandle(index: index, generation: generations[Int(index)])
        }
        entries.append(entry)
        generations.append(0)
        return GPUHandle(index: UInt32(entries.count - 1), generation: 0)
    }

    /// The live entry behind `handle`. Traps on a dead or stale handle: binding a resource whose
    /// owner was dropped frames ago is a use-after-free.
    subscript(handle: GPUHandle<Kind>) -> Entry {
        _read {
            let i = Int(handle.index)
            precondition(
                i < entries.count && generations[i] == handle.generation && entries[i] != nil,
                "dead \(Kind.kind) handle \(handle.index)/\(handle.generation)")
            yield entries[i]!
        }
        _modify {
            let i = Int(handle.index)
            precondition(
                i < entries.count && generations[i] == handle.generation && entries[i] != nil,
                "dead \(Kind.kind) handle \(handle.index)/\(handle.generation)")
            yield &entries[i]!
        }
    }

    /// A slot with no entry yet, for a resource the device swaps itself (the surface image).
    mutating func reserve() -> GPUHandle<Kind> {
        entries.append(nil)
        generations.append(0)
        return GPUHandle(index: UInt32(entries.count - 1), generation: 0)
    }

    /// Replaces the entry of a slot the device manages itself (the surface image).
    mutating func set(_ handle: GPUHandle<Kind>, _ entry: Entry?) {
        entries[Int(handle.index)] = entry
    }

    /// Removes the entry, if `index`/`generation` still name it, and frees the slot.
    mutating func remove(index: UInt32, generation: UInt32) -> Entry? {
        let i = Int(index)
        guard i < entries.count, generations[i] == generation, let entry = entries[i] else {
            return nil
        }
        entries[i] = nil
        generations[i] &+= 1
        free.append(index)
        return entry
    }

    var liveCount: Int { entries.count { $0 != nil } }
}
#endif
