package import WaylandServerC

/// A handler may destroy its target or another argument before returning.
/// Immutable identity survives that transition. Operations consult the
/// original resource lifetime so they cannot reach a replacement.
@MainActor
@safe
package struct WaylandRequest<Interface: WaylandServerInterface>: ~Escapable {
    private let handle: WaylandResourceHandle<Interface>?
    package let version: Int32
    package let clientID: WaylandClientID?
    package let objectID: UInt32

    @_lifetime(borrow resource)
    package init(_ resource: UnsafeMutablePointer<wl_resource>) {
        version = unsafe wl_resource_get_version(resource)
        clientID = unsafe WaylandClientID(wl_resource_get_client(resource))
        objectID = unsafe wl_resource_get_id(resource)
        handle = unsafe WaylandResource.binding(of: resource, interface: Interface.self)?
            .nativeHandle
    }

    package func destroy() { handle?.destroy() }

    package func postNoMemory() { handle?.postNoMemory() }

    package func postError(code: UInt32, message: String) {
        handle?.postError(code: code, message: message)
    }
}

/// A request-scoped, interface-typed reference to another Wayland resource.
@MainActor
@safe
package struct WaylandBorrowedObject<Interface: WaylandServerInterface>: ~Escapable {
    private let handle: WaylandResourceHandle<Interface>?
    package let version: Int32
    package let clientID: WaylandClientID?

    @_lifetime(borrow resource)
    package init(_ resource: UnsafeMutablePointer<wl_resource>) {
        version = unsafe wl_resource_get_version(resource)
        clientID = unsafe WaylandClientID(wl_resource_get_client(resource))
        // Foreign objects such as libwayland's SHM buffers have no Swift
        // binding. Only these need a new lifetime listener.
        handle =
            unsafe WaylandResource.binding(of: resource, interface: Interface.self)?.nativeHandle
            ?? WaylandResourceHandle(resource)
        if handle == nil { unsafe wl_resource_post_no_memory(resource) }
    }

    package func owner<Owner: AnyObject>(as type: Owner.Type) -> Owner? {
        handle?.owner(as: type)
    }

    package func retainedReference(
        retaining semanticOwner: AnyObject? = nil
    ) -> WaylandResourceReference<Interface>? {
        guard let handle, handle.isLive else { return nil }
        guard let semanticOwner else { return handle.referenceValue }
        return unsafe WaylandResourceReference(handle.resource, retaining: semanticOwner)
    }
}
