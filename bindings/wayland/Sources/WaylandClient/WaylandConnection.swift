// The connection owns display dispatch from the first registry request to disconnect.

#if os(Linux)
package import WaylandClientDispatch

/// Main-actor endpoint for a dedicated display reactor.
@MainActor
package final class WaylandConnection {
    private let session: ClientSession
    private let displayProxy: WaylandProxy<WlDisplayClient>

    package init?(socket: String? = nil) {
        guard let session = ClientSession(socket: socket) else { return nil }
        self.session = session
        displayProxy = session.display()
    }

    package init?(fd: Int32) {
        guard let session = ClientSession(fd: fd) else { return nil }
        self.session = session
        displayProxy = session.display()
    }

    package var eventFD: Int32 { session.eventFD }
    package var displayError: Int32 { session.error }
    package func dispatchEvents() -> Int32 { session.dispatchEvents() }

    /// Queue a protocol barrier without reading the socket or nesting dispatch.
    package func synchronize() throws(WaylandProxyError) -> WaylandSync {
        try WaylandSync(connection: self, callback: displayProxy.sync())
    }

    /// The registry proxy (each call returns a fresh owned `wl_registry`).
    package func getRegistry(subscriptions: [String: ClientSubscription]? = nil)
        throws(WaylandProxyError) -> WaylandProxy<WlRegistryClient>
    {
        try displayProxy.getRegistry(subscriptions: subscriptions)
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

#endif
