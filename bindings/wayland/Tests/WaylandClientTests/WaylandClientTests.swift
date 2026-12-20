import Glibc
import Testing
import WaylandClient
import WaylandClientC
import WaylandClientDispatch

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
    return (registry, connection.fd)
}

// Proves the ergonomic client layer imports under C++ interop and its lifecycle is sound. No
// compositor runs in the test env, so a connection to a bogus socket must fail cleanly (nil), and a
// DesiredGlobal must expose the interface's wire name for registry matching.
@MainActor
@Suite struct WaylandClientTests {
    @Test func connectToMissingCompositorFailsCleanly() {
        // A socket name that cannot exist → wl_display_connect fails → init? returns nil.
        #expect(WaylandConnection(socket: "swift-wayland-nonexistent-socket") == nil)
    }

    @MainActor
    @Test func desiredGlobalExposesInterfaceName() {
        let want = DesiredGlobal<WlCompositorClient>(
            maximumVersion: 6)
        #expect(want.wireInterfaceName == "wl_compositor")
        #expect(want.acceptsMultiple == false)
    }

    @Test func cancelledPreparedReadLeavesConnectionReusable() throws {
        var sockets: [Int32] = [0, 0]
        let socketResult = unsafe socketpair(
            AF_UNIX,
            Int32(SOCK_STREAM.rawValue),
            0,
            &sockets)
        try #require(socketResult == 0)
        defer { close(sockets[0]) }
        let connection = try #require(WaylandConnection(fd: sockets[1]))

        let first = try #require(connection.prepareRead())
        #expect(connection.prepareRead() == nil)
        first.cancel()

        let second = try #require(connection.prepareRead())
        first.cancel()
        #expect(second.dispatchedEventCount == 0)
        #expect(second.complete(revents: 0) == 0)
    }

    @Test func writableWakeFlushesTheBlockedRequestAndDropsWriteInterest() throws {
        var sockets = [Int32](repeating: -1, count: 2)
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        defer { close(sockets[0]) }
        // Fill the outgoing socket before adoption. Only the fixture peer sees the padding.
        var padding = [UInt8](repeating: 0, count: 4096)
        while unsafe send(sockets[1], &padding, 4096, Int32(MSG_DONTWAIT)) > 0 {}
        try #require(errno == EAGAIN)
        let connection = try #require(WaylandConnection(fd: sockets[1]))
        let registry = try connection.getRegistry()
        defer { withExtendedLifetime(registry) {} }
        let blocked = try #require(connection.prepareRead())
        #expect(blocked.events == Int16(POLLIN | POLLOUT))
        while unsafe recv(sockets[0], &padding, 4096, Int32(MSG_DONTWAIT)) > 0 {}
        try #require(errno == EAGAIN)
        #expect(blocked.complete(revents: Int16(POLLOUT)) == 0)
        // wl_display.get_registry must be sent on this wake, before preparing another read.
        #expect(unsafe recv(sockets[0], &padding, 4096, Int32(MSG_DONTWAIT)) == 12)
        let next = try #require(connection.prepareRead())
        #expect(next.events == Int16(POLLIN))
        next.cancel()
    }

    @Test func failedFlushCancelsThePreparedRead() throws {
        var sockets = [Int32](repeating: -1, count: 2)
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        let connection = try #require(WaylandConnection(fd: sockets[1]))
        close(sockets[0])
        _ = try connection.getRegistry()
        #expect(connection.prepareRead() == nil)
    }

    @Test func syncUsesThePreparedReadAndIgnoresAnAbandonedCallback() throws {
        var sockets: [Int32] = [-1, -1]
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        defer { close(sockets[0]) }
        let connection = try #require(WaylandConnection(fd: sockets[1]))
        var abandoned: WaylandSync? = try connection.synchronize()
        let barrier = try connection.synchronize()
        #expect(abandoned?.result == .pending)
        #expect(barrier.result == .pending)
        let read = try #require(connection.prepareRead())
        var requests = [UInt32](repeating: 0, count: 6)
        try #require(unsafe recv(sockets[0], &requests, 24, Int32(MSG_DONTWAIT)) == 24)
        try #require(requests[2] != requests[5])
        abandoned = nil
        // Reply to the cancelled request first. Both callbacks use opcode zero.
        for id in [requests[2], requests[5]] {
            let reply: [UInt32] = [id, 12 << 16, 1]
            let sent = reply.withUnsafeBytes { unsafe write(sockets[0], $0.baseAddress, $0.count) }
            try #require(sent == 12)
            let turn = id == requests[2] ? read : try #require(connection.prepareRead())
            try #require(turn.complete(revents: Int16(POLLIN)) >= 0)
            #expect(barrier.result == (id == requests[2] ? .pending : .completed))
        }
    }

    @Test func syncReportsPeerLossDuringDelivery() throws {
        var sockets: [Int32] = [-1, -1]
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        let connection = try #require(WaylandConnection(fd: sockets[1]))
        let barrier = try connection.synchronize()
        let read = try #require(connection.prepareRead())
        close(sockets[0])
        #expect(read.complete(revents: Int16(POLLIN | POLLHUP)) < 0)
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
        #expect(throws: WaylandProxyError.destroyed) {
            _ = try unsafe registry?.withUnsafeNativeProxy { _ in 0 }
        }

