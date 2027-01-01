@testable import CompositorXwayland
import Foundation
import Glibc
import CompositorServer
import CompositorWindowManager
import CompositorWindowScene
import Layers
import Testing
import WaylandServer
import WaylandTestSupport

@testable import CompositorWaylandRuntime

/// Releasing the Wayland runtime is the only teardown it needs: whatever its
/// clients are in the middle of, the release disconnects them while the graph
/// their resources' destroy handlers reach is alive, and then frees the graph.
/// These run under the address and undefined-behavior sanitizer lanes, where a
/// handler reaching freed state traps.
@MainActor
@Suite(.serialized)
struct WaylandRuntimeReleaseTests {
    /// Weak references to the graph and model a released runtime owned.
    private struct Released {
        weak var graph: WaylandRouterRuntime?
        weak var model: RouterModel?
    }

    /// Builds the production facade over a fresh server and lets `drive` put
    /// clients into a state through it, then releases it and expects the
    /// graph, the model, and every client's connection to be gone. Only
    /// `drive` holds the runtime, so nothing in the test keeps it alive.
    private static func release(
        after drive: (WaylandRuntime) throws -> [WaylandTestClient]
    ) throws {
        let server = BitmeadowCompositorServer()
        var runtime = WaylandRuntime(
            server: server, windowManager: WindowManager(server: server),
            author: WindowSceneAuthor(commitSinkFactory: { InMemoryCommitSink() }))
        var released = Released()
        let clients = try {
            let runtime = try #require(runtime)
            released = Released(graph: runtime.routerRuntime, model: runtime.routerRuntime.model)
            return try drive(runtime)
        }()
        runtime = nil
        #expect(released.graph == nil, "the router graph outlived its runtime")
        #expect(released.model == nil, "the router model outlived its runtime")
        for client in clients {
            #expect(client.serverClosedConnection())
        }
    }

