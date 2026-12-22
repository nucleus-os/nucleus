import CompositorServer
import CompositorServerTypes
import CompositorWindowScene
import Glibc
import Layers
import RenderModel
import Testing
import WaylandProtocolTypes
import WaylandTestSupport

@testable import CompositorWaylandRuntime

/// Two 640×480 outputs side by side, each drawn by a GPU of its own, the
/// left one primary, and a wire client. Each GPU samples a tiled layout of
/// its own and a linear one both share.
@MainActor
private final class TwoGPUDesktop {
    static let left: UInt64 = 1
    static let right: UInt64 = 2
    static let leftTiled = RenderDmabufFormat(format: 0x3432_5258, modifier: 0x10)
    static let rightTiled = RenderDmabufFormat(format: 0x3432_5258, modifier: 0x20)
    static let linear = RenderDmabufFormat(format: 0x3432_5258, modifier: 0)
    static let leftGPU = RenderDeviceFacts(
        mainDevice: 0xA0, sampledFormats: [leftTiled, linear],
        prepareColorSpace: { $0.preparedForRendering() })
    static let rightGPU = RenderDeviceFacts(
        mainDevice: 0xB0, sampledFormats: [rightTiled, linear],
        prepareColorSpace: { $0.preparedForRendering() })

    let graph = WaylandTestGraph()
    let runtime: WaylandRouterRuntime
    let service = RenderServiceSpy()
    let driver: RouterRenderDriver
    let client: WaylandTestClient
    private let compositorObject: UInt32 = 3
    private let dmabufObject: UInt32 = 4
    private var nextObjectID: UInt32 = 5

    var server: NucleusCompositorServer { graph.server }

    init(primary: UInt64 = left) throws {
        let sink = RunningCommitSink()
        runtime = try #require(
            graph.routerRuntime(author: WindowSceneAuthor(commitSinkFactory: { sink })))
        driver = RouterRenderDriver(
            server: graph.server, frameCopies: FrameCopyScheduler(server: graph.server))
        client = try #require(WaylandTestClient(display: runtime.router.display))
        for id in [Self.left, Self.right] { show(id, primary: id == primary) }
        service.drawingPlaces = [Self.left: 0, Self.right: 1]
        server.renderService = service
        server.renderDevices = [0: Self.leftGPU, 1: Self.rightGPU]
        driver.compositor = runtime.compositor
        driver.feeder = runtime.feeder
        let globals = client.globals()
        var setup = WireBuilder()
        for (interface, id) in [
            ("wl_compositor", compositorObject), ("zwp_linux_dmabuf_v1", dmabufObject),
        ] {
            let global = try #require(globals.first { $0.interface == interface })
            setup.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
                $0.uint(global.name)
                $0.string(interface)
                $0.uint(global.version)
                $0.newId(id)
            }
        }
        client.send(setup)
        client.pump()
    }

    /// Commit to `surface` a new 4×4 buffer in `layout`, which its client
    /// synchronizes implicitly.
    func commit(_ layout: RenderDmabufFormat, to surface: WlSurface) throws {
        let wire = try #require(surface.protocolResource?.objectID)
        let (params, buffer) = (nextObjectID, nextObjectID + 1)
        nextObjectID += 2
        let memory = OwnedTestFD(unsafe memfd_create("client-buffer", UInt32(MFD_CLOEXEC)))
        try #require(memory.rawValue >= 0 && ftruncate(memory.rawValue, 256) == 0)
        var request = WireBuilder()
        request.request(
            object: dmabufObject, opcode: ZwpLinuxDmabufV1RequestOpcode.createParams
        ) { $0.newId(params) }
        request.request(object: params, opcode: ZwpLinuxBufferParamsV1RequestOpcode.add) {
            $0.uint(0)
            $0.uint(0)
            $0.uint(64)
            $0.uint(UInt32(layout.modifier >> 32))
            $0.uint(UInt32(truncatingIfNeeded: layout.modifier))
        }
        request.request(object: params, opcode: ZwpLinuxBufferParamsV1RequestOpcode.createImmed) {
            $0.newId(buffer)
            $0.int(4)
            $0.int(4)
            $0.uint(layout.format)
            $0.uint(0)
        }
        request.request(object: wire, opcode: WlSurfaceRequestOpcode.attach) {
            $0.object(buffer)
            $0.int(0)
            $0.int(0)
        }
        request.request(object: wire, opcode: WlSurfaceRequestOpcode.commit) { _ in }
        try client.send(request, fds: memory)
        client.pump()
        let error = WireMessage.first(
            client.drainEvents(), object: 1, event: WlDisplayEventOpcode.error)
        #expect(error == nil)
    }

    /// Move `window` to `x` as a drag does.
    func drag(_ window: Window, to x: Double) {
        window.setFrame(WindowRect(x: x, y: 0, width: 640, height: 480), motion: .follow)
        runtime.feeder.flush()
    }

    /// The GPUs each image was carried to, in the order carried.
    var carried: [Set<Int>] { service.carries.map(\.places) }

    /// Show output `id`, the left one at the origin and the right one beside
    /// it.
    func show(_ id: UInt64, primary: Bool) {
        var mode = WireDisplayMode()
        mode.pixelWidth = 640
        mode.pixelHeight = 480
        mode.refreshMhz = 60_000
        server.applyDisplay(
            OutputState(id: id, name: "Test", mode: mode, logicalX: id == Self.left ? 0 : 640),
            primary: primary)
    }

    /// A surface the client made, shown as a 640×480 window at `x`.
    func window(at x: Double, id: UInt64) throws -> (surface: WlSurface, window: Window) {
        let wire = nextObjectID
        nextObjectID += 1
        var request = WireBuilder()
        request.message(object: compositorObject, opcode: 0) { $0.newId(wire) }
        client.send(request)
        client.pump()
        let surface = try #require(
            runtime.compositor.liveSurfaceIDs.lazy
                .compactMap { self.runtime.compositor.surface(id: $0) }
                .first { $0.protocolResource?.objectID == wire })
        let window = server.createWindow(source: .xdg, id: id)
        window.surfaceObjectId = surface.objectId
        window.committedLogicalSize = RenderSize(w: 640, h: 480)
        window.committedBufferSize = RenderSize(w: 640, h: 480)
        window.setFrame(WindowRect(x: x, y: 0, width: 640, height: 480))
        window.mapped = true
        runtime.feeder.windowMapped(
            surfaceID: surface.objectId, x: x, y: 0, width: 640, height: 480)
        runtime.feeder.flush()
        return (surface, window)
    }

    /// The devices that read `surface`'s buffers, given it was last read by
    /// `current`.
    func readers(of surface: WlSurface?, current: [UInt64] = []) -> [UInt64] {
        driver.dmabufReaders(surfaceObjectID: surface?.objectId, current: current).map(\.device)
    }
}

