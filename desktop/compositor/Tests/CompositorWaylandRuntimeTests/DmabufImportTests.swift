// DMA-BUFs from the wire to the render service. A commit names its content and
// sends it without waiting: the renderer gets open descriptors and a fence,
// reports the end of each use, and says later when it could not show one.

import CompositorServer
import Glibc
import BitmeadowGraphics
import Testing
import WaylandProtocolTypes
import WaylandTestSupport

@testable import CompositorWaylandRuntime

@MainActor @Suite(.serialized)
struct DmabufImportTests {
    /// The file behind `descriptor`, which its duplicates share; nil once it
    /// is closed.
    private func file(_ descriptor: Int32) -> ino_t? {
        var status = stat()
        return unsafe fstat(descriptor, &status) == 0 ? status.st_ino : nil
    }

    @Test func theRendererGetsTheFenceAndItsLastReaderReleases() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        let timeline = try session.timeline(holding: fence.rawValue)
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        let request = try #require(session.renderer.dmabufImports.first?.request)
        let acquire = try #require(request.acquireFence)
        #expect(file(acquire.rawValue) == file(fence.rawValue))
        #expect(request.clientSurfaceID == session.shownContent)

        // The renderer still reads the buffer.
        #expect(timeline.signaled.isEmpty)
        session.renderer.retireDmabuf()
        #expect(timeline.signaled == [10])
    }

    /// Planes in separate buffers carry fences of their own, which may signal
    /// in either order.
    @Test(arguments: [[0, 1], [1, 0]])
    func aBufferIsReadyOnceEveryPlaneIs(_ order: [Int]) throws {
        var pipes: [[Int32]] = []
        for _ in 0..<2 {
            var ends: [Int32] = [-1, -1]
            try #require(unsafe pipe(&ends) == 0)
            pipes.append(ends)
        }
        let readiness = BufferReadiness(owning: pipes.map { $0[0] })
        #expect(!readiness.isReady)
        close(pipes[order[0]][1])
        #expect(!readiness.isReady)
        #expect(readiness.pendingDescriptor == pipes[order[1]][0])
        close(pipes[order[1]][1])
        #expect(readiness.isReady)
        #expect(readiness.pendingDescriptor == nil)
    }

    /// Video reaches the renderer with the encoding its client declared, or
    /// the usual one when it declared none, and as one buffer although the
    /// client sent a descriptor for each plane.
    @Test func videoCarriesItsDeclaredEncoding() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        _ = try session.timeline(holding: fence.rawValue)
        let video = try session.createVideoBuffer()
        try session.commit(video, acquire: 5, release: 10)
        let first = try #require(session.renderer.dmabufImports.last?.request)
        #expect(first.encoding == .undeclared)
        #expect(first.buffer.planes.map(\.offset) == [0, 256])
        #expect(first.buffer.planes[0].descriptor === first.buffer.planes[1].descriptor)

        try session.declareRepresentation(.bt2020, .full, chroma: .type2)
        #expect(session.renderer.surfaceEncodings.isEmpty, "a declaration waits for its commit")
        let declared = YCbCrEncoding(
            matrix: .bt2020, range: .full, chromaX: .cosited, chromaY: .cosited)
        try session.commit(damage: [])
        #expect(session.renderer.dmabufImports.count == 1)
        #expect(session.renderer.surfaceEncodings.map(\.id) == [session.shownContent])
        #expect(session.renderer.surfaceEncodings.map(\.encoding) == [declared])

        try session.commit(video, acquire: 6, release: 11)
        #expect(session.renderer.dmabufImports.last?.request.encoding == declared)
    }

    /// How a surface's colors carry alpha changes with the commit after its
    /// client says so, for the buffer it shows too, and is the usual way
    /// again once the client's declaration is gone.
    @Test func colorsCarryAlphaAsDeclared() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        _ = try session.timeline(holding: fence.rawValue)
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        func alpha() -> SurfaceAlpha {
            (session.renderer.surfaceColors[session.shownContent] ?? nil)?.alpha ?? .premultiplied
        }
        var last = SurfaceAlpha.premultiplied
        for (mode, declared) in [
            (WpColorRepresentationSurfaceV1AlphaMode.straight, SurfaceAlpha.straight),
            (.premultipliedOptical, .premultipliedLight),
            (.premultipliedElectrical, .premultiplied), (.straight, .straight),
        ] {
            try session.declareAlpha(mode)
            #expect(alpha() == last, "a declaration waits for its commit")
            try session.commit(damage: [])
            #expect(alpha() == declared)
            last = declared
        }
        try session.destroyRepresentation()
        #expect(alpha() == .straight)
        try session.commit(damage: [])
        #expect(alpha() == .premultiplied)
        #expect(session.renderer.dmabufImports.count == 1)
    }

    /// A commit whose point turns out to hold no fence cannot be read in
    /// time with the client's drawing. The client gets its buffer back.
    @Test func aBufferWithoutItsFenceIsReturnedUnread() throws {
        let session = try ClientBufferSession()
        let timeline = try session.timeline(holding: nil)
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        #expect(session.renderer.dmabufImports.isEmpty)
        #expect(session.shownContent == 0)
        #expect(timeline.signaled == [10])
    }

    @Test func aRefusedBufferLeavesItsSurfaceWithoutContent() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        let timeline = try session.timeline(holding: fence.rawValue)
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        let content = session.shownContent
        #expect(content != 0)
        session.renderer.refuseDmabuf()
        #expect(session.shownContent == 0)
        #expect(session.renderer.releasedClientSurfaceIDs == [content])
        #expect(timeline.signaled == [10])
    }

    /// The refusal of one commit arrives after the client made another, whose
    /// content the surface already shows.
    @Test func aLateRefusalLeavesANewerCommitShown() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        let timeline = try session.timeline(holding: fence.rawValue)
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        try session.commit(ClientBufferSession.buffers[1], acquire: 6, release: 11)
        let content = session.shownContent
        let names = session.renderer.dmabufImports.map(\.request.clientSurfaceID)
        #expect(names == [content, content])
        session.renderer.refuseDmabuf()
        #expect(session.shownContent == content)
        #expect(session.renderer.releasedClientSurfaceIDs.isEmpty)
        #expect(timeline.signaled == [10])
    }

    /// The client may destroy a buffer and show another while the first one's
    /// import is still on its way.
    @Test func aDestroyedBuffersPlanesStayOpenForItsImport() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        _ = try session.timeline(holding: fence.rawValue)
        // The renderer has tried every buffer by the time the client shows one.
        for probe in session.renderer.dmabufProbes { probe.answer(true) }
        session.renderer.dmabufProbes.removeAll()
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        try session.destroy(ClientBufferSession.buffers[0])
        try session.commit(ClientBufferSession.buffers[1], acquire: 6, release: 11)
        let descriptor = try #require(
            session.renderer.dmabufImports.first?.request.buffer.planes.first?.descriptor.rawValue)
        #expect(file(descriptor) != nil)
        weak let buffer = session.renderer.dmabufImports.first?.request.buffer
        session.renderer.retireDmabuf()
        #expect(buffer == nil, "the planes close with the last request naming the buffer")
    }

    /// The renderer hears once that a destroyed buffer is gone, after the
    /// surface stops showing it and its last reader finishes, so it can close
    /// what it imported for the buffer.
    @Test func aDestroyedBufferIsReleasedAfterItsLastUse() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        _ = try session.timeline(holding: fence.rawValue)
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        let destroyed = try #require(session.renderer.dmabufImports.first?.request.buffer)
        try session.destroy(ClientBufferSession.buffers[0])
        #expect(session.renderer.releasedDmabufs.isEmpty, "the surface still shows it")
        try session.commit(ClientBufferSession.buffers[1], acquire: 6, release: 11)
        #expect(session.renderer.releasedDmabufs.isEmpty, "the renderer still reads it")
        session.renderer.retireDmabuf()
        #expect(session.renderer.releasedDmabufs == [destroyed.traceID])
        session.renderer.retireDmabuf()
        #expect(session.renderer.releasedDmabufs == [destroyed.traceID], "the other buffer lives")
    }

    /// A client that exits takes its buffers with it. The renderer hears of
    /// each once: at once for the buffer nothing reads, and for the one its
    /// surface showed once the last reader finishes.
    @Test func aDisconnectedClientsBuffersAreReleasedAfterTheirLastUse() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        _ = try session.timeline(holding: fence.rawValue)
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        try session.commit(ClientBufferSession.buffers[1], acquire: 6, release: 11)
        let buffers = session.renderer.dmabufImports.map(\.request.buffer.traceID)
        try #require(buffers.count == 2)
        session.renderer.retireDmabuf()
        #expect(session.renderer.releasedDmabufs.isEmpty, "the client still owns them")

        try session.disconnect()
        #expect(session.renderer.releasedDmabufs == [buffers[0]], "the shown one is read")
        session.renderer.retireDmabuf()
        #expect(session.renderer.releasedDmabufs == buffers)
    }

    /// A client that recreates its swapchain destroys the old buffers at
    /// once, with commits that show them still waiting for their rendering.
    @Test func aBufferDestroyedWhileItsCommitWaitsIsStillShown() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        let timeline = try session.timeline(holding: fence.rawValue)
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        let content = session.shownContent
        #expect(content != 0)

        // The buffer's rendering finishes when the pipe turns readable.
        var rendering: [Int32] = [-1, -1]
        try #require(unsafe pipe(&rendering) == 0)
        defer { rendering.forEach { _ = close($0) } }
        timeline.readiness = rendering[0]
        try session.commit(ClientBufferSession.buffers[1], acquire: 6, release: 11)
        try session.destroy(ClientBufferSession.buffers[1])
        #expect(session.surface?.contentQueue.count == 1)
        var done: UInt8 = 1
        #expect(unsafe write(rendering[1], &done, 1) == 1)
        session.compositor.serviceContentUpdates(nowNs: 0)

        #expect(session.surface?.contentQueue.isEmpty == true)
        #expect(session.surface?.hasCurrentBuffer == true)
        #expect(session.renderer.dmabufImports.count == 2)
        #expect(session.shownContent == content)
        #expect(session.renderer.releasedClientSurfaceIDs.isEmpty)
    }

    /// What a commit shows is settled when it is made, so a buffer destroyed
    /// before then shows nothing, to the scene and the surface's role alike.
    @Test func aBufferDestroyedBeforeItsCommitShowsNothing() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        _ = try session.timeline(holding: fence.rawValue)
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        let content = session.shownContent
        try session.commitAfterDestroying(ClientBufferSession.buffers[1])
        #expect(session.surface?.hasCurrentBuffer == false)
        #expect(session.shownContent == 0)
        #expect(session.renderer.releasedClientSurfaceIDs == [content])
    }

    /// `create` answers once the renderer has tried the buffer, and says
    /// nothing until then.
    @Test(arguments: [true, false])
    func aRequestedBufferIsAnsweredWhenTheRendererReplies(importable: Bool) throws {
        let session = try ClientBufferSession()
        let params = try session.requestBuffer()
        #expect(session.answers(of: params).isEmpty)
        try #require(session.renderer.dmabufProbes.last).answer(importable)
        #expect(session.answers(of: params) == [importable ? .created : .failed])
    }

    /// A client may give up on a buffer before the renderer replies. The
    /// renderer then closes what it imported to try it.
    @Test func aDestroyedRequestGetsNoBuffer() throws {
        let session = try ClientBufferSession()
        let params = try session.requestBuffer()
        try session.destroyParams(params)
        let probe = try #require(session.renderer.dmabufProbes.last)
        probe.answer(true)
        #expect(session.answers(of: params).isEmpty)
        #expect(session.renderer.releasedDmabufs == [probe.buffer.traceID])
    }

    /// `create_immed` gives the client its buffer at once, to attach before
    /// the renderer has tried it. Only a refusal is reported.
    @Test(arguments: [true, false])
    func anImmediateBufferIsUsableBeforeTheRendererReplies(importable: Bool) throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        _ = try session.timeline(holding: fence.rawValue)
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        #expect(session.renderer.dmabufImports.count == 1)
        try #require(session.renderer.dmabufProbes.first).answer(importable)
        let params = ClientBufferSession.buffers[0] - 1
        #expect(session.answers(of: params) == (importable ? [] : [.failed]))
    }
}