        registry = nil
        #expect(fcntl(displayDescriptor, F_GETFD) == -1)
        #expect(errno == EBADF)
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

    @Test
    func droppedListenerClosesIncomingDescriptor() throws {
        var sockets: [Int32] = [0, 0]
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        defer { close(sockets[0]) }
        let (registry, _) = try makeOwnedRegistryProxy(fd: sockets[1])
        let lease = try registry.bind(name: 1, version: 1, as: WpDrmLeaseV1Client.self)
        var receiver: LeaseReceiver? = LeaseReceiver()
        try lease.installListener(try #require(receiver))
        receiver = nil
        let fd = dup(sockets[0])
        try #require(fd >= 0)
        // Invoke the actual installed C trampoline with a transferred descriptor.
        try unsafe lease.withUnsafeNativeProxy { proxy in
            let listener = unsafe wl_proxy_get_listener(proxy)!
                .assumingMemoryBound(to: swift_wayland_wp_drm_lease_v1_events.self)
            unsafe listener.pointee.lease_fd!(wl_proxy_get_user_data(proxy), proxy, fd)
        }
        #expect(fcntl(fd, F_GETFD) == -1)
        #expect(errno == EBADF)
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
            #expect(connection.prepareRead() == nil)
            try? registry.destroyLocally()
            _ = connection.flush()
        }
        try registry.installListener(receiver)
        let id = try unsafe registry.withUnsafeNativeProxy { unsafe wl_proxy_get_id($0) }
        // Two wl_registry.global_remove events in one socket read.
        let events: [UInt32] = [id, 12 << 16 | 1, 42, id, 12 << 16 | 1, 43]
        let sent = events.withUnsafeBytes { unsafe write(sockets[0], $0.baseAddress, $0.count) }
        try #require(sent == 24)
        // Abandon a granted read. Its deinitializer must release libwayland's
        // reader count before the next read can deliver the queued events.
        do {
            let abandoned = try #require(connection.prepareRead())
            withExtendedLifetime(abandoned) {}
        }
        let preparation = try #require(connection.prepareRead())
        withExtendedLifetime(receiver) {
            #expect(preparation.complete(revents: Int16(POLLIN)) >= 0)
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

        try unsafe registry.withUnsafeNativeProxy {
            unsafe wl_registry_destroy($0)
        }
        try unsafe registry.invalidateAfterProtocolDestructor()

        #expect(registry.isLive == false)
        #expect(throws: WaylandProxyError.destroyed) {
            try registry.destroyLocally()
        }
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
        func sent() -> [Request] {
            _ = connection.flush()
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = unsafe recv(sockets[0], &bytes, bytes.count, Int32(MSG_DONTWAIT))
            var requests: [Request] = []
            var offset = 0
            while count > 0, offset + 8 <= count {
                let object = word(bytes, offset)
                let header = word(bytes, offset + 4)
                requests.append(Request(object: object, opcode: header & 0xffff))
                offset += Int(header >> 16)
            }
            return requests
        }
        func id<Interface>(_ proxy: WaylandProxy<Interface>) throws -> UInt32 {
            try unsafe proxy.withUnsafeNativeProxy { unsafe wl_proxy_get_id($0) }
        }

        let compositor = try registry.bind(name: 1, version: 6, as: WlCompositorClient.self)
        var viewporter: WaylandProxy<WpViewporterClient>? = try registry.bind(
            name: 2, version: 1, as: WpViewporterClient.self)
        var surface: WaylandProxy<WlSurfaceClient>? = try compositor.createSurface()
        var viewport: WaylandProxy<WpViewportClient>? = try viewporter?.getViewport(
            surface: try #require(surface))
        let ids = try (
            viewporter: id(#require(viewporter)), surface: id(#require(surface)),
            viewport: id(#require(viewport))
        )
        _ = sent()

        // The viewport retains the surface and viewporter it was made from.
        surface = nil
        viewporter = nil
        #expect(sent().isEmpty)
        viewport = nil
        let released = sent()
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
        let managerID = try id(#require(manager))
        _ = sent()
        manager = nil
        lock = nil
        #expect(lock == nil)
        #expect(sent() == [Request(object: managerID, opcode: 0)])

        // `wl_output.release` exists from version 3.
        var oldOutput: WaylandProxy<WlOutputClient>? = try registry.bind(
            name: 4, version: 2, as: WlOutputClient.self)
        var output: WaylandProxy<WlOutputClient>? = try registry.bind(
            name: 5, version: 4, as: WlOutputClient.self)
        let outputID = try id(#require(output))
        _ = sent()
        oldOutput = nil
        output = nil
        #expect(oldOutput == nil && output == nil)
        #expect(sent() == [Request(object: outputID, opcode: 0)])
    }
}

private struct Request: Hashable {
    var object: UInt32
    var opcode: UInt32
}

private func word(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
        | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}
