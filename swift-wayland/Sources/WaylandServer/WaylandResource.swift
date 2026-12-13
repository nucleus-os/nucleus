final class BareResource {}

/// Reserve before calling user code. Publish only after the owner is
/// installed. A callback may destroy either resource or the connection.
@MainActor package enum WaylandResource {
    static func create<I: WaylandServerInterface, Owner: AnyObject>(
        client: WaylandServerConnection, interface: I.Type, version: Int32, id: UInt32?,
        owner: (WaylandResourceHandle<I>) -> Owner?, handler: (Owner) -> I.Requests?,
        installed: (Owner) -> Void, publish: (WaylandResourceHandle<I>) -> Bool = { _ in true }
    ) -> Owner? {
        var created: Owner?
        do {
            let key = try client.objects.create(id: id, interface: interface, version: version) {
                key in
                let handle = WaylandResourceReference<I>(key).handle
                guard let value = owner(handle), handle.isLive else { return nil }
                let bound = handler(value)
                guard handle.isLive else { return nil }
                created = value
                return WaylandDispatchBox(owner: value, handler: bound)
            }
            guard let created, publish(WaylandResourceReference<I>(key).handle), key.isLive else {
                key.destroy()
                return nil
            }
            installed(created)
            return key.isLive ? created : nil
        } catch {
            if error == .capacity { client.fail(.capacity) }
            return nil
        }
    }

    package static func createChild<
        P: WaylandServerInterface, I: WaylandServerInterface, Owner: AnyObject
    >(
        parent: WaylandResourceHandle<P>, interface: I.Type, version: Int32,
        owner: (WaylandResourceHandle<I>) -> Owner?, handler: (Owner) -> I.Requests?,
        installed: (Owner) -> Void, publish: (WaylandResourceHandle<I>) -> Bool
    ) -> Owner? {
        guard parent.isLive, let client = parent.key.connection else { return nil }
        return create(
            client: client, interface: interface, version: min(version, I.maximumVersion),
            id: nil, owner: owner, handler: handler, installed: installed,
            publish: { parent.isLive && publish($0) })
    }
}

/// An object identity never aliases a replacement at the same wire number.
/// Only explicitly retained semantic state survives destruction.
@MainActor package struct WaylandResourceReference<Interface: WaylandServerInterface> {
    let key: WaylandObjectIdentity
    private let semanticOwner: AnyObject?
    init(_ key: WaylandObjectIdentity, retaining owner: AnyObject? = nil) {
        self.key = key
        semanticOwner = owner
    }
    package var handle: WaylandResourceHandle<Interface> { WaylandResourceHandle(reference: self) }
    package var isLive: Bool { key.isValid }
    package var version: Int32? { isLive ? key.version : nil }
    package var clientID: WaylandClientID? { isLive ? key.client : nil }
    package var objectID: UInt32? { isLive ? key.id : nil }
    package func retainedSemanticOwner<Owner: AnyObject>(as _: Owner.Type) -> Owner? {
        semanticOwner as? Owner
    }
    @discardableResult package func destroy() -> Bool { key.destroy() }
    @discardableResult package func postNoMemory() -> Bool {
        guard let client = key.connection, isLive else { return false }
        client.fail(.capacity)
        return true
    }
}