/// A commit sink that keeps animations running: nothing it receives completes.
@MainActor
private final class RunningCommitSink: CommitSink {
    let resourceHostHandle: UInt64 = 0
    let runtimeHost: LayerRuntimeHost = .inMemory()

    func commit(_ transaction: LayerTransactionBatch) throws(LayerError) {}
}

/// A surface's buffers are read by the GPUs of the outputs that show it, the
/// GPU of the output that shows most of it first.
@MainActor
@Test func aSurfaceIsReadByTheGPUsOfTheOutputsThatShowIt() throws {
    let desktop = try TwoGPUDesktop()
    let left = TwoGPUDesktop.leftGPU.mainDevice
    let right = TwoGPUDesktop.rightGPU.mainDevice
    // A new client allocates for the GPU of the primary output.
    #expect(desktop.readers(of: nil) == [left])

    let (surface, window) = try desktop.window(at: 0, id: 9_001)
    #expect(desktop.readers(of: surface) == [left])
    // Dragged across the boundary, mostly onto the right output: both GPUs
    // read it, the right one first.
    window.setFrame(WindowRect(x: 600, y: 0, width: 640, height: 480), motion: .follow)
    desktop.runtime.feeder.flush()
    #expect(desktop.readers(of: surface, current: [left]) == [right, left])
    window.setFrame(WindowRect(x: 700, y: 0, width: 640, height: 480), motion: .follow)
    desktop.runtime.feeder.flush()
    #expect(desktop.readers(of: surface, current: [right, left]) == [right])
}

/// A window that moves keeps the GPUs it was given, so crossing another
/// GPU's output in motion costs its client no pool; at rest it takes those
/// of its outputs again.
@MainActor
@Test func aMovingWindowKeepsItsReaders() throws {
    let desktop = try TwoGPUDesktop()
    let left = TwoGPUDesktop.leftGPU.mainDevice
    let right = TwoGPUDesktop.rightGPU.mainDevice
    let (surface, window) = try desktop.window(at: 0, id: 9_002)
    #expect(desktop.readers(of: surface) == [left])

    window.setFrame(WindowRect(x: 640, y: 0, width: 640, height: 480), motion: .animated)
    desktop.runtime.feeder.flush()
    #expect(desktop.runtime.feeder.isMoving(window))
    #expect(desktop.readers(of: surface, current: [left]) == [left])
    // A GPU that no longer renders is not kept: the window's path crosses
    // both outputs.
    #expect(desktop.readers(of: surface, current: [0xC0]) == [left, right])
}

