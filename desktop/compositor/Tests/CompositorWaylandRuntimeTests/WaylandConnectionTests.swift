import Glibc
import CompositorServerTypes
import Testing
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch
import WaylandTestSupport

@testable import CompositorWaylandRuntime

extension WaylandProtocolConformanceTests {
    @Test func withheldFrameCallbacksExhaustOnlyTheirClient() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        let survivor = try #require(WaylandTestClient(display: router.display))
        defer {
            client.destroy()
            survivor.destroy()
        }
        var setup = WireBuilder()
        try bind(&setup, "wl_compositor", 3, client.globals())
        setup.message(object: 3, opcode: 0) { $0.newId(4) }
        try #require(client.send(setup))
        for group in 0..<16 {
            var frames = WireBuilder()
            for index in 0..<128 {
                let id = UInt32(5 + group * 128 + index)
                frames.message(object: 4, opcode: 3) { $0.newId(id) }
            }
            try #require(client.send(frames))
            client.pump()
            try #require(WireError.first(client.drainEvents()) == nil)
        }
        var extra = WireBuilder()
        extra.message(object: 4, opcode: 3) { $0.newId(2053) }
        try #require(client.send(extra))
        client.pump()
        #expect(WireError.first(client.drainEvents())?.code == 2)
        #expect(client.serverClosedConnection())
        #expect(survivor.globals().contains { $0.interface == "wl_compositor" })
    }

    @Test func fragmentedSyncAndCallbackReuse() throws {
        let display = try #require(WaylandDisplay())
        let client = try #require(WaylandTestClient(display: display))
        defer { client.destroy() }
        var sync = WireBuilder()
        sync.message(object: 1, opcode: 0) { $0.newId(2) }
        for split in 1..<sync.bytes.count {
            try #require(client.sendFragment(sync.bytes.prefix(split)))
            client.pump()
            #expect(client.drainEvents().isEmpty)
            try #require(client.sendFragment(sync.bytes.dropFirst(split)))
            client.pump()
            let events = client.drainEvents()
            try #require(events.count == 2)
            #expect(events[0].objectId == 2)
            #expect(events[0].opcode == 0)
            #expect(events[0].body.count == 4)
            #expect(events[1].objectId == 1)
            #expect(events[1].opcode == 1)
            #expect(events[1].body == [2, 0, 0, 0])
        }
    }

    @Test func eofDuringSyncIsLocalToItsConnection() throws {
        let display = try #require(WaylandDisplay())
        let survivor = try #require(WaylandTestClient(display: display))
        defer { survivor.destroy() }
        var sync = WireBuilder()
        sync.message(object: 1, opcode: 0) { $0.newId(2) }
        for split in 1..<sync.bytes.count {
            let client = try #require(WaylandTestClient(display: display))
            defer { client.destroy() }
            try #require(client.sendFragment(sync.bytes.prefix(split)))
            client.pump()
            try #require(client.finishSending())
            client.pump()
            #expect(client.drainEvents().isEmpty)
            #expect(client.serverClosedConnection())
            try #require(survivor.send(sync))
            survivor.pump()
            #expect(survivor.drainEvents().map(\.objectId) == [2, 1])
        }
    }

    @Test func coreGlobalBindingsDeliverInitialStateInOrder() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.preferredBufferScale = 2
        compositor.register(in: router)
        let output = WlOutput(
            state: testOutput(
                id: 702, physicalWidthMM: 600, physicalHeightMM: 340, pixelWidth: 2560,
                pixelHeight: 1440, refreshMhz: 60_000, fractionalScale: 2, name: "DP-1"))
        try #require(output.register(in: router))
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var batch = WireBuilder()
        try bind(&batch, "wl_shm", 3, globals)
        try bind(&batch, "wl_output", 4, globals)
        try bind(&batch, "wl_compositor", 5, globals)
        batch.message(object: 5, opcode: 0) { $0.newId(6) }
        try #require(client.send(batch))
        client.pump()
        let events = client.drainEvents()
        let formats = events.filter { $0.objectId == 3 && $0.opcode == 0 }.map { $0.u32(0) }
        #expect(formats.contains(0))
        #expect(formats.contains(1))
        let mode = try #require(WireMessage.first(events, object: 4, opcode: 1))
        #expect(mode.i32(4) == 2560)
        #expect(mode.i32(8) == 1440)
        #expect(mode.i32(12) == 60_000)
        let scale = try #require(WireMessage.first(events, object: 4, opcode: 3))
        #expect(scale.i32(0) == 2)
        let preferred = try #require(WireMessage.first(events, object: 6, opcode: 2))
        #expect(preferred.i32(0) == 2)
        #expect(events.map(\.objectId) == events.map(\.objectId).sorted())
    }

    @Test func bindInFlightAtOutputRemovalCreatesAnInertResource() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let output = WlOutput(
            state: testOutput(
                id: 703, physicalWidthMM: 600, physicalHeightMM: 340, pixelWidth: 2560,
                pixelHeight: 1440, refreshMhz: 60_000, name: "DP-1"))
        try #require(output.register(in: router))
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        let globals = client.globals()
        let advertised = try #require(globals.first { $0.interface == "wl_output" })
        var batch = WireBuilder()
        try bind(&batch, "wl_output", 3, globals)
        batch.message(object: 3, opcode: 0) { _ in }  // release
        batch.message(object: 1, opcode: 0) { $0.newId(4) }
        try #require(client.send(batch))
        output.removeGlobal()
        client.pump()
        let events = client.drainEvents()
        let removed = try #require(WireMessage.first(events, object: 2, opcode: 1))
        #expect(removed.u32(0) == advertised.name)
        #expect(WireError.first(events) == nil)
        #expect(!events.contains { $0.objectId == 3 })
        #expect(events.contains { $0.objectId == 1 && $0.opcode == 1 && $0.u32(0) == 3 })
        #expect(events.contains { $0.objectId == 4 && $0.opcode == 0 })
        let newcomer = try #require(WaylandTestClient(display: router.display))
        defer { newcomer.destroy() }
        #expect(!newcomer.globals().contains { $0.interface == "wl_output" })
    }

    @Test func withdrawnOutputLifetimeTracksOnlyEarlierClients() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let first = try #require(WaylandTestClient(display: router.display))
        let second = try #require(WaylandTestClient(display: router.display))
        weak var retired: WlOutput?
        do {
            let output = WlOutput(
                state: testOutput(pixelWidth: 1280, pixelHeight: 720, name: "DP-2"))
            retired = output
            try #require(output.register(in: router))
            for client in [first, second] {
                #expect(client.globals().contains { $0.interface == "wl_output" })
            }
            output.removeGlobal()
        }
        let later = try #require(WaylandTestClient(display: router.display))
        defer { later.destroy() }
        #expect(!later.globals().contains { $0.interface == "wl_output" })
        first.destroy()
        #expect(retired != nil)
        second.destroy()
        #expect(retired == nil)
    }

    @Test func retiredHistoryHasAFiniteLifetimeEvenForAnIdlePeer() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        _ = client.globals()
        for _ in 0..<257 {
            let output = WlOutput(
                state: testOutput(pixelWidth: 1280, pixelHeight: 720, name: "DP-2"))
            try #require(output.register(in: router))
            output.removeGlobal()
            client.pump()
            _ = client.drainEvents()
        }
        #expect(client.serverClosedConnection())
        let next = try #require(WaylandTestClient(display: router.display))
        defer { next.destroy() }
        #expect(next.globals().contains { $0.interface == "wl_shm" })
    }

    /// Force backpressure independently of the host socket buffer defaults.
    private func slowReader(on display: WaylandDisplay) throws -> WaylandTestClient {
        let client = WaylandTestClient(display: display) {
            (fd: consuming WaylandOwnedFileDescriptor) in
            var size: Int32 = 4096
            let result = unsafe setsockopt(
                fd.rawValue, SOL_SOCKET, SO_SNDBUF, &size,
                socklen_t(MemoryLayout.size(ofValue: size)))
            guard result == 0 else { return false }
            return display.adoptClient(fd: fd) != nil
        }
        return try #require(client)
    }

    @Test func pausedReaderCanResumeAfterABurst() throws {
        let display = try #require(WaylandDisplay())
        let client = try slowReader(on: display)
        defer { client.destroy() }
        // Each sync produces a 12-byte done followed by a 12-byte delete_id.
        // Withhold reads across 24 KiB of replies.
        for batch in 0..<8 {
            var requests = WireBuilder()
            for index in 0..<128 {
                let id = UInt32(2 + batch * 128 + index)
                requests.message(object: 1, opcode: 0) { $0.newId(id) }
            }
            try #require(client.send(requests))
            client.pump()
            display.flushClients()
        }
        var replies: [WireMessage] = []
        client.pump(64) {
            replies += client.drainEvents()
            return replies.count >= 2048
        }
        try #require(replies.count == 2048)
        for index in 0..<1024 {
            let id = UInt32(index + 2)
            let done = replies[2 * index]
            let deleted = replies[2 * index + 1]
            try #require(done.objectId == id && done.opcode == 0)
            try #require(deleted.objectId == 1 && deleted.opcode == 1 && deleted.u32(0) == id)
        }
        #expect(!client.serverClosedConnection())
    }

    @Test func blockedReaderIsDisconnectedWithoutLosingAnotherClient() throws {
        let display = try #require(WaylandDisplay())
        let blocked = try slowReader(on: display)
        let survivor = try #require(WaylandTestClient(display: display))
        defer {
            blocked.destroy()
            survivor.destroy()
        }
        var sync = WireBuilder()
        sync.message(object: 1, opcode: 0) { $0.newId(2) }
        for batch in 0..<128 {
            var requests = WireBuilder()
            for index in 0..<128 {
                let id = UInt32(2 + batch * 128 + index)
                requests.message(object: 1, opcode: 0) { $0.newId(id) }
            }
            if !blocked.send(requests) { break }
            try #require(survivor.send(sync))
            survivor.pump()
            try #require(survivor.drainEvents().map(\.objectId) == [2, 1])
        }
        #expect(blocked.serverClosedConnection())
        try #require(survivor.send(sync))
        survivor.pump()
        #expect(survivor.drainEvents().map(\.objectId) == [2, 1])
    }

    @Test func opaqueContentFollowsTheAttachedShmFormat() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_shm", 3, globals)
        try bind(&setup, "wl_compositor", 4, globals)
        setup.message(object: 4, opcode: 0) { $0.newId(5) }
        try #require(client.send(setup))
        client.pump()
        let target = try #require(surface(in: compositor, withWireObjectID: 5))
        for (id, format) in [(UInt32(7), UInt32(1)), (9, 0)] {
            var update = WireBuilder()
            let memory = try appendShmBuffer(
                &update, shmId: 3, poolId: id - 1, bufId: id,
                width: 1, height: 1, stride: 4, format: format)
            update.message(object: 5, opcode: 1) {
                $0.object(id)
                $0.int(0)
                $0.int(0)
            }
            update.message(object: 5, opcode: 6) { _ in }
            try client.send(update, fds: memory)
            client.pump()
            #expect(target.currentShmSnapshot?.metadata.format == format)
            #expect(!target.isDeclaredOpaque(width: 1, height: 1))
            #expect(target.hasOpaqueContent(width: 1, height: 1) == (format == 1))
        }
    }

    @Test func descriptorsCanPrecedeBothPoolRequests() throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var setup = WireBuilder()
        try bind(&setup, "wl_shm", 3, globals)
        try bind(&setup, "wl_compositor", 4, globals)
        setup.message(object: 4, opcode: 0) { $0.newId(5) }
        var pools = WireBuilder()
        let first = try appendShmBuffer(
            &pools, shmId: 3, poolId: 6, bufId: 7,
            width: 1, height: 1, stride: 4, format: 1)
        let second = try appendShmBuffer(
            &pools, shmId: 3, poolId: 8, bufId: 9,
            width: 1, height: 1, stride: 4, format: 1)
        for (memory, marker) in [(first, UInt8(23)), (second, UInt8(87))] {
            var value = marker
            let written = memory.withDescriptor { unsafe pwrite($0, &value, 1, 0) }
            try #require(written == 1)
        }
        // A whole dispatch with rights but no fd arguments. Deliver both
        // subsequent create_pool messages in separate byte fragments.
        try client.send(setup, fds: first, second)
        client.pump()
        let target = try #require(surface(in: compositor, withWireObjectID: 5))
        for byte in pools.bytes.indices {
            try #require(client.sendFragment(pools.bytes[byte...byte]))
            client.pump(1)
        }
        for (id, marker) in [(UInt32(7), UInt8(23)), (UInt32(9), UInt8(87))] {
            var update = WireBuilder()
            update.message(object: 5, opcode: 1) {
                $0.object(id)
                $0.int(0)
                $0.int(0)
            }
            update.message(object: 5, opcode: 6) { _ in }
            try #require(client.send(update))
            client.pump()
            let current = try #require(target.currentShmSnapshot)
            let bytes = current.withPixels { bytes in bytes.indices.map { bytes[$0] } }
            #expect(bytes == [marker, 0, 0, 0])
        }
        #expect(WireError.first(client.drainEvents()) == nil)
    }

    @Test(arguments: [false, true])
    func surplusDescriptorClosesOnDisconnect(protocolError: Bool) throws {
        let display = try #require(WaylandDisplay())
        let client = try #require(WaylandTestClient(display: display))
        defer { client.destroy() }
        var fds: [Int32] = [-1, -1]
        try #require(unsafe pipe2(&fds, O_NONBLOCK | O_CLOEXEC) == 0)
        let reader = OwnedTestFD(fds[0])
        var sync = WireBuilder()
        sync.message(object: 1, opcode: 0) { $0.newId(2) }
        try client.send(sync, fds: OwnedTestFD(fds[1]))
        client.pump()
        #expect(client.drainEvents().map(\.objectId) == [2, 1])
        var byte: UInt8 = 0
        let pending = reader.withDescriptor { unsafe read($0, &byte, 1) }
        let pendingError = errno
        #expect(pending == -1 && pendingError == EAGAIN)
        if protocolError {
            var invalid = WireBuilder()
            invalid.message(object: 1, opcode: 2) { _ in }
            try #require(client.send(invalid))
        } else {
            try #require(client.finishSending())
        }
        client.pump()
        #expect(client.serverClosedConnection())
        let eof = reader.withDescriptor { unsafe read($0, &byte, 1) }
        #expect(eof == 0)
    }

    enum BadRequest: CaseIterable, Sendable {
        case zeroSender, unknownSender, unknownOpcode, missingID, duplicateID, gap, serverID
        case oversized, zeroVersion, futureVersion, wrongName, wrongInterface
        case newerRequest, nullSurface, wrongObject, missingDescriptor

        var target: UInt32 {
            switch self {
            case .zeroVersion, .futureVersion, .wrongName, .wrongInterface: 2
            default: 1
            }
        }

        var code: UInt32 {
            switch self {
            case .zeroSender, .unknownSender, .zeroVersion, .futureVersion, .wrongName,
                .wrongInterface:
                0
            default: 1
            }
        }
    }

    @Test(arguments: BadRequest.allCases)
    func invalidRequestTerminatesOnlyItsSender(_ invalid: BadRequest) throws {
        let router = try #require(BitmeadowWaylandRouter())
        let compositor = graph.compositor()
        compositor.register(in: router)
        let shell = XdgShell(display: router.display)
        shell.register(in: router)
        let survivor = try #require(WaylandTestClient(display: router.display))
        defer { survivor.destroy() }
        let client = try #require(WaylandTestClient(display: router.display))
        defer { client.destroy() }
        let globals = client.globals()
        var request = WireBuilder()
        switch invalid {
        case .zeroSender, .unknownSender:
            request.message(object: invalid == .zeroSender ? 0 : 99, opcode: 0) { _ in }
        case .unknownOpcode:
            request.message(object: 1, opcode: 2) { _ in }
        case .missingID:
            request.message(object: 1, opcode: 0) { _ in }
        case .duplicateID, .gap, .serverID:
            request.message(object: 1, opcode: 0) {
                $0.newId(invalid == .duplicateID ? 2 : invalid == .gap ? 4 : 0xff00_0000)
            }
        case .oversized:
            request.uint(1)
            request.uint(4100 << 16)
        case .zeroVersion, .futureVersion, .wrongName, .wrongInterface, .newerRequest:
            let global = try #require(globals.first { $0.interface == "wl_compositor" })
            request.message(object: 2, opcode: 0) {
                $0.uint(invalid == .wrongName ? .max : global.name)
                $0.string(invalid == .wrongInterface ? "wl_output" : global.interface)
                $0.uint(
                    invalid == .zeroVersion ? 0 : invalid == .futureVersion ? global.version + 1 : 1
                )
                $0.newId(3)
            }
            if invalid == .newerRequest {
                request.message(object: 3, opcode: 0) { $0.newId(4) }
                // wl_surface.set_buffer_scale requires version 3.
                request.message(object: 4, opcode: 8) { $0.int(1) }
            }
        case .nullSurface, .wrongObject:
            try bind(&request, "xdg_wm_base", 3, globals)
            request.message(object: 3, opcode: 2) {
                $0.newId(4)
                $0.object(invalid == .nullSurface ? 0 : 2)
            }
        case .missingDescriptor:
            try bind(&request, "wl_shm", 3, globals)
            request.message(object: 3, opcode: 0) {
                $0.newId(4)
                $0.int(4096)
            }
        }
        // No request after a fatal error may execute.
        request.message(object: 1, opcode: 0) { $0.newId(3) }
        try #require(client.send(request))
        client.pump()
        let replies = client.drainEvents()
        let error = try #require(WireError.first(replies))
        #expect(error.objectID == invalid.target)
        #expect(error.code == invalid.code)
        #expect(replies.filter { $0.objectId == 1 }.map(\.opcode) == [0])
        #expect(client.serverClosedConnection())
        #expect(compositor.liveSurfaceIDs.isEmpty)
        var sync = WireBuilder()
        sync.message(object: 1, opcode: 0) { $0.newId(2) }
        try #require(survivor.send(sync))
        survivor.pump()
        #expect(survivor.drainEvents().map(\.objectId) == [2, 1])
    }
}
