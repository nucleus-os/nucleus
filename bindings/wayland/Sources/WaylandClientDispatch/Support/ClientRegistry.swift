#if os(Linux)
import WaylandClientC

/// The UI sees the ordered results of binding and removal. The connection
/// can negotiate a global and start serving it before this actor runs.
@MainActor
package protocol ClientRegistryReceiver: AnyObject {
    func bound<I: WaylandClientInterface>(_ name: UInt32, proxy: WaylandProxy<I>)
    func removed(_ name: UInt32)
}

package struct ClientSubscription: Sendable {
    let multiple: Bool
    let bind: @Sendable (WaylandClientListenerContext, UInt32, UInt32) throws -> Void

    package init<I: WaylandClientInterface>(_ type: I.Type, maximum: UInt32, multiple: Bool) {
        self.multiple = multiple
        bind = { context, name, advertised in
            let target = context.target
            let route = ClientRoute(version: min(advertised, maximum, I.maximumVersion))
            try context.native.bind(target.identity, name, route, type)
            context.native.post(bytes: 0, rights: 0) { session in
                let proxy = WaylandProxy<I>(session: session, route: route)
                (target.owner as? any ClientRegistryReceiver)?.bound(name, proxy: proxy)
            }
        }
    }
}

extension NativeClient {
    func bind<I: WaylandClientInterface>(
        _ key: UInt, _ name: UInt32, _ route: ClientRoute, _: I.Type
    )
        throws(WaylandProxyError)
    {
        let registry = try unsafe proxy(key)
        guard
            let created = unsafe wl_registry_bind(
                registry, name, I.descriptor.nativeInterface, route.version)
        else { throw .proxyCreationFailed }
        try unsafe adopt(OpaquePointer(created), route, I.self)
    }
}

/// One table per native registry, accessed only during owner dispatch.
final class ClientRegistry {
    private let subscriptions: [String: ClientSubscription]
    private var globals: [UInt32: String] = [:]

    init(_ subscriptions: [String: ClientSubscription]) { self.subscriptions = subscriptions }

    func global(
        _ context: WaylandClientListenerContext, name: UInt32, interface: String, version: UInt32
    ) {
        guard let subscription = subscriptions[interface],
            subscription.multiple || !globals.values.contains(interface)
        else { return }
        guard globals[name] == nil, version != 0, globals.count < 4096 else {
            context.native.rejectRegistry()
            return
        }
        do {
            try subscription.bind(context, name, version)
            globals[name] = interface
        } catch {
            context.native.rejectRegistry()
        }
    }

    func globalRemove(_ context: WaylandClientListenerContext, name: UInt32) {
        guard globals.removeValue(forKey: name) != nil else { return }
        let target = context.target
        context.native.post(bytes: 0, rights: 0) { _ in
            (target.owner as? any ClientRegistryReceiver)?.removed(name)
        }
    }
}

extension WaylandProxy where Interface == WlRegistryClient {
    package func observe(_ receiver: any ClientRegistryReceiver) throws(WaylandProxyError) {
        try installListener(owner: receiver)
    }
}
#endif
