@MainActor
package struct WaylandResourceHandle<Interface: WaylandServerInterface> {
    package let referenceValue: WaylandResourceReference<Interface>
    package init(reference: WaylandResourceReference<Interface>) { referenceValue = reference }
    var key: WaylandObjectIdentity { referenceValue.key }
    package func identifiesSameObject(as other: Self) -> Bool { key === other.key }
    func owner<Owner: AnyObject>(as type: Owner.Type) -> Owner? {
        key.owner(Interface.self, as: type)
    }
    package var isLive: Bool { key.isValid }
    package var version: Int32? { referenceValue.version }
    package var clientID: WaylandClientID? { referenceValue.clientID }
    package var objectID: UInt32? { referenceValue.objectID }
    @discardableResult package func destroy() -> Bool { key.cancelCreation() || key.destroy() }
    @discardableResult package func postNoMemory() -> Bool { referenceValue.postNoMemory() }
    @discardableResult package func postError(code: UInt32, message: String) -> Bool {
        guard isLive, let connection = key.connection else { return false }
        connection.fail(.protocolError, object: key.id, code: code, message: message)
        return true
    }
}
