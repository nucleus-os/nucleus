package struct WaylandServerInterfaceDescriptor: Sendable {
    package let wireName: String
    package init(_ name: String) { wireName = name }
}

package protocol WaylandServerInterface {
    associatedtype Requests
    static var descriptor: WaylandServerInterfaceDescriptor { get }
    static var protocolVersion: Int32 { get }
    static var maximumVersion: Int32 { get }
    @MainActor static func methods(_ handler: Requests?) -> WaylandMethods?
}

extension WaylandServerInterface {
    @MainActor package static func methods(_ handler: Requests?) -> WaylandMethods? { nil }
}

/// Called once after invalidation, while the graph still exists.
@MainActor package protocol WaylandResourceOwnerLifetime: AnyObject {
    func willDestroyResourceOwner()
}

@MainActor protocol WaylandDispatchBoxOwning: AnyObject {
    var methods: WaylandMethods? { get }
    var dispatchBoxOwner: AnyObject { get }
}

@MainActor
final class WaylandDispatchBox<Interface: WaylandServerInterface>: WaylandDispatchBoxOwning {
    let methods: WaylandMethods?
    let dispatchBoxOwner: AnyObject
    init<Owner: AnyObject>(
        owner: Owner, handler: Interface.Requests?, methods: WaylandMethods? = nil
    ) {
        self.methods = methods ?? Interface.methods(handler)
        dispatchBoxOwner = owner
    }
}
