// DMA-BUFs from the wire to the render service. A commit names its content and
// sends it without waiting: the renderer gets open descriptors and a fence,
// reports the end of each use, and says later when it could not show one.

import CompositorServer
import CompositorWindowScene
import Glibc
import Layers
import Testing
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch
import WaylandTestSupport

@testable import CompositorWaylandRuntime

@MainActor @Suite(.serialized)
struct DmabufImportTests {
    /// A client with one surface and two buffers, and the server it talks to.
    @MainActor
    private final class Session {
        private let graph = WaylandTestGraph()
        let renderer = RenderServiceSpy()
        let synchronization = ClientSynchronizationSpy()
        private let runtime: WaylandRouterRuntime
        private let client: WaylandTestClient

        // A client numbers its objects in the order it creates them. Each
        // buffer follows the params object that makes it.
        private let surfaceObject: UInt32 = 6
        static let buffers: [UInt32] = [8, 10]
        private let timelineObject: UInt32 = 11
        private let syncObject: UInt32 = 12

        init() throws {
            graph.server.renderService = renderer
            graph.server.renderDevice = RenderServiceSpy.deviceFacts
            graph.server.clientSynchronization = synchronization
            let author = WindowSceneAuthor(commitSinkFactory: { InMemoryCommitSink() })
            runtime = try #require(graph.routerRuntime(author: author))
            client = try #require(WaylandTestClient(display: runtime.router.display))

            let globals = client.globals()
            let (compositor, dmabuf, manager) = (UInt32(3), UInt32(4), UInt32(5))
            var setup = WireBuilder()
            for (interface, id) in [
                ("wl_compositor", compositor), ("zwp_linux_dmabuf_v1", dmabuf),
                ("wp_linux_drm_syncobj_manager_v1", manager),
            ] {
                let global = try #require(globals.first { $0.interface == interface })
                setup.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
                    $0.uint(global.name)
                    $0.string(interface)
                    $0.uint(global.version)
                    $0.newId(id)
                }
            }
            setup.request(object: compositor, opcode: WlCompositorRequestOpcode.createSurface) {
                [surfaceObject] in $0.newId(surfaceObject)
            }
            #expect(client.send(setup))
            let format = try #require(RenderServiceSpy.deviceFacts.sampledFormats.first)
            for buffer in Self.buffers {
                try createBuffer(buffer, dmabuf: dmabuf, format: format)
            }
            let exported = OwnedTestFD(unsafe memfd_create("client-timeline", UInt32(MFD_CLOEXEC)))
            try #require(exported.rawValue >= 0)
            var timeline = WireBuilder()
            timeline.request(
                object: manager, opcode: WpLinuxDrmSyncobjManagerV1RequestOpcode.importTimeline
            ) { [timelineObject] in $0.newId(timelineObject) }
            try client.send(timeline, fds: exported)
            var sync = WireBuilder()
            sync.request(
                object: manager, opcode: WpLinuxDrmSyncobjManagerV1RequestOpcode.getSurface
            ) { [syncObject, surfaceObject] in
                $0.newId(syncObject)
                $0.object(surfaceObject)
            }
            try settle(sync)
        }

        /// Four rows at a 64-byte stride, in a memfd.
        private func createBuffer(
            _ buffer: UInt32, dmabuf: UInt32, format: RenderDmabufFormat
        ) throws {
            let memory = OwnedTestFD(unsafe memfd_create("client-buffer", UInt32(MFD_CLOEXEC)))
            try #require(memory.rawValue >= 0 && ftruncate(memory.rawValue, 256) == 0)
            let params = buffer - 1
            var create = WireBuilder()
            create.request(object: dmabuf, opcode: ZwpLinuxDmabufV1RequestOpcode.createParams) {
                $0.newId(params)
            }
            create.request(object: params, opcode: ZwpLinuxBufferParamsV1RequestOpcode.add) {
                $0.uint(0)
                $0.uint(0)
                $0.uint(64)
                $0.uint(UInt32(format.modifier >> 32))
                $0.uint(UInt32(truncatingIfNeeded: format.modifier))
            }
            create.request(
                object: params, opcode: ZwpLinuxBufferParamsV1RequestOpcode.createImmed
            ) {
                $0.newId(buffer)
                $0.int(4)
                $0.int(4)
                $0.uint(format.format)
                $0.uint(0)
            }
            try client.send(create, fds: memory)
        }

        private func settle(_ requests: WireBuilder) throws {
            #expect(client.send(requests))
            client.pump()
            let error = WireMessage.first(
                client.drainEvents(), object: 1, event: WlDisplayEventOpcode.error)
            #expect(error == nil)
        }

