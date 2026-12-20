import Glibc
import Testing
import WaylandClient
import WaylandSocketC
import WaylandClientC
@testable import WaylandClientDispatch

private final class RegistryEventReceiver: WlRegistryEvents {
    var onRemove: ((UInt32) -> Void)?
    func global(
        _ proxy: WaylandBorrowedProxy<WlRegistryClient>,
        name: UInt32,
        interface: String,
        version: UInt32
    ) {}

    func globalRemove(
        _ proxy: WaylandBorrowedProxy<WlRegistryClient>,
        name: UInt32
    ) {
        onRemove?(name)
    }
}

private final class LeaseReceiver: WpDrmLeaseV1Events {
    func leaseFd(
        _ proxy: WaylandBorrowedProxy<WpDrmLeaseV1Client>,
        leased_fd: consuming WaylandClientOwnedFileDescriptor
    ) {
        Issue.record("unexpected lease after teardown")
    }

    func finished(_ proxy: WaylandBorrowedProxy<WpDrmLeaseV1Client>) {}
}

private enum ClientFixtureError: Error {
    case connection
    case registry
}

@MainActor
private func makeOwnedRegistryProxy(
    fd: Int32
) throws -> (
    proxy: WaylandProxy<WlRegistryClient>,
    displayDescriptor: Int32
) {
    guard let connection = WaylandConnection(fd: fd) else {
        throw ClientFixtureError.connection
    }
    guard let registry = try? connection.getRegistry() else {
        throw ClientFixtureError.registry
    }
    return (registry, fd)
}

private func readable(_ fd: Int32) throws {
    var interest = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    try #require(unsafe poll(&interest, 1, 5000) == 1)
}

/// The fixture peer deliberately keeps MainActor occupied during these reads.
private func receive(_ fd: Int32, count: Int) throws -> [UInt32] {
    var words = [UInt32](repeating: 0, count: count)
    var offset = 0
    while offset < count * 4 {
        try readable(fd)
        let received = words.withUnsafeMutableBytes { buffer in
            unsafe recv(
                fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset,
                Int32(MSG_DONTWAIT))
        }
        try #require(received > 0)
        offset += received
    }
    return words
}

@MainActor
@Suite struct WaylandClientTests {
    @Test func inboxIncludesInFlightMessagesInEveryBound() {
        let inbox = ClientInbox<Int>()
        #expect(inbox.append(0, bytes: 4194304, rights: 128))
        inbox.drain { batch in
            #expect(batch == [0])
            #expect(!inbox.append(1, bytes: 1, rights: 0))
            #expect(!inbox.append(1, bytes: 0, rights: 1))
            for index in 1..<4096 {
                #expect(inbox.append(index, bytes: 0, rights: 0))
            }
            #expect(!inbox.append(4096, bytes: 0, rights: 0))
        }
        #expect(inbox.append(4096, bytes: 4194304, rights: 128))
        inbox.drain { batch in #expect(batch == Array(1...4096)) }
    }

    @Test func connectToMissingCompositorFailsCleanly() throws {
        let connection = try #require(WaylandConnection(socket: "swift-wayland-nonexistent-socket"))
        try readable(connection.eventFD)
        #expect(connection.dispatchEvents() < 0)
    }

    @MainActor
    @Test func desiredGlobalExposesInterfaceName() {
        let want = DesiredGlobal<WlCompositorClient>(
            maximumVersion: 6)
        #expect(want.wireInterfaceName == "wl_compositor")
        #expect(want.acceptsMultiple == false)
    }

    @Test func connectionAnswersPingWhileMainActorIsHeld() throws {
        var sockets: [Int32] = [-1, -1]
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        defer { close(sockets[0]) }
        let connection = try #require(WaylandConnection(fd: sockets[1]))
        let registry = try #require(
            WaylandRegistry(connection, wanting: [DesiredGlobal<XdgWmBaseClient>()]))
        defer { withExtendedLifetime(registry) {} }
        let registryID = try receive(sockets[0], count: 3)[2]
        // wl_registry.global(1, "xdg_wm_base", 1), including the trailing NUL.
        let global: [UInt32] = [registryID, 32 << 16, 1, 12, 0x5f676478, 0x625f6d77, 0x00657361, 1]
        let written = global.withUnsafeBytes { unsafe write(sockets[0], $0.baseAddress, $0.count) }
        try #require(written == 32)
        let request = try receive(sockets[0], count: 9)
        #expect(request[0] == registryID)
        let id = request[8]
        #expect(registry.singleton(XdgWmBaseClient.self) == nil)
        #expect(connection.eventFD != sockets[1])
        for serial in UInt32(1)...3 {
            let ping: [UInt32] = [id, 12 << 16, serial]
            let sent = ping.withUnsafeBytes { unsafe write(sockets[0], $0.baseAddress, $0.count) }
            try #require(sent == 12)
            let pong = try receive(sockets[0], count: 3)
            #expect(pong == [id, 12 << 16 | 3, serial])
        }
        #expect(connection.dispatchEvents() == 1)
        #expect(registry.singleton(XdgWmBaseClient.self)?.wireID == id)
    }

