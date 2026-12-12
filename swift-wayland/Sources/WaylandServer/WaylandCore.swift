import WaylandWire

/// The generated module supplies the four interface types. The runtime
/// owns semantics and never imports generated dispatch.
@MainActor
final class WaylandCore<
    Display: WaylandServerInterface, Registry: WaylandServerInterface,
    Callback: WaylandServerInterface, Fixes: WaylandServerInterface
> {
    let directory = WaylandDirectory()
    private(set) var serial: UInt32

    init(serial: UInt32 = 0) {
        self.serial = serial
        let fixes = WaylandGlobalBinding(Fixes.self, version: 2, bind: Self.bindFixes)
        _ = directory.publish(fixes, retired: fixes)
    }

    func nextSerial() -> UInt32 {
        serial &+= 1
        return serial
    }

    func install(_ connection: WaylandServerConnection) throws {
        _ = try connection.objects.create(id: 1, interface: Display.self, version: 1) { _ in
            WaylandDispatchBox(
                owner: self, handler: nil,
                methods: WaylandMethods(
                    signature: { opcode, _ in opcode <= 1 ? [.newID] : nil },
                    invoke: self.display))
        }
    }

    private func display(
        _ connection: WaylandServerConnection, _ target: WaylandObjectIdentity,
        _ request: consuming WaylandInputQueue.Request
    ) {
        guard case .newID(let id) = request.values.first else {
            connection.fail(.protocolError); return
        }
        do {
            if request.header.opcode == 0 {
                let callback = try connection.objects.create(
                    id: id, interface: Callback.self, version: 1
                ) { _ in
                    WaylandDispatchBox(owner: self, handler: nil)
                }
                connection.send(sender: id, opcode: 0, signature: [.uint], values: [.uint(serial)])
                callback.destroy()
            } else {
                var registry: WaylandServerRegistry?
                _ = try connection.objects.create(id: id, interface: Registry.self, version: 1) {
                    key in
                    guard
                        let owner = WaylandServerRegistry(
                            connection: connection, directory: directory, key: key)
                    else { return nil }
                    registry = owner
                    return WaylandDispatchBox(
                        owner: owner, handler: nil,
                        methods: WaylandMethods(
                            signature: { opcode, _ in
                                opcode == 0
                                    ? [.uint, .string(nullable: false), .uint, .newID] : nil
                            }, invoke: { _, _, request in owner.bind(request.values) }))
                }
                if let registry { directory.attach(registry) }
            }
        } catch {
            connection.fail(
                .protocolError, object: target.id, code: 0, message: "Cannot create object")
        }
    }

    private final class FixesOwner {}

    private static func bindFixes(
        _ connection: WaylandServerConnection, _ id: UInt32, _ version: Int32
    )
        throws
    {
        _ = try connection.objects.create(id: id, interface: Fixes.self, version: version) { _ in
            WaylandDispatchBox(
                owner: FixesOwner(), handler: nil,
                methods: WaylandMethods(
                    signature: { opcode, version in
                        switch opcode {
                        case 0: []
                        case 1: [.object(nullable: false)]
                        case 2 where version >= 2: [.object(nullable: false), .uint]
                        default: nil
                        }
                    }, invoke: Self.fixes))
        }
    }

    private static func fixes(
        _ connection: WaylandServerConnection, _ target: WaylandObjectIdentity,
        _ request: consuming WaylandInputQueue.Request
    ) {
        if request.header.opcode == 0 { target.destroy(); return }
        guard case .object(let id?) = request.values.first,
            let key = connection.objects.identity(id),
            let registry = connection.objects.owner(
                key, interface: Registry.self, since: 1,
                as: WaylandServerRegistry.self)
        else {
            connection.fail(.protocolError, object: 1, code: 0, message: "Unknown registry")
            return
        }
        if request.header.opcode == 1 {
            key.destroy()
        } else if case .uint(let name) = request.values.last, !registry.acknowledge(name) {
            connection.fail(
                .protocolError, object: target.id, code: 0,
                message: "Invalid removal acknowledgement")
        }
    }
}
