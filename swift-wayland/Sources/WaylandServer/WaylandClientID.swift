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
}
