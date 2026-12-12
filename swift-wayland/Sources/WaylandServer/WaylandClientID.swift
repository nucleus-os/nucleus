import WaylandServerC

/// A connection identity remains distinct after the socket and client allocation
/// have both been reused. Only the main actor admits new connections.
package struct WaylandClientID: Hashable, Sendable {
    @MainActor private static var last: UInt = 0
    package let opaqueValue: UInt

    @MainActor package init?() {
        guard Self.last < .max else { return nil }
        Self.last += 1
        opaqueValue = Self.last
    }

    @unsafe package init?(_ client: OpaquePointer?) {
        guard let client = unsafe client,
            let state = unsafe WaylandClientLifetime.state(of: client)
        else { return nil }
        self = state.identity
    }
}

/// The client owns this record through its final resource destructor. The
/// earlier destroy signal fires while resource owners still need the identity.
@MainActor final class WaylandClientLifetime {
    let identity: WaylandClientID
    var disconnected = false
    var retirements: [@MainActor (WaylandClientID) -> Void] = []
    var onDisconnect: (@MainActor (WaylandClientID) -> Void)?

    nonisolated init(_ identity: WaylandClientID) {
        self.identity = identity
    }

    @unsafe nonisolated static func state(of client: OpaquePointer) -> WaylandClientLifetime? {
        guard let data = unsafe wl_client_get_user_data(client) else { return nil }
        return unsafe Unmanaged<WaylandClientLifetime>.fromOpaque(data).takeUnretainedValue()
    }
}
