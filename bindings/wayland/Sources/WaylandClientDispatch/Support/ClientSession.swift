#if os(Linux)
import Glibc
import NucleusSynchronization
import WaylandClientC

typealias Request = @Sendable (NativeClient) throws(WaylandProxyError) -> Void
typealias Delivery = @MainActor @Sendable (ClientSession) -> Void

/// A producer signals on the empty-to-nonempty transition. The consumer
/// takes a finite snapshot so callbacks cannot extend their own turn.
final class ClientInbox<Message: Sendable>: Sendable {
    private struct State: Sendable {
        var pending: [Message] = []
        var closed = false
        var count = 0
        var bytes = 0
        var rights = 0
    }

    private let state = Lock(State())
    let fd = eventfd(0, Int32(EFD_NONBLOCK | EFD_CLOEXEC))

    deinit { if fd >= 0 { _ = close(fd) } }

    func signal() {
        var value: UInt64 = 1
        while unsafe write(fd, &value, 8) < 0 && errno == EINTR {}
    }

    func append(_ message: Message, bytes: Int, rights: Int) -> Bool {
        let count = state.withLock { queue -> Int in
            guard !queue.closed, queue.count < 4096, bytes <= 4194304 - queue.bytes,
                rights <= 128 - queue.rights
            else { return 0 }
            queue.pending.append(message)
            queue.count += 1
            queue.bytes += bytes
            queue.rights += rights
            return queue.pending.count
        }
        if count == 1 { signal() }
        return count != 0
    }

    /// Release undelivered rights after dropping the lock, even if a
    /// disconnected UI handle remains alive indefinitely.
    func finish() {
        let dropped = state.withLock { queue in
            queue.closed = true
            defer { queue.pending = [] }
            return queue.pending
        }
        withExtendedLifetime(dropped) {}
        signal()
    }

    /// Keep the executing snapshot charged during callback reentry.
    func drain<Result>(_ body: ([Message]) throws -> Result) rethrows -> Result {
        var value: UInt64 = 0
        while unsafe read(fd, &value, 8) < 0 && errno == EINTR {}
        let batch = state.withLock { queue in
            defer { queue.pending = [] }
            return queue
        }
        defer {
            state.withLock { queue in
                queue.count -= batch.count
                queue.bytes -= batch.bytes
                queue.rights -= batch.rights
            }
        }
        return try body(batch.pending)
    }
}

final class ClientChannel: Sendable {
    let requests = ClientInbox<Request>()
    let events = ClientInbox<Delivery>()
    let error = Lock<Int32>(0)
    let closing = Lock(false)

    func fail(_ code: Int32) {
        error.withLock { if $0 == 0 { $0 = code } }
        requests.finish()
        events.finish()
    }
}

/// The last UI handle requests shutdown. The reactor owns the other end
/// and never retains the session through the delivery queue.
@MainActor
package final class ClientSession {
    private let channel = ClientChannel()
    private let route = ClientRoute(version: 1)
    private var delivering = false
    var encoding: SurfacePacket?
    var receipts: [SurfaceReceipt] = []

    package init?(socket: String? = nil, fd: Int32? = nil) {
        let right = fd.map(ClientRight.init)
        guard channel.requests.fd >= 0, channel.events.fd >= 0 else { return nil }
        let owner = ClientOwner()
        Task.detached { [channel, route] in
            await owner.run(channel, route, socket, right)
        }
    }

    package func display() -> WaylandProxy<WlDisplayClient> {
        WaylandProxy(session: self, route: route)
    }

    package var eventFD: Int32 { channel.events.fd }
    var notification: ClientInbox<Delivery> { channel.events }
    package var error: Int32 { channel.error.withLock { $0 } }

    func send(
        bytes: Int = 0, rights: Int = 0, deferrable: Bool = false, _ request: @escaping Request
    )
        throws(WaylandProxyError)
    {
        guard error == 0 else { throw .destroyed }
        if encoding != nil {
            guard rights == 0, encoding!.commands.count < 64,
                bytes <= 65536 - encoding!.bytes
            else { throw .queueFull }
            encoding!.commands.append(request)
            encoding!.bytes += bytes
            return
        }
        guard channel.requests.append(request, bytes: bytes, rights: rights) else {
            if !deferrable { channel.fail(ENOBUFS) }
            throw .queueFull
        }
    }

    package func dispatchEvents() -> Int32 {
        MainActor.preconditionIsolated()
        guard !delivering, encoding == nil else { return 0 }
        delivering = true
        defer { delivering = false }
        return channel.events.drain { events in
            settleReceipts()
            for event in events { event(self) }
            if error != 0 { settleReceipts() }
            return error == 0 ? Int32(events.count) : -1
        }
    }

    isolated deinit {
        for receipt in receipts { receipt.deliver(receipt.result.withLock { $0 } ?? .disconnected) }
        channel.closing.withLock { $0 = true }
        channel.requests.signal()
    }
}
#endif
