import Testing

@testable import FrameExecution

/// What a renderer's images may take, and which give way.
@Suite struct ImageStorageTests {
    /// The images that gave way, in order.
    private final class Evicted {
        var names: [String] = []
    }

    private func ledger(budget: UInt64 = 100, ceiling: UInt64 = 200) -> ImageStorage {
        ImageStorage(limits: .init(budget: budget, ceiling: ceiling))
    }

    /// Everything recorded is submitted as `serial`, and the device finishes
    /// it.
    private func run(_ storage: ImageStorage, _ serial: UInt64) {
        storage.settle(submitted: serial)
        storage.finished(through: serial)
    }

    @Test func scratchSamplingUsesTheSameDimensionsAsAFreshDraw() throws {
        let storage = ledger(budget: 1 << 20, ceiling: 2 << 20)
        var pool = KeptImages<CompositionFormat, Int>()
        var made: [CompositionFormat] = []
        func take(_ width: Int32, _ height: Int32) throws -> Int {
            let requested = CompositionFormat(width: width, height: height, range: .standard)
            let image = pool.scratch(requested, longestSide: 4096, in: storage) { size in
                made.append(size)
                return .made(made.count)
            }
            return try #require(image)
        }
        let large = try take(301, 234)
        pool.settle(submitted: true, isShort: false)
        run(storage, 1)
        let small = try take(163, 149)
        #expect(small != large)
        #expect(made[small - 1] == CompositionFormat(width: 192, height: 192, range: .standard))
        pool.settle(submitted: true, isShort: false)
        run(storage, 2)
        #expect(try take(170, 160) == small)
        #expect(try take(170, 160) != small)
        pool.settle(submitted: true, isShort: true)
        run(storage, 3)
        #expect(storage.heldBytes == 2 * 192 * 192 * 4)
    }

    @Test func anImageTakesItsBytesUntilItsLastReaderFinishes() throws {
        let storage = ledger()
        let image = try #require(storage.admit(.painting, bytes: 40, need: .required))
        storage.settle(submitted: 1)
        storage.read(image)
        storage.release(image)
        // The recording that reads it is not submitted yet.
        #expect(storage.heldBytes == 0 && storage.retiringBytes == 40)
        storage.finished(through: 1)
        #expect(storage.retiringBytes == 40)
        storage.settle(submitted: 2)
        #expect(storage.bytes(of: .painting) == 40)
        storage.finished(through: 2)
        #expect(storage.takenBytes == 0)
        #expect(storage.peakBytes == 40)
    }

    @Test func aDiscardedRecordingReadsNothing() throws {
        let storage = ledger()
        let image = try #require(storage.admit(.painting, bytes: 40, need: .required))
        storage.release(image)
        #expect(storage.takenBytes == 40)
        storage.settle(submitted: nil)
        #expect(storage.takenBytes == 0)
    }

    @Test func aReplacementOverlapsTheImageStillBeingRead() throws {
        let storage = ledger(budget: 100, ceiling: 100)
        let old = try #require(storage.admit(.composition, bytes: 60, need: .required))
        storage.settle(submitted: 1)
        storage.release(old)
        #expect(storage.admit(.composition, bytes: 60, need: .required) == nil)
        #expect(storage.refusals == 1)
        storage.finished(through: 1)
        #expect(storage.admit(.composition, bytes: 60, need: .required) != nil)
    }

    @Test func aSpareCompositionKeepsItsChargeAndLastReader() throws {
        let storage = ledger()
        let image = try #require(storage.admit(.composition, bytes: 60, need: .required))
        let evicted = Evicted()
        func park() -> Bool {
            storage.setAside(image) { _ in evicted.names.append("spare") }
        }
        #expect(!park())
        storage.settle(submitted: 1)
        storage.read(image)
        storage.settle(submitted: 2)
        #expect(park())
        storage.finished(through: 1)
        storage.relieve()
        #expect(storage.bytes(of: .spare) == 60 && storage.bytes(of: .composition) == 0)
        #expect(!storage.reclaim(image))
        storage.finished(through: 2)
        #expect(storage.reclaim(image))
        #expect(!storage.reclaim(image))
        storage.read(image)
        run(storage, 3)
        storage.relieve()
        #expect(evicted.names.isEmpty && storage.bytes(of: .composition) == 60)
        #expect(storage.peakBytes == 60 && storage.takenImages == 1)
        #expect(park())
        storage.relieve()
        #expect(evicted.names == ["spare"] && !storage.reclaim(image))
        #expect(storage.takenBytes == 0)
    }

