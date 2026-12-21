import Testing

@testable import RenderModel

@MainActor
@Suite struct RenderSnapshotTests {
    @Test func aNameHoldsItsPictureUntilItsLastHolderLetsGo() {
        let service = SnapshotService()
        let retired = RetiredTextures()
        let first = service.reserve()
        let second = service.reserve()
        #expect(!first.isNone && !second.isNone && first != second)
        #expect(service.resolve(first, in: retired) == nil, "a name starts without a picture")

        let entry = SnapshotEntry(
            texture: TextureHandle(raw: 0x9000), size: Bounds(w: 17, h: 27),
            provenance: .liveClientSurface(ClientSurfaceID(raw: 55)))
        service.fill(
            first, with: entry.texture, size: entry.size, provenance: entry.provenance,
            retiringInto: retired)
        #expect(service.resolve(first, in: retired) == entry)
        #expect(service.liveCount == 2)

        // A layer still needs the texture after its creator lets go.
        #expect(service.retain(first))
        service.release(first)
        #expect(service.resolve(first, in: retired) == entry)
        #expect(retired.isEmpty)
        service.release(first)
        #expect(!retired.isEmpty)
        #expect(retired.take() == [entry.texture])
        #expect(retired.isEmpty, "the renderer takes a texture once")
        #expect(service.resolve(first, in: retired) == nil)
        #expect(!service.retain(first), "nothing can hold a name that was let go")
        service.release(first)
        #expect(service.liveCount == 1)

        // The empty handle names nothing.
        #expect(service.resolve(.none, in: retired) == nil)
        #expect(!service.retain(.none))
        service.release(.none)

        service.releaseAll()
        service.release(second)
        #expect(service.liveCount == 0)
        #expect(retired.isEmpty)
    }

    /// The renderer can finish a picture after everything that wanted it is
    /// gone, also when it lost its textures in between.
    @Test(arguments: [true, false])
    func aPictureNothingWantsAnyMoreRetiresAtOnce(all: Bool) {
        let service = SnapshotService()
        let handle = service.reserve()
        if all { service.releaseAll() } else { service.release(handle) }
        let retired = RetiredTextures()
        service.fill(
            handle, with: TextureHandle(raw: 7), size: Bounds(w: 1, h: 1), retiringInto: retired)
        #expect(retired.take() == [TextureHandle(raw: 7)])
        #expect(service.resolve(handle, in: retired) == nil)
        #expect(service.liveCount == 0)
    }

    /// Each GPU that shows a name takes its own picture of it, and reads
    /// that one alone. The last release retires each where its renderer
    /// takes it.
    @Test func everyRendererHasItsOwnPictureOfAName() {
        let service = SnapshotService()
        let (first, second) = (RetiredTextures(), RetiredTextures())
        let handle = service.reserve()
        service.fill(
            handle, with: TextureHandle(raw: 1), size: Bounds(w: 4, h: 4), retiringInto: first)
        #expect(service.resolve(handle, in: first)?.texture == TextureHandle(raw: 1))
        #expect(service.resolve(handle, in: second) == nil, "the other GPU has no picture yet")
        service.fill(
            handle, with: TextureHandle(raw: 2), size: Bounds(w: 4, h: 4), retiringInto: second)
        #expect(service.resolve(handle, in: second)?.texture == TextureHandle(raw: 2))
        #expect(service.resolve(handle, in: first)?.texture == TextureHandle(raw: 1))
        service.release(handle)
        #expect(first.take() == [TextureHandle(raw: 1)])
        #expect(second.take() == [TextureHandle(raw: 2)])
        #expect(service.liveCount == 0)
    }

    @Test func aWorkerCanDropTheLastLayerReference() async {
        let service = SnapshotService()
        let retired = RetiredTextures()
        let handle = service.reserve()
        service.fill(
            handle, with: TextureHandle(raw: 42), size: Bounds(w: 1, h: 1), retiringInto: retired)
        service.retain(handle)
        service.release(handle)
        #expect(retired.isEmpty)
        await Task.detached { service.release(handle) }.value
        #expect(service.liveCount == 0)
        #expect(retired.take() == [TextureHandle(raw: 42)])
    }
}
