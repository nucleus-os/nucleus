import Testing
@testable import NucleusRenderer

@MainActor @Suite struct ClientShmImageTests {
    private final class Storage: ClientShmStorage {
        let pixels: [UInt8] = [10, 20, 30, 40, 0, 0, 0, 0, 1, 2, 3, 4, 0, 0, 0, 0]
        func withPixels<T>(_ body: (borrowing Span<UInt8>) -> T) -> T {
            let value = pixels
            return body(value.span)
        }
    }

    @Test func rejectsInvalidLayoutsBeforeStaging() {
        let owner = Storage()
        func valid(_ w: Int, _ h: Int, _ stride: Int, _ format: UInt32 = DrmFourcc.argb8888) -> Bool
        {
            ClientShmImage(width: w, height: h, stride: stride, drmFormat: format, retaining: owner)
                != nil
        }
        #expect(valid(2, 2, 8))
        #expect(valid(1, 2, 8, DrmFourcc.xrgb8888))
        #expect(!valid(0, 2, 8))
        #expect(!valid(2, 0, 8))
        #expect(!valid(2, 4, 4))
        #expect(!valid(1, 3, 8))
        #expect(!valid(2, 2, 8, .max))
        #expect(!valid(1, 2, .max))
        #expect(!valid(.max, 2, 8))
    }

    @Test func queueRetainsPaddedPixelsWithoutCopyThroughRollback() throws {
        var queue = PendingShmUploadQueue()
        weak var retained: Storage?
        do {
            let owner = Storage()
            retained = owner
            let image = try #require(
                ClientShmImage(
                    width: 1, height: 2, stride: 8,
                    drmFormat: DrmFourcc.argb8888, retaining: owner))
            #expect(image.copiedBytes == 0)
            #expect(!image.opaque)
            let replaced = queue.enqueue(PendingShmUpload(image: image, generation: 1), for: 1)
            #expect(!replaced)
        }
        #expect(queue.byteCount == 16)
        do {
            let removed = queue.remove(1)
            let staged = try #require(removed)
            #expect(retained != nil)
            #expect(staged.image.withPixels { $0[8] } == 1)
            let replaced = queue.enqueue(staged, for: 1)
            #expect(!replaced)
        }
        #expect(retained != nil)
        var source: [UInt8] = [9, 8, 7, 0]
        let next = try #require(
            ClientShmImage(
                width: 1, height: 1,
                drmFormat: DrmFourcc.xrgb8888, copiedRows: source))
        source[0] = 0
        #expect(next.opaque)
        #expect(next.copiedBytes == 4)
        #expect(next.withPixels { $0[0] } == 9)
        let replaced = queue.enqueue(PendingShmUpload(image: next, generation: 2), for: 1)
        #expect(replaced)
        #expect(retained == nil)
    }
}
