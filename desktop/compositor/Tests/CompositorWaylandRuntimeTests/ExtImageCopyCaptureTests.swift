import CompositorDisplayPlanning
import Glibc
import CompositorServer
import CompositorServerTypes
import Testing
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch
import WaylandTestSupport

@testable import CompositorWaylandRuntime

/// BGRA rows of one color, standing in for a finished copy.
private final class SolidPixels: RenderFrameCopyPixels {
    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    var rowBytes: Int { width * 4 }

    func withRows(_ body: (borrowing Span<UInt8>) -> Bool) -> Bool {
        let bytes = [UInt8](repeating: 0x7f, count: rowBytes * height)
        return body(bytes.span)
    }

    func copy(into destination: UnsafeMutableRawBufferPointer, stride: Int) -> Bool {
        for row in 0..<height {
            for byte in 0..<width * 4 { unsafe destination[row * stride + byte] = 0x7f }
        }
        return true
    }
}

/// ext-image-copy-capture at the wire, over an output source and a render
/// service that records frame copies: a session tells the client its
/// buffers, its first frame copies what the output shows, and each later
/// frame waits for a change and reports what changed.
@MainActor
@Suite struct ExtImageCopyCaptureTests {
    private static let outputID: UInt64 = 41
    private static let width: Int32 = 64
    private static let height: Int32 = 48

    /// Object ids the client mints.
    private enum ID {
        static let shm: UInt32 = 3
        static let output: UInt32 = 4
        static let sources: UInt32 = 5
        static let manager: UInt32 = 6
        static let source: UInt32 = 7
        static let session: UInt32 = 8
        static let pool: UInt32 = 9
        static let buffer: UInt32 = 10
        static let firstFrame: UInt32 = 11
        static let secondFrame: UInt32 = 12
        /// A window session binds these in place of the output and its
        /// source manager: clients mint ids in order.
        static let list: UInt32 = 4
        static let toplevelSources: UInt32 = 5
    }

    /// Session events: `buffer_size`, `shm_format`, `dmabuf_device`,
    /// `dmabuf_format`, `done`, `stopped`. Frame events: `transform`,
    /// `damage`, `presentation_time`, `ready`, `failed`.
    private enum Event {
        static let bufferSize: UInt16 = 0
        static let shmFormat: UInt16 = 1
        static let dmabufFormat: UInt16 = 3
        static let done: UInt16 = 4
        static let stopped: UInt16 = 5
        static let damage: UInt16 = 1
        static let presentationTime: UInt16 = 2
        static let ready: UInt16 = 3
        static let failed: UInt16 = 4
    }

    @MainActor
    private final class Scene {
        let graph = WaylandTestGraph()
        let service = RenderServiceSpy()
        let publisher = TestScenePublisher()
        let router: BitmeadowWaylandRouter
        let frameCopies: FrameCopyScheduler
        let driver: RouterRenderDriver
        let manager: ExtImageCopyCaptureManager
        let client: WaylandTestClient
        private let dmabuf = ZwpLinuxDmabuf()
        /// The registry lists its globals to a client once.
        private lazy var globals = client.globals()
        /// The window a toplevel source captures, and its layers.
        var window: Window?
        static let windowLayers = WindowCaptureLayers(
            contextID: 9, rootLayerID: 77, outputID: ExtImageCopyCaptureTests.outputID, x: 10,
            y: 20, width: 32, height: 24, scale: 1)
        private var nextSubmission: UInt64 = 1

        init() throws {
            router = try #require(BitmeadowWaylandRouter())
            graph.server.renderService = service
            graph.server.renderDevices = [0: RenderServiceSpy.deviceFacts]
            graph.server.scenePublisher = publisher
            var mode = WireDisplayMode()
            mode.pixelWidth = UInt32(ExtImageCopyCaptureTests.width)
            mode.pixelHeight = UInt32(ExtImageCopyCaptureTests.height)
            mode.refreshMhz = 60_000
            let state = OutputState(
                id: ExtImageCopyCaptureTests.outputID, name: "CAP-1", mode: mode)
            graph.server.applyDisplay(state, primary: true)
            WlOutput(state: state).register(in: router)
            frameCopies = FrameCopyScheduler(server: graph.server)
            driver = RouterRenderDriver(server: graph.server, frameCopies: frameCopies)
            manager = ExtImageCopyCaptureManager(server: graph.server)
            manager.capture = driver
            router.addGlobal(
                ExtOutputImageCaptureSourceManagerV1Server.global(
                    implementation: ExtOutputImageCaptureSourceManager()))
            router.addGlobal(ExtImageCopyCaptureManagerV1Server.global(implementation: manager))
            let list = ExtForeignToplevelList(server: graph.server)
            list.register(in: router)
            router.addGlobal(
                ExtForeignToplevelImageCaptureSourceManagerV1Server.global(
                    implementation: ExtForeignToplevelImageCaptureSourceManager(list: list)))
            dmabuf.delegate = driver
            dmabuf.register(in: router)
            client = try #require(WaylandTestClient(display: router.display))
            manager.windowLayers = { [unowned self] id in
                id == self.window?.id ? Self.windowLayers : nil
            }
            manager.start()
        }

