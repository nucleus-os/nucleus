@MainActor
@safe
package struct WaylandGlobalSpecification<
    Interface: WaylandServerInterface
> {
    package let implementation: AnyObject
    package let advertisedVersion: Int32
    fileprivate let makeOwner:
        (
            WaylandServerConnection,
            Int32,
            UInt32
        ) -> AnyObject?

    package init<Implementation: AnyObject, Owner: AnyObject>(
        implementation: Implementation,
        advertisedVersion: Int32,
        owner:
            @escaping (
                Implementation,
                WaylandResourceHandle<Interface>
            ) -> Owner?,
        handler: @escaping (Owner) -> Interface.Requests?,
        installed:
            @escaping (
                Implementation,
                Owner,
                WaylandResourceHandle<Interface>
            ) -> Void
    ) {
        self.implementation = implementation
        self.advertisedVersion = Swift.min(
            advertisedVersion, Interface.maximumVersion)
        self.makeOwner = { client, version, id in
            var installedHandle: WaylandResourceHandle<Interface>?
            let created: Owner? = WaylandResource.create(
                client: client,
                interface: Interface.self,
                version: version,
                id: id,
                owner: { handle in
                    installedHandle = handle
                    return owner(implementation, handle)
                },
                handler: handler,
                installed: { resourceOwner in
                    guard let installedHandle else { return }
                    installed(
                        implementation, resourceOwner, installedHandle)
                })
            return created
        }
    }
}

/// The last registry eligible for a late bind owns the retirement.
@MainActor package final class WaylandGlobalRegistration {
    package let implementation: AnyObject
    private weak var directory: WaylandDirectory?
    private let name: UInt32
    package init?<I: WaylandServerInterface>(
        display: WaylandDisplay, specification: WaylandGlobalSpecification<I>
    ) {
        guard specification.advertisedVersion > 0 else { return nil }
        let binding = WaylandGlobalBinding(I.self, version: specification.advertisedVersion) {
            connection, id, version in
            guard connection.objects.canCreate(id),
                specification.makeOwner(connection, version, id) != nil
            else {
                throw WaylandObjectTable.Failure.unfulfilled
            }
        }
        guard let name = display.directory.publish(binding, retired: binding) else { return nil }
        self.name = name
        directory = display.directory
        implementation = specification.implementation
    }

    package func remove(onRetired: @escaping @MainActor () -> Void = {}) {
        guard let directory else { return }
        self.directory = nil
        directory.globals[name]?.retired.onRetired = onRetired
        directory.withdraw(name)
    }

    isolated deinit { directory?.withdraw(name) }
}
