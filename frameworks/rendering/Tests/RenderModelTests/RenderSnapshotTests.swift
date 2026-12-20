import Testing

@testable import RenderModel

@MainActor
@Suite struct RenderSnapshotTests {
    @Test func aNameHoldsItsPictureUntilItsLastHolderLetsGo() {
        let service = SnapshotService()
        var retired = [TextureHandle]()
        let first = service.reserve()
        let second = service.reserve()
        #expect(!first.isNone && !second.isNone && first != second)
        #expect(service.resolve(first) == nil, "a name starts without a picture")

        let entry = SnapshotEntry(
            texture: TextureHandle(raw: 0x9000), size: Bounds(w: 17, h: 27),
            provenance: .liveClientSurface(ClientSurfaceID(raw: 55)))
        service.fill(first, with: entry.texture, size: entry.size, provenance: entry.provenance) {
            retired.append($0)
        }
        #expect(service.resolve(first) == entry)
        #expect(service.liveCount == 2)

        // A layer still needs the texture after its creator lets go.
        #expect(service.retain(first))
        service.release(first)
        #expect(service.resolve(first) == entry)
        #expect(retired.isEmpty)
        service.release(first)
        #expect(retired == [entry.texture])
        #expect(service.resolve(first) == nil)
        #expect(!service.retain(first), "nothing can hold a name that was let go")
        service.release(first)
        #expect(service.liveCount == 1)

        // The empty handle names nothing.
        #expect(service.resolve(.none) == nil)
        #expect(!service.retain(.none))
        service.release(.none)

        service.releaseAll()
        service.release(second)
        #expect(service.liveCount == 0)
        #expect(retired == [entry.texture])
    }

    /// The renderer can finish a picture after everything that wanted it is
    /// gone, also when it lost its textures in between.
    @Test(arguments: [true, false])
    func aPictureNothingWantsAnyMoreRetiresAtOnce(all: Bool) {
        let service = SnapshotService()
        let handle = service.reserve()
        if all { service.releaseAll() } else { service.release(handle) }
        var retired = [TextureHandle]()
        service.fill(handle, with: TextureHandle(raw: 7), size: Bounds(w: 1, h: 1)) {
            retired.append($0)
        }
        #expect(retired == [TextureHandle(raw: 7)])
        #expect(service.resolve(handle) == nil)
        #expect(service.liveCount == 0)
    }

    @Test func aWorkerCanDropTheLastLayerReference() async {
        let service = SnapshotService()
        let (retirements, writer) = AsyncStream.makeStream(of: UInt64.self)
        let handle = service.reserve()
        service.fill(handle, with: TextureHandle(raw: 42), size: Bounds(w: 1, h: 1)) {
            MainActor.preconditionIsolated()
            #expect(service.liveCount == 0)
            writer.yield($0.raw)
            writer.finish()
        }
        service.retain(handle)
        service.release(handle)
        await Task.detached { service.release(handle) }.value
        var iterator = retirements.makeAsyncIterator()
        #expect(await iterator.next() == 42)
    }
}
