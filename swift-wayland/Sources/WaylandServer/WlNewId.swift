// A `new_id` request argument: an object the client has allocated an id for but that the server
// has not yet created. A factory request (wl_compositor.create_surface, xdg_wm_base.get_xdg_surface,
// every *_manager create/get) delivers one; the consumer materializes it into a live wl_resource
// with the owner + request vtable of its choosing — the one thing the generator cannot know.
//
//   * create(owner:) — an object that carries server-side state and/or handles requests; the
//     generated interface fixes its request table and binds its handler once during creation.
//   * createBare()          — a pure-notification object with no owner and no requests (wl_callback):
//     the server only ever sends it an event and destroys it.
//
// `version` is already resolved to min(parent-resource version, child interface's max version), so
// the consumer never recomputes it. Deferring creation to the consumer also means a factory request
// that fails validation simply never creates the object (no create-then-destroy on the error path).

import WaylandServerC

/// Copies of the same request argument share one claim. A rejected
/// constructor must not allow a second attempt to bind the ID.
@MainActor
private final class NewIDClaim {
    private var connection: WaylandClientLifetime?

    init(_ connection: WaylandClientLifetime) { self.connection = connection }

    func take() -> Bool {
        guard let connection else { return false }
        self.connection = nil
        return !connection.disconnected
    }
}

@MainActor
@safe package struct WlNewId<Interface: WaylandServerInterface>: ~Escapable {
    @unsafe private let client: OpaquePointer
    private let claim: NewIDClaim
    package let id: UInt32
    package let version: Int32
    package let clientID: WaylandClientID

    @_lifetime(borrow client)
    @unsafe package init(client: borrowing OpaquePointer, id: UInt32, version: Int32) {
        let state = unsafe WaylandClientLifetime.state(of: client)!
        claim = NewIDClaim(state)
        clientID = state.identity
        unsafe self.client = copy client
        self.id = id
        self.version = version
    }

    /// Implementation seam used by generated, interface-specific owner factories.
    @discardableResult
    @MainActor
    package func _create<Owner: AnyObject>(
        owner: (WaylandResourceHandle<Interface>) -> Owner?,
        handler: (Owner) -> Interface.Requests?,
        installed: (Owner) -> Void
    ) -> Owner? {
        guard claim.take() else { return nil }
        return unsafe WaylandResource.create(
            client: client,
            interface: Interface.self,
            version: version,
            id: id,
            owner: owner,
            handler: handler,
            installed: installed)
    }

    /// Implementation seam used only by generated descriptor-specific bare
    /// factories for genuinely ownerless, requestless notification resources.
    @discardableResult
    @MainActor
    package func _createBare() -> WaylandResourceReference<Interface>? {
        guard claim.take(),
            let resource = unsafe wl_resource_create(
                client, Interface.descriptor.nativeInterface, version, id)
        else { return nil }
        guard let reference = unsafe WaylandResourceReference<Interface>(resource) else {
            unsafe wl_resource_destroy(resource)
            return nil
        }
        return reference
    }
}