    @Test func writableWakeFlushesTheBlockedRequestAndDropsWriteInterest() throws {
        var sockets = [Int32](repeating: -1, count: 2)
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        defer { close(sockets[0]) }
        // Fill the outgoing socket before adoption. Only the fixture peer sees the padding.
        var padding = [UInt8](repeating: 0, count: 4096)
        var remaining = 0
        while true {
            let n = unsafe send(sockets[1], &padding, 4096, Int32(MSG_DONTWAIT))
            if n <= 0 { break }
            remaining += n
        }
        try #require(errno == EAGAIN)
        let connection = try #require(WaylandConnection(fd: sockets[1]))
        let registry = try connection.getRegistry()
        defer { withExtendedLifetime(registry) {} }
        _ = try receive(sockets[0], count: remaining / 4)
        let wire = try receive(sockets[0], count: 3)
        #expect(wire.last == registry.wireID)
    }

    @Test func syncDeliversInOrderAndIgnoresAnAbandonedCallback() throws {
        var sockets: [Int32] = [-1, -1]
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        defer { close(sockets[0]) }
        let connection = try #require(WaylandConnection(fd: sockets[1]))
        var abandoned: WaylandSync? = try connection.synchronize()
        let barrier = try connection.synchronize()
        #expect(abandoned?.result == .pending)
        #expect(barrier.result == .pending)
        let requests = try receive(sockets[0], count: 6)
        try #require(requests[2] != requests[5])
        abandoned = nil
        // Reply to the cancelled request first. Both callbacks use opcode zero.
        for id in [requests[2], requests[5]] {
            let reply: [UInt32] = [id, 12 << 16, 1]
            let sent = reply.withUnsafeBytes { unsafe write(sockets[0], $0.baseAddress, $0.count) }
            try #require(sent == 12)
        }
        while barrier.result == .pending {
            try readable(connection.eventFD)
            try #require(connection.dispatchEvents() >= 0)
        }
        #expect(barrier.result == .completed)
    }

    @Test func syncReportsPeerLossDuringDelivery() throws {
        var sockets: [Int32] = [-1, -1]
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        let connection = try #require(WaylandConnection(fd: sockets[1]))
        let barrier = try connection.synchronize()
        _ = try receive(sockets[0], count: 3)
        close(sockets[0])
        try readable(connection.eventFD)
        #expect(connection.dispatchEvents() < 0)
        guard case .failed(let error) = barrier.result else {
            Issue.record("outstanding sync must fail on disconnect")
            return
        }
        #expect(error != 0)
    }

    @Test func typedEventArrayViewCopiesAlignedValues() {
        var array = unsafe wl_array()
        unsafe wl_array_init(&array)
        defer { unsafe wl_array_release(&array) }
        let storage = unsafe wl_array_add(
            &array, 2 * MemoryLayout<UInt16>.stride)
        #expect(unsafe storage != nil)
        unsafe storage?.storeBytes(of: UInt16(7), as: UInt16.self)
        unsafe storage?.advanced(by: MemoryLayout<UInt16>.stride)
            .storeBytes(of: UInt16(11), as: UInt16.self)

        let view = unsafe WaylandClientArrayView(&array)
        #expect(view.byteCount == 2 * MemoryLayout<UInt16>.stride)
        #expect(view.copiedElements(of: UInt16.self) == [7, 11])
    }

