// A DMA-BUF committed with explicit sync points, from the wire to the render
// service. The desktop turns the acquire point into a fence the renderer
// borrows, and signals the release point itself once nothing reads the buffer.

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
struct ExplicitSyncImportTests {
    private let graph = WaylandTestGraph()
    private let renderer = RenderServiceSpy()
    private let synchronization = ClientSynchronizationSpy()

    /// Commit a buffer with acquire point 5 and release point 10 on one
    /// timeline whose points all hold `fence`, and return the client that
    /// did and the timeline.
    private func commitBuffer(
        fence: Int32?
    ) throws -> (client: WaylandTestClient, timeline: ClientSynchronizationSpy.Timeline) {
        graph.server.renderService = renderer
        graph.server.renderDevice = RenderServiceSpy.deviceFacts
        graph.server.clientSynchronization = synchronization
        let author = WindowSceneAuthor(commitSinkFactory: { InMemoryCommitSink() })
        let runtime = try #require(graph.routerRuntime(author: author))
        let client = try #require(WaylandTestClient(display: runtime.router.display))
        let globals = client.globals()
        func bind(_ builder: inout WireBuilder, _ interface: String, _ id: UInt32) throws {
            let global = try #require(globals.first { $0.interface == interface })
            builder.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
                $0.uint(global.name)
                $0.string(interface)
                $0.uint(global.version)
                $0.newId(id)
            }
        }
        let (compositor, dmabuf, manager, surface, params, buffer, timeline, sync) =
            (
                UInt32(3), UInt32(4), UInt32(5), UInt32(6), UInt32(7), UInt32(8), UInt32(9),
                UInt32(10)
            )
        let format = try #require(RenderServiceSpy.deviceFacts.sampledFormats.first)

        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", compositor)
        try bind(&setup, "zwp_linux_dmabuf_v1", dmabuf)
        try bind(&setup, "wp_linux_drm_syncobj_manager_v1", manager)
        setup.request(object: compositor, opcode: WlCompositorRequestOpcode.createSurface) {
            $0.newId(surface)
        }
        setup.request(object: dmabuf, opcode: ZwpLinuxDmabufV1RequestOpcode.createParams) {
            $0.newId(params)
        }
        #expect(client.send(setup))

        // Four rows at a 64-byte stride: the buffer the plane describes.
        let memory = OwnedTestFD(unsafe memfd_create("explicit-sync-buffer", 0))
        try #require(memory.rawValue >= 0 && ftruncate(memory.rawValue, 256) == 0)
        var create = WireBuilder()
        create.request(object: params, opcode: ZwpLinuxBufferParamsV1RequestOpcode.add) {
            $0.uint(0)
            $0.uint(0)
            $0.uint(64)
            $0.uint(UInt32(format.modifier >> 32))
            $0.uint(UInt32(truncatingIfNeeded: format.modifier))
        }
        create.request(object: params, opcode: ZwpLinuxBufferParamsV1RequestOpcode.createImmed) {
            $0.newId(buffer)
            $0.int(4)
            $0.int(4)
            $0.uint(format.format)
            $0.uint(0)
        }
        try client.send(create, fds: memory)

        let exported = OwnedTestFD(unsafe memfd_create("explicit-sync-timeline", 0))
        try #require(exported.rawValue >= 0)
        var importTimeline = WireBuilder()
        importTimeline.request(
            object: manager, opcode: WpLinuxDrmSyncobjManagerV1RequestOpcode.importTimeline
        ) { $0.newId(timeline) }
        try client.send(importTimeline, fds: exported)
        client.pump()
        let imported = try #require(synchronization.imported.first)
        imported.fence = fence

        var commit = WireBuilder()
        commit.request(object: manager, opcode: WpLinuxDrmSyncobjManagerV1RequestOpcode.getSurface)
        {
            $0.newId(sync)
            $0.object(surface)
        }
        commit.request(object: surface, opcode: WlSurfaceRequestOpcode.attach) {
            $0.object(buffer)
            $0.int(0)
            $0.int(0)
        }
        for (opcode, point) in [
            (WpLinuxDrmSyncobjSurfaceV1RequestOpcode.setAcquirePoint, UInt32(5)),
            (.setReleasePoint, 10),
        ] {
            commit.request(object: sync, opcode: opcode) {
                $0.object(timeline)
                $0.uint(0)
                $0.uint(point)
            }
        }
        commit.request(object: surface, opcode: WlSurfaceRequestOpcode.commit) { _ in }
        #expect(client.send(commit))
        client.pump()
        let events = client.drainEvents()
        #expect(WireMessage.first(events, object: 1, event: WlDisplayEventOpcode.error) == nil)
        return (client, imported)
    }

    /// The file behind `descriptor`, which its duplicates share.
    private func file(_ descriptor: Int32) -> ino_t? {
        var status = stat()
        return unsafe fstat(descriptor, &status) == 0 ? status.st_ino : nil
    }

    @Test func theRendererBorrowsTheFenceAndTheLastReaderReleases() throws {
        let fence = OwnedTestFD(unsafe memfd_create("explicit-sync-fence", 0))
        var borrowed: ino_t?
        renderer.onDmabufImport = { [self] request in
            borrowed = request.acquireFence.flatMap { file($0) }
        }
        renderer.holdsDmabufs = true

        let (client, timeline) = try commitBuffer(fence: fence.rawValue)
        defer { withExtendedLifetime(client) {} }
        #expect(borrowed != nil && borrowed == file(fence.rawValue))
        let request = try #require(renderer.dmabufImport)
        #expect(request.acquireFence.flatMap { file($0) } != borrowed, "the borrow has ended")

        // The renderer still reads the buffer.
        #expect(timeline.signaled.isEmpty)
        renderer.retireDmabufs()
        #expect(timeline.signaled == [10])
    }

    /// A commit whose point turns out to hold no fence cannot be read in
    /// time with the client's drawing. The client gets its buffer back.
    @Test func aBufferWithoutItsFenceIsReturnedUnread() throws {
        let (client, timeline) = try commitBuffer(fence: nil)
        defer { withExtendedLifetime(client) {} }
        #expect(renderer.dmabufImport == nil)
        #expect(timeline.signaled == [10])
    }
}
