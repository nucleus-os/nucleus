// Typed registry binding for Wayland client globals.

#if os(Linux)
package import WaylandClientDispatch

/// The type-erased storage accepted by `WaylandRegistry`.
///
/// Consumers construct the generic `DesiredGlobal<Interface>` subclass. Erasure
/// exists only so requirements for different interfaces can share one array; the
/// bind closure has already captured and checked the concrete interface type.
@MainActor
@safe package class AnyDesiredGlobal {
    fileprivate let interfaceName: String
    fileprivate let multiple: Bool
    fileprivate let subscription: ClientSubscription
    fileprivate let publish: (UInt32, AnyObject) -> AnyBoundGlobal

    fileprivate init(
        interfaceName: String, multiple: Bool, subscription: ClientSubscription,
        publish: @escaping (UInt32, AnyObject) -> AnyBoundGlobal
    ) {
        self.interfaceName = interfaceName
        self.multiple = multiple
        self.subscription = subscription
        self.publish = publish
    }

    package var wireInterfaceName: String {
        interfaceName
    }

    package var acceptsMultiple: Bool {
        multiple
    }
}

/// A typed registry-global requirement and its lifecycle callbacks.
@MainActor
@safe
package final class DesiredGlobal<
    Interface: WaylandClientInterface
>: AnyDesiredGlobal {
    package init(
        maximumVersion: UInt32 = Interface.protocolVersion,
        allowsMultiple: Bool = false,
        onBind: @escaping (BoundGlobal<Interface>) -> Void = { _ in },
        onRemove: @escaping (BoundGlobal<Interface>) -> Void = { _ in }
    ) {
        precondition(
            maximumVersion <= Interface.protocolVersion,
            "consumer maximum exceeds the generated protocol maximum")
        let name = Interface.descriptor.wireName
        super.init(
            interfaceName: name,
            multiple: allowsMultiple,
            subscription: ClientSubscription(
                Interface.self, maximum: maximumVersion, multiple: allowsMultiple),
            publish: { name, value in
                // Subscription and publication share the concrete interface.
                let proxy = value as! WaylandProxy<Interface>
                let bound = BoundGlobal(
                    name: name,
                    proxy: proxy,
                    version: proxy.version)
                return AnyBoundGlobal(
                    interfaceType: Interface.self,
                    value: bound,
                    proxy: proxy,
                    onRemove: { onRemove(bound) },
                    onBind: { onBind(bound) })
            })
    }
}

/// One interface-typed registry binding.
@safe
package struct BoundGlobal<
    Interface: WaylandClientInterface
> {
    package let name: UInt32
    package let proxy: WaylandProxy<Interface>
    package let version: UInt32
}

@MainActor
@safe private final class AnyBoundGlobal {
    let interfaceID: ObjectIdentifier
    let value: Any
    let proxy: AnyObject
    let onRemove: () -> Void
    let onBind: () -> Void

    init<Interface: WaylandClientInterface>(
        interfaceType: Interface.Type,
        value: BoundGlobal<Interface>,
        proxy: WaylandProxy<Interface>,
        onRemove: @escaping () -> Void,
        onBind: @escaping () -> Void
    ) {
        interfaceID = ObjectIdentifier(interfaceType)
        self.value = value
        self.proxy = proxy
        self.onRemove = onRemove
        self.onBind = onBind
    }
}

/// Owns the registry proxy and exposes only interface-typed bound proxies.
@MainActor
@safe package final class WaylandRegistry {
    private let registry: WaylandProxy<WlRegistryClient>
    private let wanted: [String: AnyDesiredGlobal]
    private var bound: [UInt32: AnyBoundGlobal] = [:]

    package init?(
        _ connection: WaylandConnection,
        wanting requirements: [AnyDesiredGlobal]
    ) {
        var wanted: [String: AnyDesiredGlobal] = [:]
        for requirement in requirements {
            precondition(
                wanted[requirement.interfaceName] == nil,
                "duplicate desired Wayland interface \(requirement.interfaceName)")
            wanted[requirement.interfaceName] = requirement
        }
        guard
            let registry = try? connection.getRegistry(
                subscriptions: wanted.mapValues { $0.subscription })
        else {
            return nil
        }
        self.registry = registry
        self.wanted = wanted
        do {
            try registry.observe(self)
        } catch {
            return nil
        }
    }

    isolated deinit {
        try? registry.destroyLocally()
    }

    package func singleton<Interface: WaylandClientInterface>(
        _ interface: Interface.Type
    ) -> WaylandProxy<Interface>? {
        binding(interface)?.proxy
    }

    package func instances<Interface: WaylandClientInterface>(
        _ interface: Interface.Type
    ) -> [WaylandProxy<Interface>] {
        bindings(interface).map(\.proxy)
    }

    package func binding<Interface: WaylandClientInterface>(
        _ interface: Interface.Type
    ) -> BoundGlobal<Interface>? {
        bindings(interface).first
    }

    package func bindings<Interface: WaylandClientInterface>(
        _ interface: Interface.Type
    ) -> [BoundGlobal<Interface>] {
        let interfaceID = ObjectIdentifier(interface)
        return bound.values.compactMap { entry in
            guard entry.interfaceID == interfaceID else {
                return nil
            }
            return entry.value as? BoundGlobal<Interface>
        }
    }

}

extension WaylandRegistry: ClientRegistryReceiver {
    package func bound<I: WaylandClientInterface>(_ name: UInt32, proxy: WaylandProxy<I>) {
        guard let requirement = wanted[I.descriptor.wireName] else { return }
        let global = requirement.publish(name, proxy)
        bound[name] = global
        global.onBind()
    }

    package func removed(_ name: UInt32) {
        guard let removed = bound.removeValue(forKey: name) else {
            return
        }
        removed.onRemove()
    }
}

#endif