    @Test func requestArrayArgumentCopiesBytesForTheCall() {
        let source: [UInt8] = [2, 3, 5, 7, 11]
        let argument = WaylandClientArrayArgument(source)

        unsafe argument.withNativeArray { array in
            let count = unsafe array.pointee.size
            let copied = unsafe Array(
                UnsafeRawBufferPointer(
                    start: array.pointee.data,
                    count: count))
            #expect(count == source.count)
            #expect(copied == source)
        }
    }

    @Test func typedEventDescriptorClosesUnlessTaken() throws {
        var descriptors: [Int32] = [0, 0]
        try #require(unsafe pipe(&descriptors) == 0)
        defer { _ = close(descriptors[1]) }
        let raw = descriptors[0]

        consumeWithoutTaking(raw)

        #expect(fcntl(raw, F_GETFD) == -1)
        #expect(errno == EBADF)
    }

    private func consumeWithoutTaking(_ descriptor: Int32) {
        let owned = WaylandClientOwnedFileDescriptor(descriptor)
        #expect(fcntl(owned.rawValue, F_GETFD) >= 0)
    }

    @Test func transferredRequestDescriptorClosesAfterMarshalling() throws {
        var descriptors: [Int32] = [0, 0]
        try #require(unsafe pipe(&descriptors) == 0)
        defer { _ = close(descriptors[1]) }
        let raw = descriptors[0]

        consumeAsGeneratedRequestArgument(
            WaylandClientOwnedFileDescriptor(raw))

        #expect(fcntl(raw, F_GETFD) == -1)
        #expect(errno == EBADF)
    }

    private func consumeAsGeneratedRequestArgument(
        _ descriptor: consuming WaylandClientOwnedFileDescriptor
    ) {
        let raw = descriptor.take()
        WaylandClientOwnedFileDescriptor.closeTransferred(raw)
    }

    @Test
    func ownedProxyRetainsConnectionAndRejectsUseAfterDestroy() throws {
        var sockets: [Int32] = [0, 0]
        try #require(
            unsafe socketpair(
                AF_UNIX,
                Int32(SOCK_STREAM.rawValue),
                0,
                &sockets) == 0)
        defer { _ = close(sockets[0]) }

        var registry: WaylandProxy<WlRegistryClient>?
        var displayDescriptor: Int32 = -1
        do {
            let created = try makeOwnedRegistryProxy(fd: sockets[1])
            registry = created.proxy
            displayDescriptor = created.displayDescriptor
        }

        #expect(fcntl(displayDescriptor, F_GETFD) >= 0)
        #expect(registry?.isLive == true)

