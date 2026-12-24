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

/// A client with one surface and two DMA-BUFs, and the server it talks to,
/// whose renderer is a spy.
@MainActor
final class ClientBufferSession {
    let graph = WaylandTestGraph()
    let renderer = RenderServiceSpy()
    let synchronization = ClientSynchronizationSpy()
    /// What the surface's scene publishes.
    let published = InMemoryCommitSink()
    private let runtime: WaylandRouterRuntime
    private let client: WaylandTestClient

    // A client numbers its objects in the order it creates them. Each
    // buffer follows the params object that makes it.
    private let dmabufObject: UInt32 = 4
    private let surfaceObject: UInt32 = 6
    static let buffers: [UInt32] = [8, 10]
    private let timelineObject: UInt32 = 11
    private let syncObject: UInt32 = 12
    private var nextObject: UInt32 = 13
    private let representationGlobal: (interface: String, name: UInt32, version: UInt32)
    private var representationObject: UInt32?

    init() throws {
        graph.server.renderService = renderer
        graph.server.renderDevices = [0: RenderServiceSpy.deviceFacts]
        graph.server.clientSynchronization = synchronization
        let author = WindowSceneAuthor(commitSinkFactory: { [published] in published })
        runtime = try #require(graph.routerRuntime(author: author))
        client = try #require(WaylandTestClient(display: runtime.router.display))

        let globals = client.globals()
        let representation = try #require(
            globals.first { $0.interface == "wp_color_representation_manager_v1" })
        representationGlobal = (
            representation.interface, representation.name, representation.version
        )
        let (compositor, manager) = (UInt32(3), UInt32(5))
        var setup = WireBuilder()
        for (interface, id) in [
            ("wl_compositor", compositor), ("zwp_linux_dmabuf_v1", dmabufObject),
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
        for buffer in Self.buffers { try createBuffer(params: buffer - 1, buffer: buffer) }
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

    /// Name `buffer` at once with `create_immed`, or ask for a buffer with
    /// `create` when it is nil. The planes are four rows at a 64-byte stride,
    /// in a memfd.
    private func createBuffer(params: UInt32, buffer: UInt32?) throws {
        let format = try #require(RenderServiceSpy.deviceFacts.sampledFormats.first)
        let memory = OwnedTestFD(unsafe memfd_create("client-buffer", UInt32(MFD_CLOEXEC)))
        try #require(memory.rawValue >= 0 && ftruncate(memory.rawValue, 256) == 0)
        var create = WireBuilder()
        create.request(object: dmabufObject, opcode: ZwpLinuxDmabufV1RequestOpcode.createParams) {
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
            object: params,
            opcode: buffer == nil
                ? ZwpLinuxBufferParamsV1RequestOpcode.create : .createImmed
        ) {
            if let buffer { $0.newId(buffer) }
            $0.int(4)
            $0.int(4)
            $0.uint(format.format)
            $0.uint(0)
        }
        try client.send(create, fds: memory)
    }

    /// An NV12 buffer of four by four pixels, both planes in one memfd the
    /// client sends a descriptor of for each.
    func createVideoBuffer() throws -> UInt32 {
        let (params, buffer) = (nextObject, nextObject + 1)
        nextObject += 2
        let memory = OwnedTestFD(unsafe memfd_create("client-video", UInt32(MFD_CLOEXEC)))
        try #require(memory.rawValue >= 0 && ftruncate(memory.rawValue, 384) == 0)
        let second = OwnedTestFD(dup(memory.rawValue))
        var create = WireBuilder()
        create.request(object: dmabufObject, opcode: ZwpLinuxDmabufV1RequestOpcode.createParams) {
            $0.newId(params)
        }
        for (plane, offset) in [(UInt32(0), UInt32(0)), (1, 256)] {
            create.request(object: params, opcode: ZwpLinuxBufferParamsV1RequestOpcode.add) {
                $0.uint(plane)
                $0.uint(offset)
                $0.uint(64)
                $0.uint(0)
                $0.uint(0)
            }
        }
        create.request(object: params, opcode: ZwpLinuxBufferParamsV1RequestOpcode.createImmed) {
            $0.newId(buffer)
            $0.int(4)
            $0.int(4)
            $0.uint(0x3231_564E)
            $0.uint(0)
        }
        try client.send(create, fds: memory, second)
        try settle(WireBuilder())
        return buffer
    }

    /// Declare how the surface's video encodes its colors from the next
    /// commit on.
    func declareRepresentation(
        _ coefficients: WpColorRepresentationSurfaceV1Coefficients,
        _ range: WpColorRepresentationSurfaceV1Range,
        chroma: WpColorRepresentationSurfaceV1ChromaLocation
    ) throws {
        var declare = WireBuilder()
        let representation = representation(&declare)
        declare.request(
            object: representation,
            opcode: WpColorRepresentationSurfaceV1RequestOpcode.setCoefficientsAndRange
        ) {
            $0.uint(coefficients.rawValue)
            $0.uint(range.rawValue)
        }
        declare.request(
            object: representation,
            opcode: WpColorRepresentationSurfaceV1RequestOpcode.setChromaLocation
        ) { $0.uint(chroma.rawValue) }
        try settle(declare)
    }

    /// Declare how the surface's colors carry alpha from the next commit on.
    func declareAlpha(_ mode: WpColorRepresentationSurfaceV1AlphaMode) throws {
        var declare = WireBuilder()
        declare.request(
            object: representation(&declare),
            opcode: WpColorRepresentationSurfaceV1RequestOpcode.setAlphaMode
        ) { $0.uint(mode.rawValue) }
        try settle(declare)
    }

    /// Have the surface declare nothing from the next commit on.
    func destroyRepresentation() throws {
        var destroy = WireBuilder()
        destroy.request(
            object: representation(&destroy),
            opcode: WpColorRepresentationSurfaceV1RequestOpcode.destroy
        ) { _ in }
        representationObject = nil
        try settle(destroy)
    }

    /// The surface's color representation, made with its first declaration.
    private func representation(_ builder: inout WireBuilder) -> UInt32 {
        if let representationObject { return representationObject }
        let (interface, name, version) = representationGlobal
        let manager = nextObject
        let representation = nextObject + 1
        nextObject += 2
        representationObject = representation
        builder.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
            $0.uint(name)
            $0.string(interface)
            $0.uint(version)
            $0.newId(manager)
        }
        builder.request(
            object: manager, opcode: WpColorRepresentationManagerV1RequestOpcode.getSurface
        ) { [surfaceObject] in
            $0.newId(representation)
            $0.object(surfaceObject)
        }
        return representation
    }

