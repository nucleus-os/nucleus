import Glibc
import WaylandServerC

/// A generated, type-checked declaration of one Wayland global.
///
/// The descriptor phantom type fixes the native interface and request vtable.
/// Handwritten policy supplies only the implementation object, the per-client
/// owner factory, and optional post-install behavior.
@MainActor
@safe
package struct WaylandGlobalSpecification<
    Interface: WaylandServerInterface
> {
    package let implementation: AnyObject
    package let advertisedVersion: Int32
    fileprivate let makeOwner:
        (
            OpaquePointer,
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
        unsafe self.makeOwner = { client, version, id in
            var installedHandle: WaylandResourceHandle<Interface>?
            let created: Owner? = unsafe WaylandResource.create(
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

/// Owns one native global and the complete Swift state required to bind it.
///
/// The native userdata points to this registration, so one process-wide C
/// callback can serve every generated global without erasing the implementation
/// object or repeating a handwritten actor boundary.
@MainActor
@safe
package final class WaylandGlobalRegistration {
    package let implementation: AnyObject
    private let bindOwner:
        (
            OpaquePointer,
            Int32,
            UInt32
        ) -> AnyObject?
    private let advertisedVersion: Int32
    private var global: WaylandGlobal?
    private var withdrawn = false
    private var eligible: Set<WaylandClientID> = []
    private var onRetired: (@MainActor () -> Void)?

    package init?<Interface: WaylandServerInterface>(
        display: WaylandDisplay,
        specification: WaylandGlobalSpecification<Interface>
    ) {
        implementation = specification.implementation
        unsafe bindOwner = specification.makeOwner
        advertisedVersion = specification.advertisedVersion
        global = nil

        let data = unsafe Unmanaged.passUnretained(self).toOpaque()
        guard
            let nativeGlobal = unsafe WaylandGlobal(
                display: display,
                interface: Interface.descriptor.nativeInterface,
                version: specification.advertisedVersion,
                data: data,
                bind: waylandGlobalBind)
        else { return nil }
        global = nativeGlobal
    }

    fileprivate func bind(
        client: OpaquePointer,
        requestedVersion: UInt32,
        id: UInt32
    ) {
        if withdrawn {
            guard let identity = unsafe WaylandClientID(client), eligible.contains(identity) else {
                if let registry = unsafe wl_client_get_object(client, 1) {
                    unsafe swift_wayland_resource_post_error(
                        registry, 0, "global is no longer available")
                }
                return
            }
        }
        let version = Swift.min(
            Int32(clamping: requestedVersion),
            advertisedVersion)
        _ = unsafe bindOwner(client, version, id)
    }

    /// A registry may already have sent a bind when it receives global_remove.
    /// Older clients never acknowledge withdrawal. Keep the registration for
    /// the clients that could see it, until their final resource teardown.
    package func remove(onRetired: @escaping @MainActor () -> Void = {}) {
        guard !withdrawn, let global else { return }
        withdrawn = true
        self.onRetired = onRetired
        unsafe wl_global_remove(global.global)
        if let clients = unsafe wl_display_get_client_list(global.displayOwner.display) {
            var link = unsafe clients.pointee.next
            while let current = unsafe link, unsafe current != clients {
                unsafe link = current.pointee.next
                guard let client = unsafe wl_client_from_link(current),
                    unsafe wl_global_get_name(global.global, client) != 0,
                    let state = unsafe WaylandClientLifetime.state(of: client)
                else { continue }
                // Bound legacy history even for clients that never disconnect.
                guard state.retirements.count < 256 else {
                    unsafe wl_client_post_no_memory(client)
                    // This runs outside request dispatch. Wake even an idle
                    // peer for teardown without mutating the client list here.
                    _ = unsafe shutdown(wl_client_get_fd(client), Int32(SHUT_RDWR))
                    continue
                }
                eligible.insert(state.identity)
                state.retirements.append { [weak self] identity in
                    self?.eligible.remove(identity)
                    self?.retireIfUnused()
                }
            }
        }
        retireIfUnused()
    }

    private func retireIfUnused() {
        guard eligible.isEmpty else { return }
        global = nil
        let notify = onRetired
        onRetired = nil
        notify?()
    }

    isolated deinit {
        // Destroy the native global while its userdata registration and display
        // are both still alive.
        global = nil
    }
}

private let waylandGlobalBind:
    @convention(c) (
        OpaquePointer?,
        UnsafeMutableRawPointer?,
        UInt32,
        UInt32
    ) -> Void = { client, data, version, id in
        guard let client = unsafe client, let data = unsafe data else { return }
        let registration = unsafe Unmanaged<WaylandGlobalRegistration>
            .fromOpaque(data).takeUnretainedValue()
        nonisolated(unsafe) let actorClient = unsafe client
        let actorRegistration = registration
        MainActor.assumeIsolated {
            unsafe actorRegistration.bind(
                client: actorClient,
                requestedVersion: version,
                id: id)
        }
    }
