import BitmeadowGraphics
import Testing

@testable import FrameExecution
@testable import Renderer

/// The copies kept of what clients showed.
@Suite struct SnapshotImagesTests {
    private final class Picture {}
    private static let format = CompositionFormat(width: 32, height: 16, range: .extended)

    /// A copy takes memory for as long as it is named, and then until the
    /// device is done with it.
    @Test func aCopyIsHeldUntilItIsReleased() throws {
        let storage = ImageStorage(limits: .init(deviceBytes: 0))
        let snapshots = SnapshotImages(storage: storage)
        let picture = Picture()
        let (name, image) = try #require(snapshots.make(Self.format) { .made(picture) })
        #expect(image === picture && snapshots.image(name) === picture)
        #expect(snapshots.range(of: name) == .extended)
        #expect(storage.bytes(of: .snapshot) == Self.format.bytes)
        storage.settle(submitted: 1)

        snapshots.release(name)
        #expect(snapshots.image(name) == nil && snapshots.count == 0)
        #expect(storage.takenBytes == Self.format.bytes)
        storage.finished(through: 1)
        #expect(storage.takenBytes == 0)

        // A late release finds nothing else.
        let next = try #require(snapshots.make(Self.format) { .made(picture) })
        #expect(next.name != name)
        snapshots.release(name)
        #expect(snapshots.image(next.name) === picture)
    }

    @Test func noCopyIsMadeWithoutRoom() {
        let storage = ImageStorage(limits: .init(budget: 1024, ceiling: 1 << 20))
        let snapshots = SnapshotImages(storage: storage)
        let copy = snapshots.make(Self.format) {
            Issue.record("an image was made without room")
            return .made(Picture())
        }
        #expect(copy == nil)
        #expect(snapshots.count == 0 && storage.takenBytes == 0)
    }
}