        /// Map a window, list it, and open a session on it; returns the
        /// session's events.
        func openWindowSession() throws -> [WireMessage] {
            let window = graph.server.createWindow(source: .xdg)
            window.managedAppWindow = true
            window.title = "captured"
            window.mapped = true
            graph.server.drainChanges()
            self.window = window
            var request = WireBuilder()
            for (interface, id) in [
                ("wl_shm", ID.shm), ("ext_foreign_toplevel_list_v1", ID.list),
                ("ext_foreign_toplevel_image_capture_source_manager_v1", ID.toplevelSources),
                ("ext_image_copy_capture_manager_v1", ID.manager),
            ] {
                let global = try #require(globals.first { $0.interface == interface })
                request.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
                    $0.uint(global.name)
                    $0.string(interface)
                    $0.uint(global.version)
                    $0.newId(id)
                }
            }
            client.send(request)
            client.pump()
            let listed = client.drainEvents()
            let handle = try #require(WireMessage.first(listed, object: ID.list, opcode: 0)?.u32(0))
            var open = WireBuilder()
            open.message(object: ID.toplevelSources, opcode: 0) {
                $0.newId(ID.source)
                $0.object(handle)
            }
            open.message(object: ID.manager, opcode: 0) {
                $0.newId(ID.session)
                $0.object(ID.source)
                $0.uint(0)
            }
            let layers = Self.windowLayers
            let size = Int32(layers.pixelWidth * layers.pixelHeight * 4)
            open.message(object: ID.shm, opcode: 0) {
                $0.newId(ID.pool)
                $0.int(size)
            }
            open.message(object: ID.pool, opcode: 0) {
                $0.newId(ID.buffer)
                $0.int(0)
                $0.int(Int32(layers.pixelWidth))
                $0.int(Int32(layers.pixelHeight))
                $0.int(Int32(layers.pixelWidth) * 4)
                $0.uint(WlShmFormat.argb8888.rawValue)
            }
            let memory = OwnedTestFD(unsafe memfd_create("ext-image-copy-capture", 0))
            #expect(ftruncate(memory.rawValue, off_t(size)) == 0)
            try client.send(open, fds: memory)
            client.pump()
            return client.drainEvents()
        }

        /// The renderer finishes the last layer copy; returns the client's
        /// events.
        func finishLayerCopy() -> [WireMessage] {
            let copy = service.layerCopies[service.layerCopies.count - 1]
            copy.completion(
                .copied(
                    SolidPixels(
                        width: Int(Self.windowLayers.pixelWidth),
                        height: Int(Self.windowLayers.pixelHeight))))
            client.pump()
            return client.drainEvents()
        }

