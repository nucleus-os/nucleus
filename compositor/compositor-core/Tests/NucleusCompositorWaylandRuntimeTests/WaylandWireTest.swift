import Testing
import WaylandTestSupport

extension WaylandTestClient {
    /// Send wl_display.get_registry and return the advertised globals parsed from
    /// the wl_registry.global events. `registryId` is the new_id minted for the
    /// registry (default 2). Consumes the registry events; later requests bind
    /// globals by the names discovered here.
    func globals(
        registryId: UInt32 = 2
    ) -> [(name: UInt32, interface: String, version: UInt32)] {
        var req = WireBuilder()
        req.message(object: 1, opcode: 1) { $0.newId(registryId) }  // wl_display.get_registry
        _ = send(req)
        pump()
        var out: [(name: UInt32, interface: String, version: UInt32)] = []
        for m in drainEvents() where m.objectId == registryId && m.opcode == 0 {
            if let g = m.registryGlobal() { out.append(g) }
        }
        return out
    }

    /// Flush server-queued events to the socket and decode everything available.
    func drainEvents() -> [WireMessage] {
        do {
            return try receiveEvents().messages
        } catch {
            Issue.record("Could not drain Wayland events: \(error)")
            return []
        }
    }
}
