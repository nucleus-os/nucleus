import CompositorServer
import Testing

@testable import CompositorWaylandRuntime

/// A cursor surface whose pixels only the renderer can read.
@MainActor @Suite(.serialized)
struct PointerCursorSurfaceTests {
    /// Each commit asks for its pixels again. An answer that a later commit
    /// overtook never becomes the cursor.
    @Test func onlyTheLatestReadBecomesTheCursor() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        _ = try session.timeline(holding: fence.rawValue)
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        let surface = try #require(session.surface)
        let server = session.graph.server
        let cursor = PointerCursorSurface(server: server)
        cursor.bind(surfaceId: surface.objectId, hotspotX: 2, hotspotY: 3)
        let before = server.cursor.generation

        cursor.applyCommittedImage(surface)
        cursor.applyCommittedImage(surface)
        let reads = session.renderer.surfaceReads
        try #require(reads.count == 2)
        #expect(session.renderer.cancelledSurfaceReads == [reads[0].id])
        #expect(server.cursor.generation == before)

        reads[0].completion(RenderPixelCapture(pixels: [1, 1, 1, 1], width: 1, height: 1))
        #expect(server.cursor.generation == before)
        reads[1].completion(RenderPixelCapture(pixels: [5, 6, 7, 8], width: 1, height: 1))
        #expect(server.cursor.pixels == [5, 6, 7, 8])
        #expect(server.cursor.image?.hotSpotX == 2 && server.cursor.image?.hotSpotY == 3)
    }

    /// Focus left the client before the renderer answered.
    @Test func aClearedCursorIgnoresItsRead() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        _ = try session.timeline(holding: fence.rawValue)
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        let surface = try #require(session.surface)
        let server = session.graph.server
        let cursor = PointerCursorSurface(server: server)
        cursor.bind(surfaceId: surface.objectId, hotspotX: 0, hotspotY: 0)
        cursor.applyCommittedImage(surface)
        let read = try #require(session.renderer.surfaceReads.first)
        let before = server.cursor.generation

        cursor.clear()
        #expect(session.renderer.cancelledSurfaceReads == [read.id])
        read.completion(RenderPixelCapture(pixels: [5, 6, 7, 8], width: 1, height: 1))
        #expect(server.cursor.generation == before)
    }
}
