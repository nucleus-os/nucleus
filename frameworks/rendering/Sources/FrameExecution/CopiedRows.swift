/// The rows of a copy, in memory a device wrote for the CPU to read. Once the
/// submission that wrote them completes, nothing changes them, and any thread
/// may read them for as long as it keeps this.
package protocol CopiedRows: AnyObject, Sendable {
    /// The bytes from the start of one row to the start of the next.
    var rowBytes: Int { get }

    /// Returns what `body` makes of the rows, the last of which ends at its last
    /// pixel. False where the device could not write them.
    func withRows(_ body: (borrowing Span<UInt8>) -> Bool) -> Bool
}

/// What became of the copies of a submission.
package struct DrawnCopies {
    /// Those that were not drawn in full. What they hold is worth nothing.
    package var failed: Set<UInt64>
    /// The rows of the others that the CPU reads, once the submission completes.
    package var rows: [UInt64: any CopiedRows]

    package init(failed: Set<UInt64> = [], rows: [UInt64: any CopiedRows] = [:]) {
        self.failed = failed
        self.rows = rows
    }
}

/// Memory that a device writes the rows of copies into, kept for later ones: an
/// output that is recorded has every frame copied. Whoever uses a `Memory`
/// holds it, the device and the readers of its rows among them, and it is free
/// once nobody else does.
package struct RowMemories<Memory: AnyObject> {
    private struct Entry {
        var memory: Memory
        let bytes: Int
        /// How many submissions in a row left it free.
        var unused = 0
    }

    private var entries: [Entry] = []

    package init() {}

    /// The bytes of all that is kept.
    package var bytes: Int { entries.reduce(0) { $0 + $1.bytes } }

    /// Memory that holds `bytes` and that nobody else uses: some that is free
    /// and not much larger, or what `make` makes with the bytes it is given. The
    /// caller holds it from here on.
    package mutating func take<Failure>(
        _ bytes: Int, make: (Int) throws(Failure) -> Memory
    ) throws(Failure) -> Memory {
        let size = (bytes + 0xffff) & ~0xffff
        for index in entries.indices
        where entries[index].bytes >= size && entries[index].bytes / 2 <= size {
            if isKnownUniquelyReferenced(&entries[index].memory) { return entries[index].memory }
        }
        let memory = try make(size)
        entries.append(Entry(memory: memory, bytes: size))
        return memory
    }

    /// Another submission was made. What many in a row had no use for goes, and
    /// all that is free goes at once when memory `isShort`.
    package mutating func settle(isShort: Bool) {
        for index in entries.indices.reversed() {
            guard isKnownUniquelyReferenced(&entries[index].memory) else {
                entries[index].unused = 0
                continue
            }
            entries[index].unused += 1
            if isShort || entries[index].unused >= CompositionRetention.heldFrames {
                entries.remove(at: index)
            }
        }
    }

    /// Keep nothing. What someone still uses goes with its last user.
    package mutating func removeAll() { entries.removeAll() }
}
