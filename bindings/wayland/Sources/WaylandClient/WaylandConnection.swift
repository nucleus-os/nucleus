// Owner of a wl_display client connection and its event-loop integration — the client mirror of the
// server's WaylandDisplay. Runtime reads are prepared here and completed by the process's one reactor;
// the only blocking operation is the explicitly setup-only bootstrap roundtrip.

#if os(Linux)
import WaylandClientC
package import WaylandClientDispatch

#if canImport(Glibc)
import Glibc
#endif

/// Owns the native display pointer until `deinit`. The process's single reactor
/// serializes all access to the connection and any prepared read.
@MainActor
@safe package final class WaylandConnection {
    private var display: OpaquePointer {
        connectionLifetime.checkOwner()
        return unsafe connectionLifetime.display
    }
    private let connectionLifetime: WaylandClientConnectionLifetime
    private let displayProxy: WaylandProxy<WlDisplayClient>
    // A weak reference to a read disappears before its deinit can cancel it.
    private enum Phase { case idle, dispatching, prepared }
    private var phase = Phase.idle

    /// A nested pump cannot own a second read, even during callback dispatch.
    package var isServicingDisplay: Bool { phase != .idle }

    /// Connect to a compositor. `socket` names an explicit Wayland socket; nil uses $WAYLAND_DISPLAY
    /// (then the default). Returns nil if no compositor is reachable.
    package init?(socket: String? = nil) {
        let connected: OpaquePointer?
        if let socket {
            unsafe connected = wl_display_connect(socket)
        } else {
            unsafe connected = wl_display_connect(nil)
        }
        guard let d = unsafe connected else {
            return nil
        }
        let lifetime = unsafe WaylandClientConnectionLifetime(
            adopting: d)
        connectionLifetime = lifetime
        unsafe displayProxy = WaylandProxy(
            adopting: d,
            connectionLifetime: lifetime,
            destroysNativeProxyLocally: false)
    }

    /// Adopt an already-connected fd — one end of a socketpair (for an in-process server, as a nested
    /// compositor or a conformance loopback) or an inherited connection. The fd's ownership transfers
    /// to libwayland (closed on disconnect).
    package init?(fd: Int32) {
        guard let d = unsafe wl_display_connect_to_fd(fd) else { return nil }
        let lifetime = unsafe WaylandClientConnectionLifetime(
            adopting: d)
        connectionLifetime = lifetime
        unsafe displayProxy = WaylandProxy(
            adopting: d,
            connectionLifetime: lifetime,
            destroysNativeProxyLocally: false)
    }

    /// The display fd, for poll()-based loop integration.
    package var fd: Int32 { unsafe wl_display_get_fd(display) }

    fileprivate var displayError: Int32 { unsafe wl_display_get_error(display) }

    /// Queue a protocol barrier without reading the socket or nesting dispatch.
    package func synchronize() throws(WaylandProxyError) -> WaylandSync {
        try WaylandSync(connection: self, callback: displayProxy.sync())
    }

    /// The registry proxy (each call returns a fresh owned `wl_registry`).
    package func getRegistry()
        throws(WaylandProxyError) -> WaylandProxy<WlRegistryClient>
    {
        try displayProxy.getRegistry()
    }

    /// Apply pending requests and flush them to the compositor.
    ///
    /// Returns the libwayland result so an event loop can distinguish write
    /// backpressure (`-1`/`EAGAIN`) from a disconnected compositor.
    @discardableResult
    package func flush() -> Int32 { unsafe wl_display_flush(display) }

    /// Block until the server has processed everything issued so far during bootstrap.
    /// Runtime event loops must use `prepareRead()` instead.
    @discardableResult
    package func bootstrapRoundtrip() -> Int32 {
        precondition(phase == .idle, "cannot roundtrip during a display turn")
        phase = .dispatching
        defer { phase = .idle }
        return unsafe wl_display_roundtrip(display)
    }

    /// Service pending callbacks and flush before publishing the reactor interest.
    /// A callback may issue requests but cannot start a nested display turn.
    package func prepareRead() -> WaylandPreparedRead? {
        guard phase == .idle else { return nil }
        phase = .dispatching
        var dispatched: Int32 = 0
        while unsafe wl_display_prepare_read(display) != 0 {
            let result = unsafe wl_display_dispatch_pending(display)
            guard result >= 0 else {
                phase = .idle
                return nil
            }
            dispatched &+= result
        }
        phase = .prepared
        var events = Int16(POLLIN)
        if flush() < 0 {
            guard errno == EAGAIN else {
                cancelRead()
                return nil
            }
            events |= Int16(POLLOUT)
        }
        return WaylandPreparedRead(
            connection: self, fileDescriptor: fd, events: events,
            dispatchedEventCount: dispatched)
    }

    fileprivate func finishRead(revents: Int16) -> Int32 {
        precondition(phase == .prepared)
        phase = .dispatching
        defer { phase = .idle }
        if revents & Int16(POLLIN) != 0 {
            guard unsafe wl_display_read_events(display) >= 0 else { return -1 }
        } else {
            unsafe wl_display_cancel_read(display)
        }
        let count = unsafe wl_display_dispatch_pending(display)
        guard count >= 0, revents & Int16(POLLERR | POLLHUP | POLLNVAL) == 0 else {
            return -1
        }
        if revents & Int16(POLLOUT) != 0, flush() < 0, errno != EAGAIN {
            return -1
        }
        return count
    }

    fileprivate func cancelRead() {
        precondition(phase == .prepared)
        unsafe wl_display_cancel_read(display)
        phase = .idle
    }

    isolated deinit {
        precondition(phase == .idle, "disconnecting during a display turn")
    }
}

/// The caller retains the barrier until delivery or drops it to cancel observation.
@MainActor
package final class WaylandSync: WlCallbackEvents {
    package enum Result: Equatable, Sendable {
        case pending
        case completed
        case failed(Int32)
    }

    private let connection: WaylandConnection
    private var callback: WaylandProxy<WlCallbackClient>?

    fileprivate init(
        connection: WaylandConnection, callback: WaylandProxy<WlCallbackClient>
    ) throws(WaylandProxyError) {
        self.connection = connection
        self.callback = callback
        try callback.installListener(self)
    }

    package var result: Result {
        guard callback != nil else { return .completed }
        let error = connection.displayError
        return error == 0 ? .pending : .failed(error)
    }

    package func done(_ proxy: WaylandBorrowedProxy<WlCallbackClient>, callback_data: UInt32) {
        callback = nil
    }

    isolated deinit {}
}

/// One reactor interest and the libwayland read it must settle.
@MainActor
package final class WaylandPreparedRead {
    private let connection: WaylandConnection
    private var isActive = true
    package let fileDescriptor: Int32
    package let events: Int16
    package let dispatchedEventCount: Int32

    fileprivate init(
        connection: WaylandConnection, fileDescriptor: Int32, events: Int16,
        dispatchedEventCount: Int32
    ) {
        self.connection = connection
        self.fileDescriptor = fileDescriptor
        self.events = events
        self.dispatchedEventCount = dispatchedEventCount
    }

    /// Return all dispatches in this turn, or a negative result on disconnect.
    @discardableResult
    package func complete(revents: Int16) -> Int32 {
        precondition(isActive, "Wayland read completed more than once")
        isActive = false
        let count = connection.finishRead(revents: revents)
        return count < 0 ? count : dispatchedEventCount &+ count
    }

    /// Cancellation is idempotent, including a late cancellation after delivery.
    package func cancel() {
        guard isActive else { return }
        isActive = false
        connection.cancelRead()
    }

    isolated deinit { cancel() }
}
#endif