    private static func bind(
        _ builder: inout WireBuilder, _ interface: String, _ id: UInt32,
        _ globals: [(name: UInt32, interface: String, version: UInt32)]
    ) throws {
        let global = try #require(
            globals.first { $0.interface == interface }, "\(interface) is advertised")
        builder.message(object: 2, opcode: 0) {
            $0.uint(global.name)
            $0.string(interface)
            $0.uint(global.version)
            $0.newId(id)
        }
    }

    private static func surface(
        in compositor: WlCompositor, withWireObjectID wireObjectID: UInt32
    ) -> WlSurface? {
        compositor.liveSurfaceIDs.lazy
            .compactMap { compositor.surface(id: $0) }
            .first { $0.protocolResource?.objectID == wireObjectID }
    }

    /// The wire ids a data-device client uses.
    private enum DataClient {
        static let compositor: UInt32 = 3
        static let seat: UInt32 = 4
        static let manager: UInt32 = 5
        static let surface: UInt32 = 6
        static let pointer: UInt32 = 7
        static let source: UInt32 = 8
        static let device: UInt32 = 9
    }

    /// Connects a client with a surface, a pointer, a text data source, and a
    /// data device, and presses a button on the surface. Returns the client
    /// and the press's serial. A drag source offers actions; a selection
    /// source may not.
    private static func connectDataClient(
        to graph: WaylandRouterRuntime, dragSource: Bool
    ) throws -> (client: WaylandTestClient, serial: UInt32) {
        graph.seat.updateCapabilities(pointer: true, keyboard: true, touch: false)
        let client = try #require(WaylandTestClient(display: graph.router.display))
        let globals = client.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", DataClient.compositor, globals)
        try bind(&setup, "wl_seat", DataClient.seat, globals)
        try bind(&setup, "wl_data_device_manager", DataClient.manager, globals)
        setup.message(object: DataClient.compositor, opcode: 0) { $0.newId(DataClient.surface) }
        setup.message(object: DataClient.seat, opcode: 0) { $0.newId(DataClient.pointer) }
        setup.message(object: DataClient.manager, opcode: 0) { $0.newId(DataClient.source) }
        setup.message(object: DataClient.manager, opcode: 1) {
            $0.newId(DataClient.device)
            $0.object(DataClient.seat)
        }
        setup.message(object: DataClient.source, opcode: 0) { $0.string("text/plain") }
        if !dragSource {
            setup.message(object: DataClient.source, opcode: 0) { $0.string("text/html") }
        }
        if dragSource {
            setup.message(object: DataClient.source, opcode: 2) { $0.uint(1 | 2) }
        }
        #expect(client.send(setup))
        client.pump()
        _ = client.drainEvents()

        let surface = try #require(
            surface(in: graph.compositor, withWireObjectID: DataClient.surface))
        let clientKey = try #require(surface.protocolResource?.clientID)
        _ = graph.seat.pointerEnter(surface, surfaceX: 4, surfaceY: 5)
        let serial = graph.seat.pointerButton(
            clientKey: clientKey, surface: surface, timeMsec: 10, button: 0x110, state: 1)
        #expect(serial != 0)
        graph.router.flushClients()
        _ = client.drainEvents()
        return (client, serial)
    }

    @Test func releasingMidDragDisconnectsTheClients() throws {
        try Self.release { runtime in
            let graph = runtime.routerRuntime
            let (client, serial) = try Self.connectDataClient(to: graph, dragSource: true)
            var start = WireBuilder()
            start.message(object: DataClient.device, opcode: 0) {
                $0.object(DataClient.source)
                $0.object(DataClient.surface)
                $0.object(0)
                $0.uint(serial)
            }
            #expect(client.send(start))
            client.pump()
            #expect(graph.dataDevice.dragActive)
            return [client]
        }
    }

    /// One client owns the selection; another receives it through a
    /// data-control offer, which hands the owner the transfer's pipe.
    @Test func releasingMidSelectionTransferDisconnectsBothEnds() throws {
        var pipeEnds: [Int32] = [-1, -1]
        try #require(unsafe pipe2(&pipeEnds, O_CLOEXEC | O_NONBLOCK) == 0)
        let readEnd = OwnedTestFD(pipeEnds[0])
        let writeEnd = OwnedTestFD(pipeEnds[1])
        try Self.release { runtime in
            let graph = runtime.routerRuntime
            let (owner, serial) = try Self.connectDataClient(to: graph, dragSource: false)
            var select = WireBuilder()
            select.message(object: DataClient.device, opcode: 1) {
                $0.object(DataClient.source)
                $0.uint(serial)
            }
            #expect(owner.send(select))
            owner.pump()
            #expect(graph.dataDevice.currentSelection != nil)
            let target = try #require(
                Self.surface(in: graph.compositor, withWireObjectID: DataClient.surface))
            let key = try #require(target.protocolResource?.clientID)
            graph.dataDevice.deliverSelection(toClient: key)
            let projection = owner.drainEvents()
            let selectionEvent = try #require(
                projection.last { $0.objectId == DataClient.device && $0.opcode == 5 })
            let selectionID = selectionEvent.u32(0)
            #expect(
                projection.contains {
                    $0.objectId == DataClient.device && $0.opcode == 0 && $0.u32(0) == selectionID
                })
            let offeredMimes = projection.filter { $0.objectId == selectionID && $0.opcode == 0 }
            #expect(Set(offeredMimes.compactMap { $0.string(0) }) == ["text/plain", "text/html"])

            let reader = try #require(WaylandTestClient(display: graph.router.display))
            let globals = reader.globals()
            let manager: UInt32 = 3
            let seat: UInt32 = 4
            let device: UInt32 = 5
            var setup = WireBuilder()
            try Self.bind(&setup, "ext_data_control_manager_v1", manager, globals)
            try Self.bind(&setup, "wl_seat", seat, globals)
            setup.message(object: manager, opcode: 1) {
                $0.newId(device)
                $0.object(seat)
            }
            #expect(reader.send(setup))
            reader.pump()
            let offered = reader.drainEvents()
            let offer = try #require(WireMessage.first(offered, object: device, opcode: 0)).u32(0)

            let mimes = offered.filter { $0.objectId == offer && $0.opcode == 0 }
            #expect(Set(mimes.compactMap { $0.string(0) }) == ["text/plain", "text/html"])
            let selection = try #require(WireMessage.first(offered, object: device, opcode: 1))
            #expect(selection.u32(0) == offer)

            var receive = WireBuilder()
            receive.message(object: offer, opcode: 0) { $0.string("text/plain") }
            try reader.send(receive, fds: writeEnd)
            reader.pump()
            graph.router.flushClients()
            let sent = try owner.receiveEvents()
            let send = try #require(
                WireMessage.first(sent.messages, object: DataClient.source, opcode: 1))
            #expect(send.string(0) == "text/plain")
            try #require(sent.rights.count == 1)
            var payload: UInt8 = 42
            try sent.rights[0].withDescriptor { destination in
                let flags = fcntl(destination, F_GETFD)
                try #require(flags >= 0)
                #expect(flags & FD_CLOEXEC != 0)
                let written = unsafe write(destination, &payload, 1)
                try #require(written == 1)
            }
            var received: UInt8 = 0
            let count = unsafe read(readEnd.rawValue, &received, 1)
            try #require(count == 1)
            #expect(received == payload)
            return [owner, reader]
        }
        withExtendedLifetime(readEnd) {}
    }

    @Test(arguments: [nil, UInt64(0x1_0000_0007)])
    func presentationFeedbackCarriesOnlyTheRetraceCounter(_ count: UInt64?) throws {
        try Self.release { runtime in
            let graph = runtime.routerRuntime
            let client = try #require(WaylandTestClient(display: graph.router.display))
            let globals = client.globals()
            var setup = WireBuilder()
            try Self.bind(&setup, "wl_compositor", 3, globals)
            try Self.bind(&setup, "wp_presentation", 4, globals)
            setup.message(object: 3, opcode: 0) { $0.newId(5) }
            setup.message(object: 4, opcode: 1) {
                $0.object(5)
                $0.newId(6)
            }
            setup.message(object: 5, opcode: 6) { _ in }
            #expect(client.send(setup))
            client.pump()
            _ = client.drainEvents()
            let surface = try #require(Self.surface(in: graph.compositor, withWireObjectID: 5))
            surface.renderClientSurfaceID = 300
            graph.compositor.submitFrame(
                outputID: 1, outputGeneration: 4, submissionID: 9,
                contributions: [
                    .direct(clientSurfaceID: 300, content: nil, width: 640, height: 480)
                ],
                shownRootSurfaceIDs: [])
            runtime.notePresented(
                .init(outputID: 1, outputGeneration: 4, serial: 9),
                3_000_000_000, 16_666_666, 42, refreshCount: count,
                variableRefresh: false, hardwareFlip: true)
            client.pump()
            let events = client.drainEvents()
            let presented = try #require(WireMessage.first(events, object: 6, opcode: 1))
            let sequence = UInt64(presented.u32(16)) << 32 | UInt64(presented.u32(20))
            #expect(sequence == (count ?? 0))
            return [client]
        }
    }

    @Test func theLockClientWaitsForTheSubmittedBlankOnEveryLiveOutput() throws {
        try Self.release { runtime in
            runtime.appliedOutputBindings([1: 4, 2: 5])
            let client = try #require(
                WaylandTestClient(display: runtime.routerRuntime.router.display))
            var setup = WireBuilder()
            try Self.bind(&setup, "ext_session_lock_manager_v1", 3, client.globals())
            setup.message(object: 3, opcode: 1) { $0.newId(4) }
            #expect(client.send(setup))
            client.pump()
            #expect(client.drainEvents().allSatisfy { $0.objectId != 4 })
            runtime.noteSubmitted(
                runtime.latchFrame(outputID: 1),
                as: .init(outputID: 1, outputGeneration: 4, serial: 8),
                contributions: [], clientDriven: false)
            runtime.notePresented(
                .init(outputID: 1, outputGeneration: 4, serial: 8),
                1_000, 16_666_667, 1, refreshCount: nil,
                variableRefresh: false, hardwareFlip: false)
            client.pump()
            #expect(client.drainEvents().allSatisfy { $0.objectId != 4 })
            // A rejected frame reported no submission. Disable the other
            // binding with no further flips and observe the wire event.
            runtime.appliedOutputBindings([1: 4])
            client.pump()
            #expect(client.drainEvents().filter { $0.objectId == 4 }.map(\.opcode) == [0])
            return [client]
        }
    }

    /// A frame composed before the lock shows the desktop, so neither its
    /// late acceptance nor its flip says the output is covered.
    @Test func aFrameLatchedBeforeTheLockCannotCoverIt() throws {
        try Self.release { runtime in
            runtime.appliedOutputBindings([1: 4])
            let client = try #require(
                WaylandTestClient(display: runtime.routerRuntime.router.display))
            let unlocked = runtime.latchFrame(outputID: 1)
            var setup = WireBuilder()
            try Self.bind(&setup, "ext_session_lock_manager_v1", 3, client.globals())
            setup.message(object: 3, opcode: 1) { $0.newId(4) }
            #expect(client.send(setup))
            client.pump()
            @MainActor func show(_ latched: LatchedFrame, as submission: UInt64) -> [WireMessage] {
                runtime.noteSubmitted(
                    latched, as: .init(outputID: 1, outputGeneration: 4, serial: submission),
                    contributions: [], clientDriven: false)
                runtime.notePresented(
                    .init(outputID: 1, outputGeneration: 4, serial: submission),
                    submission * 1_000, 16_666_667, submission,
                    refreshCount: nil, variableRefresh: false, hardwareFlip: false)
                client.pump()
                return client.drainEvents().filter { $0.objectId == 4 }
            }
            #expect(show(unlocked, as: 1).isEmpty)
            #expect(show(runtime.latchFrame(outputID: 1), as: 2).map(\.opcode) == [0])
            return [client]
        }
    }

    @Test func releasingMidLockDisconnectsTheLockClient() throws {
        try Self.release { runtime in
            runtime.applyOutput(
                testOutput(id: 1, pixelWidth: 640, pixelHeight: 480, name: "LOCK-1"))
            let graph = runtime.routerRuntime
            let client = try #require(WaylandTestClient(display: graph.router.display))
            let globals = client.globals()
            let manager: UInt32 = 3
            let compositor: UInt32 = 4
            let output: UInt32 = 5
            let lock: UInt32 = 6
            let surface: UInt32 = 7
            let lockSurface: UInt32 = 8
            var setup = WireBuilder()
            try Self.bind(&setup, "ext_session_lock_manager_v1", manager, globals)
            try Self.bind(&setup, "wl_compositor", compositor, globals)
            try Self.bind(&setup, "wl_output", output, globals)
            setup.message(object: manager, opcode: 1) { $0.newId(lock) }
            setup.message(object: compositor, opcode: 0) { $0.newId(surface) }
            setup.message(object: lock, opcode: 1) {
                $0.newId(lockSurface)
                $0.object(surface)
                $0.object(output)
            }
            #expect(client.send(setup))
            client.pump()
            #expect(graph.model.sessionLockGate.isActive())
            #expect(graph.sessionLock.currentLock != nil)
            return [client]
        }
    }

    @Test func releasingWithASecurityContextListeningClosesItsListener() throws {
        let path =
            "/tmp/bitmeadow-release-security-\(getpid())-\(UInt32.random(in: 0...UInt32.max))"
        defer { _ = unsafe unlink(path) }
        var pipeEnds: [Int32] = [-1, -1]
        try #require(unsafe pipe2(&pipeEnds, O_CLOEXEC) == 0)
        let closeWrite = OwnedTestFD(pipeEnds[1])
        try Self.release { runtime in
            let graph = runtime.routerRuntime
            let client = try #require(WaylandTestClient(display: graph.router.display))
            let globals = client.globals()
            let manager: UInt32 = 3
            let context: UInt32 = 4
            let listening = try #require(Self.listeningSocket(at: path))
            var create = WireBuilder()
            try Self.bind(&create, "wp_security_context_manager_v1", manager, globals)
            create.message(object: manager, opcode: 1) { $0.newId(context) }
            // The descriptors the server received are its own; the test's
            // copies close once sent, so only the listener holds them open.
            try client.send(create, fds: OwnedTestFD(listening), OwnedTestFD(pipeEnds[0]))
            var commit = WireBuilder()
            commit.message(object: context, opcode: 1) { $0.string("cloud.bitmeadow.test") }
            commit.message(object: context, opcode: 4) { _ in }
            #expect(client.send(commit))
            client.pump()
            let probe = try #require(Self.connect(to: path))
            _ = Glibc.close(probe)
            return [client]
        }
        // Observed from the peers: the socket refuses connections, and the
        // close pipe has lost its reader.
        #expect(Self.connect(to: path) == nil)
        var poll = pollfd(fd: closeWrite.rawValue, events: Int16(POLLOUT), revents: 0)
        #expect(unsafe Glibc.poll(&poll, 1, 0) == 1)
        #expect(poll.revents & Int16(POLLERR) != 0)
    }

    /// Brings real Xwayland up the way the compositor does, with an X client
    /// connected and its window manager running, then releases the runtime:
    /// the window manager disconnects, the X server is terminated and reaped,
    /// and the display number is given up.
    @Test func releasingWithXwaylandRunningEndsTheXServer() async throws {
        let executable = "/usr/bin/Xwayland"
        try #require(unsafe access(executable, X_OK) == 0, "the role installs Xwayland")
        try Self.ensurePrivateRuntimeDirectory()
        let clock = ContinuousClock()
        var server: pid_t = 0
        var number: UInt32 = 0
        var xClient: Int32 = -1
        defer { if xClient >= 0 { _ = Glibc.close(xClient) } }
        try Self.release { wayland in
            wayland.applyOutput(testOutput(id: 1, pixelWidth: 640, pixelHeight: 480, name: "X-1"))
            try #require(wayland.bringUpXwayland(executablePath: executable, traceEnabled: true))
            let display = try #require(unsafe getenv("DISPLAY").map { unsafe String(cString: $0) })
            number = try #require(UInt32(display.dropFirst()))

            // An X client's connection is the first-client edge that starts
            // the server.
            xClient = try #require(Self.connect(to: "/tmp/.X11-unix/X\(number)"))
            #expect(wayland.xwaylandDisplayReadable(wayland.xwaylandFilesystemFileDescriptor))

            let deadline = clock.now + .seconds(10)
            while wayland.xwaylandWindowManagerFileDescriptor < 0, clock.now < deadline {
                let ready = wayland.xwaylandReadyFileDescriptor
                var interests = [
                    pollfd(fd: wayland.eventLoopFd(), events: Int16(POLLIN), revents: 0)
                ]
                if ready >= 0 {
                    interests.append(pollfd(fd: ready, events: Int16(POLLIN), revents: 0))
                }
                _ = unsafe Glibc.poll(&interests, nfds_t(interests.count), 20)
                wayland.dispatch(until: deadline)
                wayland.flushClients(until: deadline)
                _ = wayland.drainXwaylandTrace()
                if ready >= 0, interests[1].revents != 0 { wayland.xwaylandReadyReadable() }
            }
            _ = wayland.drainXwaylandTrace()
            try #require(
                wayland.xwaylandWindowManagerFileDescriptor >= 0,
                """
                the X server became ready; ready pipe \(wayland.xwaylandReadyFileDescriptor), \
                server \(Self.liveness(of: wayland.host.xwaylandHost?.process?.pid))
                \(Self.xwaylandTrace())
                """)
            for _ in 0..<8 {
                wayland.dispatch(until: deadline)
                wayland.flushClients(until: deadline)
                _ = wayland.dispatchXwaylandWindowManager()
            }
            server = try #require(wayland.host.xwaylandHost?.process?.pid)
            #expect(wayland.host.xwaylandHost?.clientID != nil)
            return []
        }
        let reaped = clock.now + .seconds(10)
        while unsafe access("/proc/\(server)", F_OK) == 0, clock.now < reaped {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(
            unsafe access("/proc/\(server)", F_OK) != 0, "Xwayland \(server) outlived its runtime")
        #expect(unsafe access("/tmp/.X\(number)-lock", F_OK) != 0)
        #expect(unsafe access("/tmp/.X11-unix/X\(number)", F_OK) != 0)
    }

    private static func liveness(of pid: pid_t?) -> String {
        guard let pid else { return "never started" }
        return unsafe access("/proc/\(pid)", F_OK) == 0 ? "\(pid) running" : "\(pid) exited"
    }

    /// What Xwayland wrote to its trace files in the runtime directory.
    private static func xwaylandTrace() -> String {
        guard let runtime = unsafe getenv("XDG_RUNTIME_DIR").map({ unsafe String(cString: $0) }),
            let names = try? FileManager.default.contentsOfDirectory(atPath: "\(runtime)/bitmeadow")
        else { return "no trace directory" }
        return names.filter { $0.hasPrefix("xwayland-") }.compactMap {
            try? String(contentsOfFile: "\(runtime)/bitmeadow/\($0)", encoding: .utf8)
        }.joined(separator: "\n")
    }

    /// Xwayland's runtime directory must be private to this user. A sandboxed
    /// test may have none, so one is made and exported.
    private static func ensurePrivateRuntimeDirectory() throws {
        if (try? XwaylandRuntimeDirectory.openFromEnvironment()) != nil { return }
        var template = Array("/tmp/bitmeadow-xdg-runtime-XXXXXX".utf8CString)
        let made = template.withUnsafeMutableBufferPointer {
            unsafe mkdtemp($0.baseAddress!) != nil
        }
        try #require(made)
        let path = String(
            decoding: template.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self)
        unsafe setenv("XDG_RUNTIME_DIR", path, 1)
        _ = try XwaylandRuntimeDirectory.openFromEnvironment()
    }

    private static func address(for path: String) -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) {
            for index in bytes.indices where index < $0.count - 1 {
                unsafe $0[index] = bytes[index]
            }
        }
        return address
    }

    private static func listeningSocket(at path: String) -> Int32? {
        let descriptor = socket(
            AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard descriptor >= 0 else { return nil }
        var address = address(for: path)
        let bound = withUnsafePointer(to: &address) {
            unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                unsafe Glibc.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(descriptor, 4) == 0 else {
            _ = Glibc.close(descriptor)
            return nil
        }
        return descriptor
    }

    private static func connect(to path: String) -> Int32? {
        let descriptor = socket(
            AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard descriptor >= 0 else { return nil }
        var address = address(for: path)
        let connected = withUnsafePointer(to: &address) {
            unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                unsafe Glibc.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            _ = Glibc.close(descriptor)
            return nil
        }
        return descriptor
    }
}