    /// Ask for another buffer; returns the params object that answers.
    func requestBuffer() throws -> UInt32 {
        let params = nextObject
        nextObject += 1
        try createBuffer(params: params, buffer: nil)
        try settle(WireBuilder())
        return params
    }

    func destroyParams(_ params: UInt32) throws {
        var destroy = WireBuilder()
        destroy.request(object: params, opcode: ZwpLinuxBufferParamsV1RequestOpcode.destroy) {
            _ in
        }
        try settle(destroy)
    }

    /// The events `params` has sent since the client last read its socket.
    func answers(of params: UInt32) -> [ZwpLinuxBufferParamsV1EventOpcode] {
        client.pump()
        return client.drainEvents().filter { $0.objectId == params }
            .compactMap { ZwpLinuxBufferParamsV1EventOpcode(rawValue: $0.opcode) }
    }

    private func settle(_ requests: WireBuilder) throws {
        #expect(client.send(requests))
        client.pump()
        let error = WireMessage.first(
            client.drainEvents(), object: 1, event: WlDisplayEventOpcode.error)
        #expect(error == nil)
    }

    /// Commit a buffer with acquire point `acquire` and release point
    /// `release` on the client's timeline, saying it changed `damage`.
    func commit(
        _ buffer: UInt32, acquire: UInt32, release: UInt32, damage: [WlRect] = []
    ) throws {
        var commit = WireBuilder()
        add(damage, to: &commit)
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

    /// Commit `damage` without a buffer.
    func commit(damage: [WlRect]) throws {
        var commit = WireBuilder()
        add(damage, to: &commit)
        commit.request(object: surfaceObject, opcode: WlSurfaceRequestOpcode.commit) { _ in }
        try settle(commit)
    }

    private func add(_ damage: [WlRect], to commit: inout WireBuilder) {
        for rect in damage {
            commit.request(object: surfaceObject, opcode: WlSurfaceRequestOpcode.damageBuffer) {
                $0.int(rect.x)
                $0.int(rect.y)
                $0.int(rect.width)
                $0.int(rect.height)
            }
        }
    }

    /// Attach `buffer`, destroy it and only then commit.
    func commitAfterDestroying(_ buffer: UInt32) throws {
        var commit = WireBuilder()
        commit.request(object: surfaceObject, opcode: WlSurfaceRequestOpcode.attach) {
            $0.object(buffer)
            $0.int(0)
            $0.int(0)
        }
        commit.request(object: buffer, opcode: WlBufferRequestOpcode.destroy) { _ in }
        commit.request(object: surfaceObject, opcode: WlSurfaceRequestOpcode.commit) { _ in }
        try settle(commit)
    }

    func destroy(_ buffer: UInt32) throws {
        var destroy = WireBuilder()
        destroy.request(object: buffer, opcode: WlBufferRequestOpcode.destroy) { _ in }
        try settle(destroy)
    }

    /// End the client's connection without destroying anything first, as a
    /// client that exits does.
    func disconnect() throws {
        try #require(client.finishSending())
        client.pump()
        #expect(client.serverClosedConnection())
    }

    /// A fence for the client's timeline, until its owner lets it go.
    static func fence() throws -> OwnedTestFD {
        let fence = OwnedTestFD(unsafe memfd_create("client-fence", UInt32(MFD_CLOEXEC)))
        try #require(fence.rawValue >= 0)
        return fence
    }

    /// The client's timeline, whose points all hold `fence`.
    func timeline(holding fence: Int32?) throws -> ClientSynchronizationSpy.Timeline {
        let timeline = try #require(synchronization.imported.first)
        timeline.fence = fence
        return timeline
    }

    var compositor: WlCompositor { runtime.compositor }
    var feeder: SceneFeeder { runtime.feeder }

    /// The client's surface.
    var surface: WlSurface? {
        compositor.liveSurfaceIDs.lazy
            .compactMap { [compositor] in compositor.surface(id: $0) }
            .first { [surfaceObject] in $0.protocolResource?.objectID == surfaceObject }
    }

    /// The name the renderer knows the surface's content by; 0 for none.
    var shownContent: UInt32 { surface?.renderClientSurfaceID ?? 0 }
}
