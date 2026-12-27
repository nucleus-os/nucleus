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

    @Test func whatIsCheapToDrawAgainGivesWayFirst() throws {
        let storage = ledger()
        let evicted = Evicted()
        for (name, use) in [("shadow", .shadow), ("painting", .painting), ("group", .group)]
            as [(String, ImageStorage.Use)]
        {
            _ = try #require(
                storage.admit(use, bytes: 30, need: .required) { _ in evicted.names.append(name) })
        }
        run(storage, 1)
        for _ in 0..<3 { _ = try #require(storage.admit(.snapshot, bytes: 30, need: .required)) }
        #expect(evicted.names == ["group", "painting", "shadow"])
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

    /// Dear as it is, a shadow nobody reads does not outlast the paintings
    /// that come and go forever.
    @Test func whatNothingReadsGivesWayInTheEnd() throws {
        let storage = ledger()
        let evicted = Evicted()
        _ = try #require(
            storage.admit(.shadow, bytes: 30, need: .required) { _ in
                evicted.names.append("shadow")
            })
        run(storage, 1)
        var serial: UInt64 = 1
        while !evicted.names.contains("shadow"), serial < 50 {
            serial += 1
            _ = try #require(storage.admit(.painting, bytes: 60, need: .required))
            run(storage, serial)
        }
        #expect(evicted.names == ["shadow"])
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
        #expect(storage.heldBytes == 30)
        #expect(storage.bytes(of: .composition) == 10)
        #expect(storage.bytes(of: .snapshot) == 10)
        #expect(storage.bytes(of: .picture) == 10)
    }

    @Test func limitsFollowTheDevice() {
        for gigabytes: UInt64 in [0, 1, 2, 4, 8, 24, 128] {
            let limits = ImageStorage.Limits(deviceBytes: gigabytes << 30)
            #expect(limits.budget >= 256 << 20 && limits.budget <= 1 << 30)
            #expect(limits.ceiling >= limits.budget)
            #expect(limits.ceiling <= max(gigabytes << 29, 256 << 20))
        }
    }
}
