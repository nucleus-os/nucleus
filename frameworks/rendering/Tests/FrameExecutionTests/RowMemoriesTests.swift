import Testing

@testable import FrameExecution

/// Memory that copied rows are read from is used again once nobody holds it,
/// and goes when nobody has needed it for a while.
@Suite struct RowMemoriesTests {
    private final class Memory {
        let bytes: Int
        init(_ bytes: Int) { self.bytes = bytes }
    }

    private struct Refused: Error {}

    @Test func memoryIsUsedAgainOnlyOnceNobodyHoldsIt() {
        var memories = RowMemories<Memory>()
        var made = 0
        func take(_ bytes: Int) -> Memory {
            memories.take(bytes) {
                made += 1
                return Memory($0)
            }
        }
        var first: Memory? = take(100_000)
        #expect((first?.bytes ?? 0) >= 100_000)
        let second = take(100_000)
        #expect(second !== first && made == 2)
        // A submission that has not finished holds what it copies into.
        memories.settle(isShort: false)
        #expect(take(100_000) !== second)
        #expect(made == 3)

        let name = first.map(ObjectIdentifier.init)
        first = nil
        #expect(ObjectIdentifier(take(90_000)) == name)
        #expect(made == 3)
        withExtendedLifetime(second) {}
    }

    @Test func aSmallCopyLeavesMuchLargerMemoryAlone() {
        var memories = RowMemories<Memory>()
        let large = memories.take(8 << 20) { Memory($0) }.bytes
        let small = memories.take(1 << 20) { Memory($0) }.bytes
        #expect(small < large / 2)
        #expect(memories.bytes == large + small)
    }

    @Test func memoryNobodyNeedsGoes() {
        var memories = RowMemories<Memory>()
        let held = memories.take(1 << 20) { Memory($0) }
        _ = memories.take(1 << 20) { Memory($0) }
        #expect(memories.bytes == 2 * held.bytes)
        for _ in 1..<CompositionRetention.heldFrames { memories.settle(isShort: false) }
        #expect(memories.bytes == 2 * held.bytes)
        memories.settle(isShort: false)
        #expect(memories.bytes == held.bytes)

        _ = memories.take(4 << 20) { Memory($0) }
        #expect(memories.bytes > held.bytes)
        memories.settle(isShort: true)
        #expect(memories.bytes == held.bytes, "a shortage took what is held or left what is free")
    }

    @Test func memoryThatCannotBeMadeIsNotKept() {
        var memories = RowMemories<Memory>()
        #expect(throws: Refused.self) {
            try memories.take(1) { (_: Int) throws(Refused) -> Memory in throw Refused() }
        }
        #expect(memories.bytes == 0)
    }
}