        try registry?.destroyLocally()
        #expect(registry?.isLive == false)
        #expect(throws: WaylandProxyError.destroyed) {
            try registry?.destroyLocally()
        }
        registry = nil
        _ = try receive(sockets[0], count: 3)
        try readable(sockets[0])
        var byte: UInt8 = 0
        #expect(unsafe read(sockets[0], &byte, 1) == 0)
    }

    @Test
    func proxyScopedListenerDoesNotRetainOwner() throws {
        var sockets: [Int32] = [0, 0]
        try #require(
            unsafe socketpair(
                AF_UNIX,
                Int32(SOCK_STREAM.rawValue),
                0,
                &sockets) == 0)
        defer { _ = close(sockets[0]) }
        let (registry, _) = try makeOwnedRegistryProxy(fd: sockets[1])

        var receiver: RegistryEventReceiver? = RegistryEventReceiver()
        weak let retainedReceiver = receiver
        try registry.installListener(try #require(receiver))
        receiver = nil
        #expect(retainedReceiver == nil)

        #expect(throws: WaylandProxyError.listenerAlreadyInstalled) {
            try registry.installListener(RegistryEventReceiver())
        }

        try registry.destroyLocally()
    }

    @Test func lateTextInputEnterForRetiredSurfaceDoesNotInterruptSync() throws {
        var sockets: [Int32] = [-1, -1]
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        defer { close(sockets[0]) }
        let connection = try #require(WaylandConnection(fd: sockets[1]))
        let registry = try connection.getRegistry()
        let input = try registry.bind(name: 1, version: 1, as: ZwpTextInputV3Client.self)
        let surface = try registry.bind(name: 2, version: 1, as: WlSurfaceClient.self)
        defer { withExtendedLifetime(input) {} }
        _ = try receive(sockets[0], count: 23)
        let inputID = try #require(input.wireID)
        let surfaceID = try #require(surface.wireID)
        try surface.destroy()
        let barrier = try connection.synchronize()
        let sent = try receive(sockets[0], count: 5)
        let events: [UInt32] = [inputID, 12 << 16, surfaceID, sent[4], 12 << 16, 0]
        let written = events.withUnsafeBytes { unsafe write(sockets[0], $0.baseAddress, $0.count) }
        try #require(written == 24)
        try readable(connection.eventFD)
        #expect(connection.dispatchEvents() == 1)
        #expect(barrier.result == .completed)
    }

    @Test func unobservedChildIsAdoptedAndReleasedOnTheWire() throws {
        var sockets: [Int32] = [-1, -1]
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        defer { close(sockets[0]) }
        let connection = try #require(WaylandConnection(fd: sockets[1]))
        let registry = try connection.getRegistry()
        let device = try registry.bind(name: 1, version: 3, as: WlDataDeviceClient.self)
        defer { withExtendedLifetime(device) {} }
        _ = try receive(sockets[0], count: 13)
        let id = try #require(device.wireID)
        // wl_data_device.data_offer followed by the new child's source_actions.
        let child: UInt32 = 0xff00_0000
        let events: [UInt32] = [id, 12 << 16, child, child, 12 << 16 | 1, 1]
        let sent = events.withUnsafeBytes { unsafe write(sockets[0], $0.baseAddress, $0.count) }
        try #require(sent == 24)
        try readable(connection.eventFD)
        try #require(connection.dispatchEvents() > 0)
        let destroy = try receive(sockets[0], count: 2)
        #expect(destroy == [child, 8 << 16 | 2])
    }

    @Test
    func droppedListenerClosesIncomingDescriptor() throws {
        var sockets: [Int32] = [0, 0]
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        defer { close(sockets[0]) }
        let connection = try #require(WaylandConnection(fd: sockets[1]))
        let registry = try connection.getRegistry()
        let lease = try registry.bind(name: 1, version: 1, as: WpDrmLeaseV1Client.self)
        var receiver: LeaseReceiver? = LeaseReceiver()
        try lease.installListener(try #require(receiver))
        receiver = nil
        defer { withExtendedLifetime(lease) {} }
        _ = try receive(sockets[0], count: 13)
        let id = try #require(lease.wireID)
        var pipeFD: [Int32] = [-1, -1]
        try #require(unsafe pipe(&pipeFD) == 0)
        defer { close(pipeFD[0]) }
        let event: [UInt32] = [id, 8 << 16]
        var right = pipeFD[1]
        let sent = event.withUnsafeBytes { buffer in
            unsafe wayland_socket_send(
                sockets[0], buffer.baseAddress!.assumingMemoryBound(to: UInt8.self), buffer.count,
                &right, 1)
        }
        close(right)
        try #require(sent == 8)
        try readable(connection.eventFD)
        try #require(connection.dispatchEvents() == 1)
        try readable(pipeFD[0])
        var byte: UInt8 = 0
        #expect(unsafe read(pipeFD[0], &byte, 1) == 0)
    }

    @Test
    func destroyingRegistryDuringDispatchSuppressesQueuedCallbacks() throws {
        var sockets: [Int32] = [0, 0]
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        defer { close(sockets[0]) }
        let connection = try #require(WaylandConnection(fd: sockets[1]))
        let registry = try connection.getRegistry()
        let receiver = RegistryEventReceiver()
        var delivered: [UInt32] = []
        receiver.onRemove = { name in
            delivered.append(name)
            MainActor.preconditionIsolated()
            #expect(connection.dispatchEvents() == 0)
            try? registry.destroyLocally()
        }
        try registry.installListener(receiver)
        let id = try receive(sockets[0], count: 3)[2]
        // Two wl_registry.global_remove events in one socket read.
        let events: [UInt32] = [id, 12 << 16 | 1, 42, id, 12 << 16 | 1, 43]
        let sent = events.withUnsafeBytes { unsafe write(sockets[0], $0.baseAddress, $0.count) }
        try #require(sent == 24)
        try readable(connection.eventFD)
        withExtendedLifetime(receiver) {
            #expect(connection.dispatchEvents() >= 1)
        }
        #expect(delivered == [42])
        #expect(!registry.isLive)
    }

    @Test
    func protocolDestructorInvalidatesWithoutDoubleDestroy() throws {
        var sockets: [Int32] = [0, 0]
        try #require(
            unsafe socketpair(
                AF_UNIX,
                Int32(SOCK_STREAM.rawValue),
                0,
                &sockets) == 0)
        defer { _ = close(sockets[0]) }
        let (registry, _) = try makeOwnedRegistryProxy(fd: sockets[1])

        let wm = try registry.bind(name: 1, version: 1, as: XdgWmBaseClient.self)
        try wm.destroy()
        #expect(!wm.isLive)
        #expect(throws: WaylandProxyError.destroyed) { try wm.destroy() }
    }

    /// Releasing a proxy sends its interface's destructor, after the
    /// destructors of the objects made from it; an interface whose owner must
    /// choose a destructor, or a version without one, sends nothing.
    @Test
    func releasingAProxySendsItsDestructorAfterItsChildren() throws {
        var sockets: [Int32] = [0, 0]
        try #require(
            unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        defer { _ = close(sockets[0]) }
        let connection = try #require(WaylandConnection(fd: sockets[1]))
        let registry = try connection.getRegistry()

        /// The requests the compositor's end has received since the last call.
        func sent() throws -> [Request] {
            let marker = try connection.synchronize()
            defer { withExtendedLifetime(marker) {} }
            var requests: [Request] = []
            while true {
                let header = try receive(sockets[0], count: 2)
                let size = Int(header[1] >> 16)
                try #require(size >= 8)
                _ = try receive(sockets[0], count: size / 4 - 2)
                let opcode = header[1] & 0xffff
                if header[0] == 1 && opcode == 0 { return requests }
                requests.append(Request(object: header[0], opcode: opcode))
            }
        }

        let compositor = try registry.bind(name: 1, version: 6, as: WlCompositorClient.self)
        var viewporter: WaylandProxy<WpViewporterClient>? = try registry.bind(
            name: 2, version: 1, as: WpViewporterClient.self)
        var surface: WaylandProxy<WlSurfaceClient>? = try compositor.createSurface()
        var viewport: WaylandProxy<WpViewportClient>? = try viewporter?.getViewport(
            surface: try #require(surface))
        _ = try sent()
        let ids = try (
            viewporter: #require(viewporter?.wireID), surface: #require(surface?.wireID),
            viewport: #require(viewport?.wireID)
        )

        // The viewport retains the surface and viewporter it was made from.
        surface = nil
        viewporter = nil
        #expect(try sent().isEmpty)
        viewport = nil
        let released = try sent()
        #expect(released.first == Request(object: ids.viewport, opcode: 0))
        #expect(
            Set(released.dropFirst())
                == [
                    Request(object: ids.surface, opcode: 0),
                    Request(object: ids.viewporter, opcode: 0),
                ])

        // A session lock offers two destructors, so releasing it sends neither.
        var manager: WaylandProxy<ExtSessionLockManagerV1Client>? = try registry.bind(
            name: 3, version: 1, as: ExtSessionLockManagerV1Client.self)
        var lock = try manager?.lock()
        _ = try sent()
        let managerID = try #require(manager?.wireID)
        manager = nil
        lock = nil
        #expect(lock == nil)
        #expect(try sent() == [Request(object: managerID, opcode: 0)])

        // `wl_output.release` exists from version 3.
        var oldOutput: WaylandProxy<WlOutputClient>? = try registry.bind(
            name: 4, version: 2, as: WlOutputClient.self)
        var output: WaylandProxy<WlOutputClient>? = try registry.bind(
            name: 5, version: 4, as: WlOutputClient.self)
        _ = try sent()
        let outputID = try #require(output?.wireID)
        oldOutput = nil
        output = nil
        #expect(oldOutput == nil && output == nil)
        #expect(try sent() == [Request(object: outputID, opcode: 0)])
    }
}

private struct Request: Hashable {
    var object: UInt32
    var opcode: UInt32
}