        /// Commit a buffer with acquire point `acquire` and release point
        /// `release` on the client's timeline.
        func commit(_ buffer: UInt32, acquire: UInt32, release: UInt32) throws {
            var commit = WireBuilder()
            commit.request(object: surfaceObject, opcode: WlSurfaceRequestOpcode.attach) {
                $0.object(buffer)
                $0.int(0)
                $0.int(0)
            }
            for (opcode, point) in [
                (WpLinuxDrmSyncobjSurfaceV1RequestOpcode.setAcquirePoint, acquire),
                (.setReleasePoint, release),
            ] {
                commit.request(object: syncObject, opcode: opcode) { [timelineObject] in
                    $0.object(timelineObject)
                    $0.uint(0)
                    $0.uint(point)
                }
            }
            commit.request(object: surfaceObject, opcode: WlSurfaceRequestOpcode.commit) { _ in }
            try settle(commit)
        }

        func destroy(_ buffer: UInt32) throws {
            var destroy = WireBuilder()
            destroy.request(object: buffer, opcode: WlBufferRequestOpcode.destroy) { _ in }
            try settle(destroy)
        }

        /// The client's timeline, whose points all hold `fence`.
        func timeline(holding fence: Int32?) throws -> ClientSynchronizationSpy.Timeline {
            let timeline = try #require(synchronization.imported.first)
            timeline.fence = fence
            return timeline
        }

        /// The name the renderer knows the surface's content by; 0 for none.
        var shownContent: UInt32 {
            runtime.compositor.liveSurfaceIDs.lazy
                .compactMap { [runtime] in runtime.compositor.surface(id: $0) }
                .first { [surfaceObject] in $0.protocolResource?.objectID == surfaceObject }?
                .renderClientSurfaceID ?? 0
        }
    }

    /// The file behind `descriptor`, which its duplicates share; nil once it
    /// is closed.
    private func file(_ descriptor: Int32) -> ino_t? {
        var status = stat()
        return unsafe fstat(descriptor, &status) == 0 ? status.st_ino : nil
    }

    private func fence() throws -> OwnedTestFD {
        let fence = OwnedTestFD(unsafe memfd_create("client-fence", UInt32(MFD_CLOEXEC)))
        try #require(fence.rawValue >= 0)
        return fence
    }

    @Test func theRendererGetsTheFenceAndItsLastReaderReleases() throws {
        let session = try Session()
        let fence = try fence()
        let timeline = try session.timeline(holding: fence.rawValue)
        try session.commit(Session.buffers[0], acquire: 5, release: 10)
        let request = try #require(session.renderer.dmabufImports.first?.request)
        let acquire = try #require(request.acquireFence)
        #expect(file(acquire.rawValue) == file(fence.rawValue))
        #expect(request.clientSurfaceID == session.shownContent)

        // The renderer still reads the buffer.
        #expect(timeline.signaled.isEmpty)
        session.renderer.retireDmabuf()
        #expect(timeline.signaled == [10])
    }

    /// A commit whose point turns out to hold no fence cannot be read in
    /// time with the client's drawing. The client gets its buffer back.
    @Test func aBufferWithoutItsFenceIsReturnedUnread() throws {
        let session = try Session()
        let timeline = try session.timeline(holding: nil)
        try session.commit(Session.buffers[0], acquire: 5, release: 10)
        #expect(session.renderer.dmabufImports.isEmpty)
        #expect(session.shownContent == 0)
        #expect(timeline.signaled == [10])
    }

    @Test func aRefusedBufferLeavesItsSurfaceWithoutContent() throws {
        let session = try Session()
        let fence = try fence()
        let timeline = try session.timeline(holding: fence.rawValue)
        try session.commit(Session.buffers[0], acquire: 5, release: 10)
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
        let session = try Session()
        let fence = try fence()
        let timeline = try session.timeline(holding: fence.rawValue)
        try session.commit(Session.buffers[0], acquire: 5, release: 10)
        try session.commit(Session.buffers[1], acquire: 6, release: 11)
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
        let session = try Session()
        let fence = try fence()
        _ = try session.timeline(holding: fence.rawValue)
        try session.commit(Session.buffers[0], acquire: 5, release: 10)
        try session.destroy(Session.buffers[0])
        try session.commit(Session.buffers[1], acquire: 6, release: 11)
        let descriptor = try #require(
            session.renderer.dmabufImports.first?.request.buffer.planes.first?.descriptor.rawValue)
        #expect(file(descriptor) != nil)
        weak let buffer = session.renderer.dmabufImports.first?.request.buffer
        session.renderer.retireDmabuf()
        #expect(buffer == nil, "the planes close with the last request naming the buffer")
    }
}
