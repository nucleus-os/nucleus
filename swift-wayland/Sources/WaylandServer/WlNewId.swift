/// The request frame and the constructor share a single claim. It cannot
/// escape either operation, so the client stays alive without a weak lookup
/// or a completion closure back to the frame.
@MainActor final class NewIDClaim {
    let client: WaylandServerConnection
    let id: UInt32
    private var taken = false
    var fulfilled = false

    init(client: WaylandServerConnection, id: UInt32) {
        self.client = client
        self.id = id
    }

    func take() -> WaylandServerConnection? {
        guard !taken, client.end == nil else { return nil }
        taken = true
        return client
    }
}

/// Copies share one claim. A rejected constructor cannot be retried.
@MainActor package struct WlNewId<Interface: WaylandServerInterface>: ~Escapable {
    private let claim: NewIDClaim
    package let id: UInt32
    package let version: Int32
    package let clientID: WaylandClientID

    @_lifetime(borrow scope)
    init<Scope: AnyObject>(
        scope: borrowing Scope, claim: NewIDClaim, version: Int32
    ) {
        self.claim = claim
        clientID = claim.client.client
        self.id = claim.id
        self.version = version
    }

    @discardableResult package func _create<Owner: AnyObject>(
        owner: (WaylandResourceHandle<Interface>) -> Owner?,
        handler: (Owner) -> Interface.Requests?, installed: (Owner) -> Void
    ) -> Owner? {
        guard let client = claim.take() else { return nil }
        return WaylandResource.create(
            client: client, interface: Interface.self, version: version,
            id: id, owner: owner, handler: handler,
            installed: {
                claim.fulfilled = true
                installed($0)
            })
    }

    package func _createBare() -> WaylandResourceReference<Interface>? {
        var result: WaylandResourceReference<Interface>?
        guard
            _create(
                owner: { handle -> BareResource? in
                    let item: WaylandAccounts.Item
                    switch Interface.descriptor.wireName {
                    case "wl_callback": item = .callbacks
                    case "wp_presentation_feedback": item = .feedback
                    default: result = handle.referenceValue; return BareResource()
                    }
                    guard let charge = handle.reserve(item) else { return nil }
                    handle.key.retention = charge
                    result = handle.referenceValue
                    return BareResource()
                },
                handler: { _ in nil }, installed: { _ in }) != nil
        else { return nil }
        return result
    }
}
