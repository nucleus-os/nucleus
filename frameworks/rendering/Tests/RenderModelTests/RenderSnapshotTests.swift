import Testing

@testable import RenderModel

@MainActor
@Suite struct RenderSnapshotTests {
    @Test func renderSnapshot() {
        let service = SnapshotService()
        var retired = [TextureHandle]()
        @MainActor func publish(_ discriminator: UInt64) -> (handle: SnapshotHandle, size: Bounds) {
            let id = 0x1000 + discriminator * 0x100
            let size = Bounds(w: Float(discriminator + 10), h: Float(discriminator + 20))
            let handle = service.registerTextureHandle(TextureHandle(raw: id), size: size) {
                retired.append($0)
            }
            return (handle, size)
        }

        let fromLayer = publish(7)
        let fromRoot = publish(109)
        let fromClientSurface = publish(211)
        #expect(service.liveCount == 3)
        #expect(
            !fromLayer.handle.isNone && !fromRoot.handle.isNone && !fromClientSurface.handle.isNone,
            "routing-handles-nonzero")
        #expect(fromLayer.size.w == 17, "layer-size")
        #expect(fromRoot.size.w == 119, "root-size")
        #expect(fromClientSurface.size.w == 221, "client-surface-size")

        // Handles are distinct + monotonic.
        #expect(
            fromLayer.handle != fromRoot.handle && fromRoot.handle != fromClientSurface.handle,
            "handles-distinct")

        // resolve returns the entry; none-handle resolves nil.
        let entry = service.resolve(fromLayer.handle)
        #expect(entry?.size.w == 17 && entry?.refcount == 1, "resolve-entry")
        #expect(service.resolve(.none) == nil, "resolve-none-nil")

        // A layer still needs the texture after its creator lets go.
        service.retain(fromLayer.handle)
        #expect(service.resolve(fromLayer.handle)?.refcount == 2, "retain-bumps")
        service.release(fromLayer.handle)
        #expect(retired.isEmpty)
        #expect(service.resolve(fromLayer.handle)?.refcount == 1, "release-decrements")
        service.release(fromLayer.handle)
        service.release(fromLayer.handle)
        #expect(retired == [TextureHandle(raw: 0x1000 + 7 * 0x100)])
        #expect(service.resolve(fromLayer.handle) == nil, "release-final-drops-entry")
        #expect(service.liveCount == 2)

        // none-handle retain/release are inert.
        service.retain(.none)
        service.release(.none)

        // Provenance round-trips.
        let h = service.registerTextureHandle(
            TextureHandle(raw: 0x9000), size: Bounds(w: 10, h: 20),
            provenance: .liveClientSurface(ClientSurfaceID(raw: 55))
        ) { retired.append($0) }
        #expect(service.liveCount == 3)
        #expect(
            service.resolve(h)?.provenance == .liveClientSurface(ClientSurfaceID(raw: 55)),
            "provenance-roundtrip")
        #expect(service.resolve(h)?.texture == TextureHandle(raw: 0x9000), "provenance-texture")

        service.releaseAll()
        service.release(h)
        #expect(retired.map(\.raw).sorted() == [0x1700, 0x7d00, 0x9000, 0xe300])
        #expect(
            service.resolve(h) == nil && service.resolve(fromRoot.handle) == nil,
            "release-all-clears")
        #expect(service.liveCount == 0)
    }

    @Test func aWorkerCanDropTheLastLayerReference() async {
        let service = SnapshotService()
        let (retirements, writer) = AsyncStream.makeStream(of: UInt64.self)
        let handle = service.registerTextureHandle(TextureHandle(raw: 42), size: Bounds(w: 1, h: 1))
        {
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