/// The primary output's GPU is where a new client renders.
@MainActor
@Test func newClientsRenderOnThePrimaryOutputsGPU() throws {
    let desktop = try TwoGPUDesktop(primary: TwoGPUDesktop.right)
    #expect(desktop.readers(of: nil) == [TwoGPUDesktop.rightGPU.mainDevice])
}

/// A window that jumps to an output whose GPU does not sample its newest
/// buffer has that buffer's image carried there once, though its client
/// never commits again. A buffer the GPU samples replaces the image.
@MainActor
@Test func aJumpCarriesTheNewestImageOnce() throws {
    let desktop = try TwoGPUDesktop()
    let (surface, window) = try desktop.window(at: 0, id: 9_003)
    try desktop.commit(TwoGPUDesktop.leftTiled, to: surface)
    #expect(desktop.carried.isEmpty)

    desktop.drag(window, to: 700)
    #expect(desktop.carried == [[1]])
    #expect(desktop.service.carries.last?.content == surface.carriage?.content)
    #expect(desktop.service.carries.last?.id == surface.renderClientSurfaceID)
    // The right GPU keeps the image: crossing back and forth carries nothing.
    desktop.drag(window, to: 0)
    desktop.drag(window, to: 700)
    #expect(desktop.carried == [[1]])

    // Its client follows the feedback: the right GPU samples the new buffer,
    // so the left one, which does not, gets its image when the window
    // returns.
    try desktop.commit(TwoGPUDesktop.rightTiled, to: surface)
    #expect(desktop.carried == [[1]])
    desktop.drag(window, to: 0)
    #expect(desktop.carried == [[1], [0]])
}

/// A window dragged across the boundary shows on both GPUs, which carries its
/// image to the one that does not sample it. Its client then draws in the
/// layout both sample, and the window reaches the other output with nothing
/// more to carry.
@MainActor
@Test func aDragCarriesAtMostOneImage() throws {
    let desktop = try TwoGPUDesktop()
    let (surface, window) = try desktop.window(at: 0, id: 9_004)
    try desktop.commit(TwoGPUDesktop.leftTiled, to: surface)
    desktop.drag(window, to: 600)
    #expect(desktop.carried == [[1]])
    try desktop.commit(TwoGPUDesktop.linear, to: surface)
    desktop.drag(window, to: 700)
    try desktop.commit(TwoGPUDesktop.rightTiled, to: surface)
    #expect(desktop.carried == [[1]])
}

/// A GPU that joins after a client committed its newest buffer holds nothing
/// of it, though it samples the buffer: the image is carried to it once,
/// from a GPU that heard of the buffer, when the window reaches its output.
/// The next commit reaches it too, and nothing more is carried.
@MainActor
@Test func aGPUThatJoinsHasTheNewestImageCarriedToIt() throws {
    let desktop = try TwoGPUDesktop()
    desktop.server.renderDevices[1] = nil
    let (surface, window) = try desktop.window(at: 0, id: 9_006)
    try desktop.commit(TwoGPUDesktop.linear, to: surface)

    desktop.server.renderDevices[1] = TwoGPUDesktop.rightGPU
    desktop.drag(window, to: 700)
    #expect(desktop.carried == [[1]])
    #expect(desktop.service.carries.last?.sources == [0])

    desktop.drag(window, to: 0)
    try desktop.commit(TwoGPUDesktop.linear, to: surface)
    desktop.drag(window, to: 700)
    #expect(desktop.carried == [[1]])
}

/// A client that keeps drawing in a layout the GPU showing its window does
/// not sample leaves that GPU on the carried image: nothing more is carried,
/// and its stale commits are counted for the report.
@MainActor
@Test func aClientIgnoringFeedbackKeepsTheCarriedImage() throws {
    let desktop = try TwoGPUDesktop()
    let (surface, window) = try desktop.window(at: 0, id: 9_005)
    try desktop.commit(TwoGPUDesktop.leftTiled, to: surface)
    desktop.drag(window, to: 700)
    for _ in 0..<3 { try desktop.commit(TwoGPUDesktop.leftTiled, to: surface) }
    #expect(desktop.carried == [[1]])
    #expect(surface.carriage?.staleCommits == 3)
    try desktop.commit(TwoGPUDesktop.rightTiled, to: surface)
    #expect(surface.carriage?.staleCommits == 0)
}
