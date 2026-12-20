import Testing

@testable import RendererVulkan

private final class Buffer {}

private final class Import: ClientImport {
    weak var buffer: AnyObject?
    let client: UInt64

    init(_ buffer: Buffer, client: UInt64) {
        self.buffer = buffer
        self.client = client
    }
}

/// The device keeps an import for each live buffer between its attachments,
/// within each client's limit and the device's.
@Suite struct ClientImportCacheTests {
    @Test func aBufferTakesOnlyItsOwnImport() {
        var cache = ClientImportCache<Import>(clientLimit: 4, deviceLimit: 8)
        let first = Buffer()
        let second = Buffer()
        let kept = Import(first, client: 1)
        #expect(cache.keep(kept) == 0)
        #expect(cache.take(second) == nil)
        #expect(cache.take(first) === kept)
        // An attachment holds the import until it retires.
        #expect(cache.take(first) == nil)
    }

    /// Two surfaces can show one buffer at once, each with an import of its
    /// own; the buffer keeps one of them.
    @Test func aBufferKeepsOneImport() {
        var cache = ClientImportCache<Import>(clientLimit: 4, deviceLimit: 8)
        let buffer = Buffer()
        let first = Import(buffer, client: 1)
        #expect(cache.keep(first) == 0)
        #expect(cache.keep(Import(buffer, client: 1)) == 0)
        #expect(cache.imports.count == 1)
        #expect(cache.take(buffer) === first)
    }

    @Test func aClientOverItsLimitLosesItsOwnLeastRecentlyUsedImport() throws {
        var cache = ClientImportCache<Import>(clientLimit: 2, deviceLimit: 8)
        let buffers = (0..<4).map { _ in Buffer() }
        let other = Import(buffers[0], client: 2)
        #expect(cache.keep(other) == 0)
        #expect(cache.keep(Import(buffers[1], client: 1)) == 0)
        #expect(cache.keep(Import(buffers[2], client: 1)) == 0)
        // Reusing the oldest makes it the newest.
        let taken = cache.take(buffers[1])
        let reused = try #require(taken)
        #expect(cache.keep(reused) == 0)
        #expect(cache.keep(Import(buffers[3], client: 1)) == 1)
        #expect(cache.take(buffers[2]) == nil)
        #expect(cache.take(buffers[1]) === reused)
        #expect(cache.take(buffers[0]) === other)
    }

    @Test func theDeviceOverItsLimitLosesTheLeastRecentlyUsedImportOfAnyClient() {
        var cache = ClientImportCache<Import>(clientLimit: 2, deviceLimit: 3)
        let buffers = (0..<4).map { _ in Buffer() }
        for (index, buffer) in buffers.prefix(3).enumerated() {
            #expect(cache.keep(Import(buffer, client: UInt64(index))) == 0)
        }
        #expect(cache.keep(Import(buffers[3], client: 3)) == 1)
        #expect(cache.take(buffers[0]) == nil)
        #expect(cache.imports.count == 3)
    }

    @Test func aDestroyedBufferLeavesNoImport() {
        var cache = ClientImportCache<Import>(clientLimit: 4, deviceLimit: 8)
        let released = Buffer()
        let kept = Buffer()
        #expect(cache.keep(Import(released, client: 1)) == 0)
        #expect(cache.keep(Import(kept, client: 1)) == 0)
        cache.release(released)
        #expect(cache.take(released) == nil)
        #expect(cache.imports.count == 1)

        var gone: Buffer? = Buffer()
        let orphan = Import(gone!, client: 1)
        #expect(cache.keep(orphan) == 0)
        gone = nil
        cache.dropReleased()
        #expect(cache.imports.count == 1)
        // An import whose buffer is already gone is never kept.
        #expect(cache.keep(orphan) == 0)
        #expect(cache.imports.count == 1)
    }
}