        /// Bind the globals, open a session on the output, and make a buffer;
        /// returns the session's events.
        func openSession() throws -> [WireMessage] {
            var request = WireBuilder()
            for (interface, id) in [
                ("wl_shm", ID.shm), ("wl_output", ID.output),
                ("ext_output_image_capture_source_manager_v1", ID.sources),
                ("ext_image_copy_capture_manager_v1", ID.manager),
            ] {
                let global = try #require(globals.first { $0.interface == interface })
                request.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
                    $0.uint(global.name)
                    $0.string(interface)
                    $0.uint(global.version)
                    $0.newId(id)
                }
            }
            request.message(object: ID.sources, opcode: 0) {
                $0.newId(ID.source)
                $0.object(ID.output)
            }
            request.message(object: ID.manager, opcode: 0) {
                $0.newId(ID.session)
                $0.object(ID.source)
                $0.uint(0)
            }
            let size = Int32(ExtImageCopyCaptureTests.width * ExtImageCopyCaptureTests.height * 4)
            request.message(object: ID.shm, opcode: 0) {
                $0.newId(ID.pool)
                $0.int(size)
            }
            request.message(object: ID.pool, opcode: 0) {
                $0.newId(ID.buffer)
                $0.int(0)
                $0.int(ExtImageCopyCaptureTests.width)
                $0.int(ExtImageCopyCaptureTests.height)
                $0.int(ExtImageCopyCaptureTests.width * 4)
                $0.uint(WlShmFormat.xrgb8888.rawValue)
            }
            let memory = OwnedTestFD(unsafe memfd_create("ext-image-copy-capture", 0))
            #expect(ftruncate(memory.rawValue, off_t(size)) == 0)
            try client.send(request, fds: memory)
            client.pump()
            return client.drainEvents()
        }

        /// Name `buffer` a DMA-BUF of the output's size, through the global
        /// bound as `global`.
        func makeDmabuf(_ buffer: UInt32, global id: UInt32, params: UInt32) throws {
            var bind = WireBuilder()
            let global = try #require(
                globals.first { $0.interface == "zwp_linux_dmabuf_v1" })
            bind.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
                $0.uint(global.name)
                $0.string(global.interface)
                $0.uint(global.version)
                $0.newId(id)
            }
            let format = try #require(RenderServiceSpy.deviceFacts.sampledFormats.first)
            let stride = UInt32(ExtImageCopyCaptureTests.width * 4)
            let size = off_t(stride) * off_t(ExtImageCopyCaptureTests.height)
            let memory = OwnedTestFD(unsafe memfd_create("capture-dmabuf", UInt32(MFD_CLOEXEC)))
            try #require(memory.rawValue >= 0 && ftruncate(memory.rawValue, size) == 0)
            bind.request(object: id, opcode: ZwpLinuxDmabufV1RequestOpcode.createParams) {
                $0.newId(params)
            }
            bind.request(object: params, opcode: ZwpLinuxBufferParamsV1RequestOpcode.add) {
                $0.uint(0)
                $0.uint(0)
                $0.uint(stride)
                $0.uint(UInt32(format.modifier >> 32))
                $0.uint(UInt32(truncatingIfNeeded: format.modifier))
            }
            bind.request(object: params, opcode: ZwpLinuxBufferParamsV1RequestOpcode.createImmed) {
                $0.newId(buffer)
                $0.int(ExtImageCopyCaptureTests.width)
                $0.int(ExtImageCopyCaptureTests.height)
                $0.uint(format.format)
                $0.uint(0)
            }
            try client.send(bind, fds: memory)
            client.pump()
        }

        func destroy(frame id: UInt32) {
            var destroy = WireBuilder()
            destroy.message(object: id, opcode: 0) { _ in }
            client.send(destroy)
            client.pump()
        }

        /// Make frame `id`, attach `buffer`, which lacks `stale`, and capture.
        func capture(frame id: UInt32, into buffer: UInt32 = ID.buffer, stale: [WlRect] = []) {
            var request = WireBuilder()
            request.message(object: ID.session, opcode: 0) { $0.newId(id) }
            request.message(object: id, opcode: 1) { $0.object(buffer) }
            for rect in stale {
                request.message(object: id, opcode: 2) {
                    $0.int(rect.x)
                    $0.int(rect.y)
                    $0.int(rect.width)
                    $0.int(rect.height)
                }
            }
            request.message(object: id, opcode: 3) { _ in }
            client.send(request)
            client.pump()
        }

        /// The renderer shows output frame `frame` with `damage` and finishes
        /// the copy the capture asked for; returns the client's events.
        func show(frame: UInt64, damage: [RenderCaptureRegion]?) -> [WireMessage] {
            let copy = service.frameCopies[service.frameCopies.count - 1]
            let submission = DisplaySubmissionID(
                outputID: ExtImageCopyCaptureTests.outputID, outputGeneration: 1,
                serial: nextSubmission)
            nextSubmission += 1
            frameCopies.noteTaken(
                RenderTakenCopies(ids: [copy.id], frame: frame, damage: damage),
                submission: submission,
                directScanout: false)
            copy.completion(
                .copied(
                    SolidPixels(
                        width: Int(ExtImageCopyCaptureTests.width),
                        height: Int(ExtImageCopyCaptureTests.height))))
            frameCopies.notePresented(
                submission,
                presentationNs: 3_000_000_123, sequence: frame)
            client.pump()
            return client.drainEvents()
        }
    }

    private func damage(_ events: [WireMessage], frame: UInt32) -> [[Int32]] {
        events.filter { $0.objectId == frame && $0.opcode == Event.damage }.map {
            [$0.i32(0), $0.i32(4), $0.i32(8), $0.i32(12)]
        }
    }

    @Test func aSessionAdvertisesTheOutputsBuffers() throws {
        let scene = try Scene()
        let events = try scene.openSession().filter { $0.objectId == ID.session }
        let size = try #require(events.first { $0.opcode == Event.bufferSize })
        #expect(size.u32(0) == UInt32(Self.width) && size.u32(4) == UInt32(Self.height))
        #expect(
            Set(events.filter { $0.opcode == Event.shmFormat }.map { $0.u32(0) })
                == [WlShmFormat.xrgb8888.rawValue, WlShmFormat.argb8888.rawValue])
        #expect(events.contains { $0.opcode == Event.dmabufFormat })
        #expect(events.last?.opcode == Event.done)
    }

    @Test func theFirstFrameCopiesNowAndLaterFramesWaitAndReportTheirDamage() throws {
        let scene = try Scene()
        _ = try scene.openSession()

        scene.capture(frame: ID.firstFrame)
        let first = try #require(scene.service.frameCopies.last?.request)
        #expect(!first.waitsForChange)
        #expect(
            scene.graph.server.layout.display(id: Self.outputID)?.clock.hasDemand == true)
        let firstEvents = scene.show(frame: 5, damage: [])
        #expect(
            damage(firstEvents, frame: ID.firstFrame)
                == [[0, 0, Self.width, Self.height]])
        #expect(
            firstEvents.contains { $0.objectId == ID.firstFrame && $0.opcode == Event.ready })
        let time = try #require(
            firstEvents.first {
                $0.objectId == ID.firstFrame && $0.opcode == Event.presentationTime
            })
        #expect(time.u32(4) == 3 && time.u32(8) == 123)

        var destroy = WireBuilder()
        destroy.message(object: ID.firstFrame, opcode: 0) { _ in }
        scene.client.send(destroy)
        scene.client.pump()
        scene.capture(frame: ID.secondFrame)
        let second = try #require(scene.service.frameCopies.last?.request)
        #expect(second.waitsForChange)
        let secondEvents = scene.show(
            frame: 6, damage: [RenderCaptureRegion(x: 10, y: 12, width: 4, height: 2)])
        #expect(damage(secondEvents, frame: ID.secondFrame) == [[10, 12, 4, 2]])
        #expect(
            secondEvents.contains { $0.objectId == ID.secondFrame && $0.opcode == Event.ready })
    }

    /// A capture keeps what its DMA-BUF holds only once a frame of the session
    /// filled the buffer, and not after one that failed.
    @Test func aFilledBufferKeepsWhatItsClientDoesNotCallStale() throws {
        let scene = try Scene()
        _ = try scene.openSession()
        let buffer: UInt32 = 13
        try scene.makeDmabuf(buffer, global: 11, params: 12)
        func contents() -> RenderCopyContents? {
            scene.service.frameCopies.last?.request.contents
        }
        scene.capture(frame: 14, into: buffer)
        #expect(scene.service.frameCopies.count == 1 && contents() == nil)
        _ = scene.show(frame: 5, damage: nil)
        scene.destroy(frame: 14)

        scene.capture(
            frame: 15, into: buffer, stale: [WlRect(x: 1, y: 2, width: 3, height: 4)])
        #expect(
            contents()
                == RenderCopyContents(
                    frame: 5, stale: [RenderCaptureRegion(x: 1, y: 2, width: 3, height: 4)]))
        scene.service.frameCopies.last?.completion(.failed)
        scene.destroy(frame: 15)

        scene.capture(frame: 16, into: buffer)
        #expect(scene.service.frameCopies.count == 3 && contents() == nil)
        // A buffer in shared memory is written whole.
        _ = scene.show(frame: 6, damage: nil)
        scene.destroy(frame: 16)
        for frame in [UInt32(17), 18] {
            scene.capture(frame: frame)
            #expect(contents() == nil)
            _ = scene.show(frame: UInt64(frame), damage: nil)
            scene.destroy(frame: frame)
        }
    }

    @Test func aFrameAfterASkippedFrameReportsEverything() throws {
        let scene = try Scene()
        _ = try scene.openSession()
        scene.capture(frame: ID.firstFrame)
        _ = scene.show(frame: 5, damage: nil)
        var destroy = WireBuilder()
        destroy.message(object: ID.firstFrame, opcode: 0) { _ in }
        scene.client.send(destroy)
        scene.client.pump()

        scene.capture(frame: ID.secondFrame)
        let events = scene.show(
            frame: 7, damage: [RenderCaptureRegion(x: 1, y: 1, width: 1, height: 1)])
        #expect(damage(events, frame: ID.secondFrame) == [[0, 0, Self.width, Self.height]])
    }

    @Test func removingTheOutputStopsTheSessionAndFailsItsFrame() throws {
        let scene = try Scene()
        _ = try scene.openSession()
        scene.capture(frame: ID.firstFrame)
        scene.manager.outputRemoved(Self.outputID)
        let events = scene.client.drainEvents()
        #expect(events.contains { $0.objectId == ID.session && $0.opcode == Event.stopped })
        let failed = try #require(
            events.first { $0.objectId == ID.firstFrame && $0.opcode == Event.failed })
        #expect(failed.u32(0) == ExtImageCopyCaptureFrameV1FailureReason.stopped.rawValue)
    }

    @Test func aSecondFrameWhileOneIsAliveIsAProtocolError() throws {
        let scene = try Scene()
        _ = try scene.openSession()
        var request = WireBuilder()
        request.message(object: ID.session, opcode: 0) { $0.newId(ID.firstFrame) }
        request.message(object: ID.session, opcode: 0) { $0.newId(ID.secondFrame) }
        scene.client.send(request)
        scene.client.pump()
        let error = try #require(
            WireMessage.first(scene.client.drainEvents(), object: 1, opcode: 0))
        #expect(error.u32(0) == ID.session)
        #expect(error.u32(4) == ExtImageCopyCaptureSessionV1Error.duplicateFrame.rawValue)
    }

    @Test func aWindowSessionCopiesItsLayersNowThenWhenItChanges() throws {
        let scene = try Scene()
        let events = try scene.openWindowSession().filter { $0.objectId == ID.session }
        let size = try #require(events.first { $0.opcode == Event.bufferSize })
        #expect(size.u32(0) == 32 && size.u32(4) == 24)

        scene.capture(frame: ID.firstFrame)
        let first = try #require(scene.service.layerCopies.last?.request)
        #expect(first.contextID == 9 && first.rootLayerID == 77)
        #expect(first.logicalX == 10 && first.logicalY == 20)
        #expect(first.width == 32 && first.height == 24)
        let firstEvents = scene.finishLayerCopy()
        #expect(damage(firstEvents, frame: ID.firstFrame) == [[0, 0, 32, 24]])
        #expect(
            firstEvents.contains { $0.objectId == ID.firstFrame && $0.opcode == Event.ready })

        var destroy = WireBuilder()
        destroy.message(object: ID.firstFrame, opcode: 0) { _ in }
        scene.client.send(destroy)
        scene.client.pump()
        scene.capture(frame: ID.secondFrame)
        #expect(scene.service.layerCopies.count == 1, "a later frame waits for the window")
        scene.manager.windowContentChanged(contextID: 8)
        #expect(scene.service.layerCopies.count == 1, "another window's change leaves it waiting")
        scene.manager.windowContentChanged(contextID: 9)
        #expect(scene.service.layerCopies.count == 2)
        let secondEvents = scene.finishLayerCopy()
        #expect(
            secondEvents.contains { $0.objectId == ID.secondFrame && $0.opcode == Event.ready })
    }

    @Test func closingTheWindowStopsItsSession() throws {
        let scene = try Scene()
        _ = try scene.openWindowSession()
        scene.capture(frame: ID.firstFrame)
        let window = try #require(scene.window)
        _ = scene.graph.server.destroyWindow(id: window.id)
        scene.graph.server.drainChanges()
        let events = scene.client.drainEvents()
        #expect(events.contains { $0.objectId == ID.session && $0.opcode == Event.stopped })
        #expect(events.contains { $0.objectId == ID.firstFrame && $0.opcode == Event.failed })
    }
}
