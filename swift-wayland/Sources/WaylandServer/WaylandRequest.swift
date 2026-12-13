package import WaylandWire

@MainActor package struct WaylandRequest<Interface: WaylandServerInterface>: ~Escapable {
    let key: WaylandObjectIdentity
    package var version: Int32 { key.version }
    package var clientID: WaylandClientID? { key.client }
    package var objectID: UInt32 { key.id }

    @_lifetime(borrow frame)
    init(_ frame: borrowing WaylandInbound<Interface>) {
        key = frame.key
    }

    package func destroy() { key.destroy() }
    package func postNoMemory() { key.connection?.fail(.capacity) }
    package func postError(code: UInt32, message: String) {
        guard key.isValid else { return }
        key.connection?.fail(.protocolError, object: key.id, code: code, message: message)
    }
}

@MainActor package struct WaylandBorrowedObject<Interface: WaylandServerInterface>: ~Escapable {
    private let key: WaylandObjectIdentity
    package var version: Int32 { key.version }
    package var clientID: WaylandClientID? { key.client }

    @_lifetime(borrow frame)
    init<T>(_ frame: borrowing WaylandInbound<T>, key: WaylandObjectIdentity) {
        self.key = key
    }

    package func owner<Owner: AnyObject>(as type: Owner.Type) -> Owner? {
        key.owner(Interface.self, as: type)
    }
    package func retainedReference(retaining semanticOwner: AnyObject? = nil)
        -> WaylandResourceReference<Interface>?
    {
        guard key.isValid else { return nil }
        return WaylandResourceReference(key, retaining: semanticOwner)
    }
}

/// Each generated method supplies a signature before the queue gives up
/// any file descriptors. The invocation owns all unconsumed rights.
extension WaylandMethods {
    package init<I>(
        _ interface: I.Type,
        signature: @escaping (UInt16, Int32) -> [WireKind]?,
        invoke: @escaping @MainActor (WaylandInbound<I>) throws -> Void
    ) {
        self.init(
            signature: signature,
            invoke: {
                (
                    client: WaylandServerConnection, key: WaylandObjectIdentity,
                    message: consuming WaylandInputQueue.Request
                ) in
                let frame = WaylandInbound<I>(client, key, message)
                do {
                    try invoke(frame)
                    if let claim = frame.claim,
                        !claim.fulfilled && client.objects.identity(claim.id) == nil
                    {
                        client.fail(
                            .protocolError, object: key.id, code: 0, message: "Unfulfilled new ID")
                    }
                } catch {
                    client.fail(
                        .protocolError, object: 1, code: 1, message: "Invalid object argument")
                }
            })
    }
}

@MainActor package final class WaylandInbound<I: WaylandServerInterface> {
    let key: WaylandObjectIdentity
    let client: WaylandServerConnection
    private var message: WaylandInputQueue.Request
    var claim: NewIDClaim?
    package var opcode: UInt16 { message.header.opcode }

    init(
        _ client: WaylandServerConnection, _ key: WaylandObjectIdentity,
        _ message: consuming WaylandInputQueue.Request
    ) {
        self.client = client
        self.key = key
        self.message = message
    }

    package func request() -> WaylandRequest<I> { WaylandRequest(self) }
    package func int(_ i: Int) throws -> Int32 {
        guard case .int(let v) = message.values[i] else { throw WireFailure.wrongSignature }
        return v
    }
    package func uint(_ i: Int) throws -> UInt32 {
        guard case .uint(let v) = message.values[i] else { throw WireFailure.wrongSignature }
        return v
    }
    package func fixed(_ i: Int) throws -> Double {
        guard case .fixed(let v) = message.values[i] else { throw WireFailure.wrongSignature }
        return Double(v) / 256
    }
    package func optionalString(_ i: Int) throws -> String? {
        guard case .string(let v) = message.values[i] else { throw WireFailure.wrongSignature }
        return v
    }
    package func string(_ i: Int) throws -> String {
        guard let value = try optionalString(i) else { throw WireFailure.nullArgument }
        return value
    }
    @_lifetime(borrow self)
    package func array(_ i: Int) throws -> WaylandArrayView {
        guard case .array(let v) = message.values[i] else { throw WireFailure.wrongSignature }
        return WaylandArrayView(self, storage: v)
    }
    package func fd(_ i: Int) throws -> WaylandOwnedFileDescriptor {
        guard case .descriptor = message.values[i], let right = message.rights.take()
        else { throw WireFailure.missingDescriptor }
        return right
    }
    @_lifetime(borrow self)
    package func optionalObject<T>(_ i: Int, _ type: T.Type) throws -> WaylandBorrowedObject<T>? {
        guard case .object(let id) = message.values[i] else { throw WireFailure.wrongSignature }
        guard let id else { return nil }
        guard let object = client.objects.identity(id), object.interface == ObjectIdentifier(type)
        else { throw WireFailure.invalidSender }
        return WaylandBorrowedObject(self, key: object)
    }
    @_lifetime(borrow self)
    package func object<T>(_ i: Int, _ type: T.Type) throws -> WaylandBorrowedObject<T> {
        guard let object = try optionalObject(i, type) else { throw WireFailure.nullArgument }
        return object
    }
    @_lifetime(borrow self)
    package func child<T>(_ i: Int, _ type: T.Type) throws -> WlNewId<T> {
        guard case .newID(let id) = message.values[i], client.objects.canCreate(id)
        else { throw WireFailure.invalidSender }
        let claim = NewIDClaim(client: client, id: id)
        self.claim = claim
        return WlNewId(scope: self, claim: claim, version: min(key.version, T.maximumVersion))
    }
}