    @Test func droppingABusySpareStillWaitsForCompletion() throws {
        let storage = ledger()
        let image = try #require(storage.admit(.composition, bytes: 60, need: .required))
        storage.settle(submitted: 1)
        #expect(storage.setAside(image) { _ in Issue.record("busy spare evicted") })
        storage.release(image)
        #expect(storage.retiringBytes == 60 && storage.heldBytes == 0)
        storage.finished(through: 1)
        #expect(storage.takenBytes == 0)
    }

    @Test func whatIsCheapToDrawAgainGivesWayFirst() throws {
        let storage = ledger()
        let evicted = Evicted()
        for (name, use) in [("painting", .painting), ("group", .group), ("spare", .spare)]
            as [(String, ImageStorage.Use)]
        {
            _ = try #require(
                storage.admit(use, bytes: 30, need: .required) { _ in evicted.names.append(name) })
        }
        run(storage, 1)
        for _ in 0..<3 { _ = try #require(storage.admit(.snapshot, bytes: 30, need: .required)) }
        #expect(evicted.names == ["spare", "group", "painting"])
        #expect(storage.evictions == 3)
    }

    @Test func amongEqualsTheOneReadLongestAgoGivesWay() throws {
        let storage = ledger()
        let evicted = Evicted()
        var leases: [ImageStorage.Lease] = []
        for name in ["a", "b", "c"] {
            leases.append(
                try #require(
                    storage.admit(.painting, bytes: 30, need: .required) { _ in
                        evicted.names.append(name)
                    }))
        }
        run(storage, 1)
        storage.read(leases[0])
        run(storage, 2)
        _ = storage.admit(.snapshot, bytes: 40, need: .required)
        #expect(evicted.names == ["b"])
    }

    /// Dear as it is, a painting nobody reads does not outlast the stacks that
    /// come and go forever.
    @Test func whatNothingReadsGivesWayInTheEnd() throws {
        let storage = ledger()
        let evicted = Evicted()
        _ = try #require(
            storage.admit(.painting, bytes: 30, need: .required) { _ in
                evicted.names.append("painting")
            })
        run(storage, 1)
        var serial: UInt64 = 1
        while !evicted.names.contains("painting"), serial < 50 {
            serial += 1
            _ = try #require(storage.admit(.group, bytes: 60, need: .required))
            run(storage, serial)
        }
        #expect(evicted.names == ["painting"])
    }

    @Test func nothingARecordingOrTheDeviceReadsGivesWay() throws {
        let storage = ledger(budget: 100, ceiling: 100)
        let evicted = Evicted()
        let image = try #require(
            storage.admit(.painting, bytes: 80, need: .required) { _ in
                evicted.names.append("image")
            })
        // Being recorded, then in flight, then recorded once more.
        #expect(storage.admit(.painting, bytes: 40, need: .required) == nil)
        storage.settle(submitted: 1)
        #expect(storage.admit(.painting, bytes: 40, need: .required) == nil)
        storage.finished(through: 1)
        storage.read(image)
        #expect(storage.admit(.painting, bytes: 40, need: .required) == nil)
        storage.relieve()
        #expect(evicted.names.isEmpty && storage.heldBytes == 80)
        storage.settle(submitted: nil)
        #expect(storage.admit(.painting, bytes: 40, need: .required) != nil)
        #expect(evicted.names == ["image"])
    }

    @Test func onlyWhatAFrameNeedsGoesBeyondTheBudget() throws {
        let storage = ledger()
        _ = try #require(storage.admit(.composition, bytes: 90, need: .required))
        #expect(storage.admit(.group, bytes: 20, need: .optional) == nil)
        #expect(storage.admit(.painting, bytes: 110, need: .required) != nil)
        #expect(storage.takenBytes == 200)
        #expect(storage.admit(.painting, bytes: 1, need: .required) == nil)
    }

    /// A request there can be no room for costs nobody an image.
    @Test func aRefusedImageEvictsNothing() throws {
        let storage = ledger()
        let evicted = Evicted()
        _ = try #require(
            storage.admit(.painting, bytes: 50, need: .required) { _ in
                evicted.names.append("painting")
            })
        _ = try #require(storage.admit(.snapshot, bytes: 50, need: .optional))
        run(storage, 1)
        #expect(storage.admit(.group, bytes: 60, need: .optional) == nil)
        #expect(storage.admit(.composition, bytes: 201, need: .required) == nil)
        #expect(storage.admit(.composition, bytes: .max, need: .required) == nil)
        #expect(evicted.names.isEmpty && storage.heldBytes == 100)
    }

    @Test func aShortSystemGetsBackAllThatCanBeDrawnAgain() throws {
        let storage = ledger()
        for use in ImageStorage.Use.allCases {
            _ = try #require(storage.admit(use, bytes: 10, need: .required))
        }
        run(storage, 1)
        storage.relieve()
        for use in ImageStorage.Use.allCases {
            #expect(storage.bytes(of: use) == (use.rebuildCost == nil ? 10 : 0), "\(use)")
        }
    }

    /// An image that never fits is as good as one the device cannot make. One
    /// that finds no room now is worth asking for again.
    @Test func onlyAnImageThatNeverFitsIsUnsupported() throws {
        let storage = ledger(budget: 100, ceiling: 100)
        func make(_ bytes: UInt64) -> MadeImage<Bool> {
            storage.make(.painting, bytes: bytes, need: .required) { .made(true) }
                .map { $0.image }
        }
        guard case .unsupported = make(101), case .made = make(60), case .unavailable = make(60)
        else {
            Issue.record("an outcome of another image")
            return
        }
        run(storage, 1)
        guard case .made = make(60) else {
            Issue.record("no room once the device finished")
            return
        }
        #expect(storage.evictions == 1 && storage.refusals == 2 && storage.shortages == 1)
    }

    /// Something needed found no room, so what only saves work goes for a
    /// while. What never fits says nothing of how much room there is.
    @Test func theLedgerRunsShortForAWhile() throws {
        let storage = ledger(budget: 100, ceiling: 100)
        #expect(storage.admit(.painting, bytes: 101, need: .required) == nil)
        #expect(!storage.isShort)
        _ = try #require(storage.admit(.composition, bytes: 90, need: .required))
        #expect(storage.admit(.group, bytes: 20, need: .optional) == nil)
        #expect(!storage.isShort)
        #expect(storage.admit(.painting, bytes: 20, need: .required) == nil)
        #expect(storage.isShort && storage.shortages == 1)
        storage.settle(submitted: nil)
        var recordings: UInt64 = 0
        while storage.isShort, recordings < 1000 {
            recordings += 1
            run(storage, recordings)
        }
        #expect(recordings > 1 && recordings < 1000)
    }

    /// Other programs can take what the limits leave. A device without memory
    /// gets back all that nothing reads, once the recording is settled.
    @Test func aDeviceWithoutMemoryGetsBackWhatNothingReads() throws {
        let storage = ledger()
        let evicted = Evicted()
        for name in ["idle", "read"] {
            let made = storage.make(
                .painting, bytes: 10, need: .required, evict: { _ in evicted.names.append(name) }
            ) { .made(name) }
            guard case .made(let made) = made else {
                Issue.record("no room")
                return
            }
            #expect(made.image == name)
        }
        run(storage, 1)
        let read = try #require(storage.admit(.painting, bytes: 10, need: .required))
        let refused = storage.make(.painting, bytes: 10, need: .required) {
            MadeImage<String>.unavailable
        }
        guard case .unavailable = refused else {
            Issue.record("an image out of nothing")
            return
        }
        #expect(storage.isShort && evicted.names.isEmpty)
        storage.settle(submitted: 2)
        #expect(evicted.names.sorted() == ["idle", "read"])
        #expect(storage.heldBytes == 10 && storage.retiringBytes == 0)
        storage.release(read)
        // It is over once settled.
        _ = try #require(storage.admit(.painting, bytes: 10, need: .required))
        run(storage, 3)
        #expect(storage.heldBytes == 10)
    }

    /// A spare image takes only what is left over, and is the first to go.
    @Test func aSpareImageNeverCostsAnotherItsPlace() throws {
        let storage = ledger()
        let evicted = Evicted()
        func keep(_ bytes: UInt64) -> ImageStorage.Lease? {
            storage.keep(.spare, bytes: bytes) { _ in evicted.names.append("spare") }
        }
        _ = try #require(
            storage.admit(.group, bytes: 40, need: .required) { _ in
                evicted.names.append("group")
            })
        run(storage, 1)
        #expect(keep(70) == nil && keep(.max) == nil)
        let reused = try #require(keep(30))
        #expect(storage.bytes(of: .spare) == 30)
        // Nothing reads it, so its place is free at once.
        storage.release(reused)
        #expect(storage.takenBytes == 40)

        _ = try #require(keep(30))
        _ = try #require(storage.admit(.painting, bytes: 60, need: .required))
        #expect(evicted.names == ["spare"])
        #expect(storage.refusals == 0)

        // While the ledger runs short, nothing is spared.
        run(storage, 2)
        #expect(storage.admit(.composition, bytes: 200, need: .required) != nil)
        #expect(storage.admit(.composition, bytes: 10, need: .required) == nil)
        run(storage, 3)
        storage.relieve()
        #expect(storage.isShort && keep(0) == nil)
    }

    /// A device has only so many allocations, so there are only so many images,
    /// with those it still reads, however little memory they take.
    @Test func thereAreOnlySoManyImages() throws {
        let storage = ImageStorage(limits: .init(budget: 100, ceiling: 200, images: 3))
        let evicted = Evicted()
        func admit(_ name: String, _ use: ImageStorage.Use = .painting) -> ImageStorage.Lease? {
            storage.admit(use, bytes: 1, need: .required) { _ in evicted.names.append(name) }
        }
        let first = try #require(admit("a"))
        _ = try #require(admit("b"))
        _ = try #require(admit("c", .snapshot))
        // The recording being made needs all three.
        #expect(admit("d") == nil)
        #expect(storage.isShort && storage.refusals == 1 && evicted.names.isEmpty)
        run(storage, 1)
        storage.read(first)
        _ = try #require(admit("d"))
        #expect(evicted.names == ["b"] && storage.takenImages == 3)

        // One that was let go of counts until the device has finished with it.
        storage.release(first)
        #expect(storage.takenImages == 3 && admit("e") == nil)
        run(storage, 2)
        #expect(storage.takenImages == 2)
        _ = try #require(admit("e"))
        #expect(evicted.names == ["b"])

        // Nor is a spare one kept beyond them.
        var recordings: UInt64 = 2
        while storage.isShort {
            recordings += 1
            run(storage, recordings)
        }
        #expect(storage.keep(.spare, bytes: 1) { _ in } == nil)
    }

    @Test func aHoldGoesWithItsLastOwner() throws {
        let storage = ledger()
        var hold: ImageStorage.Hold? = ImageStorage.Hold(
            try #require(storage.admit(.table, bytes: 10, need: .required)), in: storage)
        run(storage, 1)
        hold?.read()
        hold = nil
        #expect(storage.heldBytes == 0 && storage.retiringBytes == 10)
        run(storage, 2)
        #expect(storage.takenBytes == 0)
    }

    @Test func limitsFollowTheDevice() {
        for gigabytes: UInt64 in [0, 1, 2, 4, 8, 24, 128] {
            let limits = ImageStorage.Limits(deviceBytes: gigabytes << 30)
            #expect(limits.budget >= 256 << 20 && limits.budget <= 1 << 30)
            #expect(limits.ceiling >= limits.budget)
            #expect(limits.ceiling <= max(gigabytes << 29, 256 << 20))
        }
        // The fewest allocations that Vulkan lets a device have.
        #expect(ImageStorage.Limits(deviceBytes: 0, allocations: 4096).images == 2048)
    }
}
