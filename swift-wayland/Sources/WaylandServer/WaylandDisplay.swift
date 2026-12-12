// Owner of a wl_display, its event loop, and socket lifetime. Register `eventLoopFd` once with
// your reactor / poll loop; on readiness call `dispatch()` to run all ready client work, then
// `flushClients()` before the next wait.

import Glibc
import WaylandServerC

/// The native pointers remain valid until this owner deinitializes; every
/// operation is serialized by the caller on the Wayland event-loop thread.
@MainActor
@safe package final class WaylandDisplay {
    let display: OpaquePointer
    private let eventLoop: OpaquePointer
    private let creationListener: UnsafeMutablePointer<wl_listener>
    private var managedClients: [WaylandManagedClient] = []
    private var globalFilter: WaylandGlobalFilter?

    package init?() {
        guard let display = unsafe wl_display_create() else { return nil }
        guard let loop = unsafe wl_display_get_event_loop(display) else {
            unsafe wl_display_destroy(display)
            return nil
        }
        // A paused reader must survive a 24 KiB burst of sync replies.
        // libwayland rounds the queue to powers of two and still flushes at
        // 4 KiB. Keep the smallest fitting queue and a finite slow-reader cap.
        unsafe wl_display_set_default_max_buffer_size(display, 32 * 1024)
        // SHM is a libwayland-owned mechanism: wl_display_init_shm registers the wl_shm global and
        // implements wl_shm/wl_shm_pool/wl_buffer — pool mmap, buffer storage, refcounting —
        // entirely inside libwayland. It advertises ARGB8888 + XRGB8888 by default. A server reads
        // committed pixels at commit time through wl_shm_buffer_get(...) rather than reimplementing
        // any of this in Swift.
        guard unsafe wl_display_init_shm(display) == 0 else {
            unsafe wl_display_destroy(display)
            return nil
        }
        unsafe self.display = display
        unsafe self.eventLoop = loop
        let listener = UnsafeMutablePointer<wl_listener>.allocate(capacity: 1)
        unsafe listener.initialize(to: wl_listener())
        unsafe listener.pointee.notify = waylandClientCreated
        unsafe wl_display_add_client_created_listener(display, listener)
        unsafe creationListener = listener
    }

    /// The aggregate epoll FD libwayland multiplexes every client and event
    /// source onto — the single descriptor a reactor watches for the whole
    /// Wayland subsystem.
    package var eventLoopFd: Int32 {
        unsafe wl_event_loop_get_fd(eventLoop)
    }

    @discardableResult
    package func addSocketAuto() -> String? {
        guard let name = unsafe wl_display_add_socket_auto(display) else { return nil }
        return unsafe String(cString: name)
    }

    @discardableResult
    package func addSocket(named name: String) -> Bool {
        name.withCString { pointer in
            unsafe wl_display_add_socket(display, pointer) == 0
        }
    }

    /// libwayland acquires the socket only when wl_client_create succeeds.
    private func createClient(fd: consuming WaylandOwnedFileDescriptor) -> OpaquePointer? {
        guard let client = unsafe wl_client_create(display, fd.rawValue) else { return nil }
        _ = fd.take()
        return unsafe client
    }

    /// Associate cleanup before the first dispatch on an adopted socket.
    package func adoptClient(
        fd: consuming WaylandOwnedFileDescriptor,
        onDisconnect: (@MainActor (WaylandClientID) -> Void)? = nil
    ) -> WaylandClientID? {
        guard let client = unsafe createClient(fd: fd) else { return nil }
        guard let state = unsafe WaylandClientLifetime.state(of: client) else {
            unsafe wl_client_destroy(client)
            return nil
        }
        state.onDisconnect = onDisconnect
        return state.identity
    }

    /// Adopt a supervisor-provisioned connection whose lifetime must be
    /// explicitly revocable while the display remains alive.
    @MainActor
    package func createManagedClient(
        fd: consuming WaylandOwnedFileDescriptor
    ) -> WaylandManagedClient? {
        guard let client = unsafe createClient(fd: fd) else { return nil }
        guard let identity = unsafe WaylandClientID(client) else {
            unsafe wl_client_destroy(client)
            return nil
        }
        guard
            let managed = unsafe WaylandManagedClient(
                display: self,
                client: client,
                identity: identity)
        else { return nil }
        managedClients.append(managed)
        return managed
    }

    @MainActor
    fileprivate func destroyManagedClient(
        _ managed: WaylandManagedClient
    ) {
        guard let client = unsafe managed.nativeClient else { return }
        unsafe wl_client_destroy(client)
    }

    fileprivate func forgetManagedClient(
        _ managed: WaylandManagedClient
    ) {
        managedClients.removeAll { $0 === managed }
    }

    /// Install one display-wide visibility decision. libwayland evaluates it
    /// both while advertising globals and again when a client binds by name.
    @MainActor
    package func setGlobalFilter(
        _ decision:
            @escaping @MainActor (
                WaylandClientID,
                String
            ) -> Bool
    ) {
        let filter = WaylandGlobalFilter(decision)
        globalFilter = filter
        unsafe wl_display_set_global_filter(
            display,
            waylandDisplayGlobalFilter,
            Unmanaged.passUnretained(filter).toOpaque())
    }

    package func dispatch() {
        _ = unsafe wl_event_loop_dispatch(eventLoop, 0)
    }

    package func flushClients() {
        unsafe wl_display_flush_clients(display)
    }

    private func client(_ id: WaylandClientID) -> OpaquePointer? {
        guard let clients = unsafe wl_display_get_client_list(display) else { return nil }
        var link = unsafe clients.pointee.next
        while let current = unsafe link, unsafe current != clients {
            guard let client = unsafe wl_client_from_link(current) else { return nil }
            if unsafe WaylandClientID(client) == id { return unsafe client }
            unsafe link = wl_client_get_link(client)?.pointee.next
        }
        return nil
    }

    package func processID(of id: WaylandClientID) -> Int32? {
        guard let client = unsafe client(id) else { return nil }
        var pid: pid_t = 0
        unsafe wl_client_get_credentials(client, &pid, nil, nil)
        return pid
    }

    /// Bind a request-scoped new ID to the selected live connection.
    func withNewID<Interface: WaylandServerInterface, Result>(
        on identity: WaylandClientID, id: UInt32, interface: Interface.Type,
        version: Int32, _ body: (WlNewId<Interface>) -> Result?
    ) -> Result? {
        guard id > 1, id < 0xff00_0000, version > 0, version <= Interface.maximumVersion,
            let client = unsafe client(identity),
            unsafe wl_client_get_object(client, id) == nil
        else { return nil }
        return unsafe body(WlNewId(client: client, id: id, version: version))
    }

    func reference<Interface: WaylandServerInterface>(
        on identity: WaylandClientID, id: UInt32, interface: Interface.Type,
        retaining owner: AnyObject? = nil
    ) -> WaylandResourceReference<Interface>? {
        guard let client = unsafe client(identity),
            let resource = unsafe wl_client_get_object(client, id),
            let name = unsafe wl_resource_get_class(resource),
            unsafe String(cString: name) == Interface.descriptor.wireName
        else { return nil }
        return unsafe WaylandResourceReference(resource, retaining: owner)
    }

    package func nextSerial() -> UInt32 {
        unsafe wl_display_next_serial(display)
    }

    /// Destroy every client: the managed ones, then those adopted with
    /// `adoptClient(fd:onDisconnect:)`, which `wl_display_destroy` would leave allocated.
    /// Destroying a client runs its resources' destroy handlers, so the owner
    /// of the objects those handlers reach calls this first in its own
    /// teardown, while they are alive. The display's deinit calls it again
    /// for any client created since, which finds none in an ordered teardown.
    @MainActor
    package func destroyClients() {
        // During display deinit the managed clients' weak back-reference
        // has already cleared. Detach the list before running callbacks.
        while let client = managedClients.popLast() {
            destroyManagedClient(client)
        }
        unsafe wl_display_destroy_clients(display)
    }

    isolated deinit {
        destroyClients()
        unsafe wl_display_set_global_filter(display, nil, nil)
        globalFilter = nil
        unsafe wl_list_remove(&creationListener.pointee.link)
        unsafe creationListener.deinitialize(count: 1)
        unsafe creationListener.deallocate()
        unsafe wl_display_destroy(display)
    }
}

private let waylandClientCreated:
    @convention(c) (UnsafeMutablePointer<wl_listener>?, UnsafeMutableRawPointer?) -> Void = {
        _, data in
        guard let data = unsafe data else { return }
        guard let identity = MainActor.assumeIsolated({ WaylandClientID() }) else {
            unsafe wl_client_post_no_memory(OpaquePointer(data))
            return
        }
        unsafe wl_client_set_user_data(
            OpaquePointer(data),
            Unmanaged.passRetained(WaylandClientLifetime(identity)).toOpaque(),
            waylandClientReleased)
    }

private let waylandClientReleased: @convention(c) (UnsafeMutableRawPointer?) -> Void = { data in
    guard let data = unsafe data else { return }
    let state = unsafe Unmanaged<WaylandClientLifetime>.fromOpaque(data).takeRetainedValue()
    MainActor.assumeIsolated {
        state.disconnected = true
        state.onDisconnect?(state.identity)
        for retire in state.retirements { retire(state.identity) }
    }
}

@MainActor
@safe
package final class WaylandManagedClient {
    package let identity: WaylandClientID
    private weak var display: WaylandDisplay?
    private var client: OpaquePointer?
    private var lifetimeListener:
        UnsafeMutablePointer<
            swift_wayland_resource_lifetime_listener
        >?

    fileprivate init?(
        display: WaylandDisplay,
        client: OpaquePointer,
        identity: WaylandClientID
    ) {
        self.display = display
        unsafe self.client = client
        self.identity = identity
        let owner = unsafe Unmanaged.passUnretained(self).toOpaque()
        guard
            let listener =
                unsafe swift_wayland_resource_lifetime_listener_create(
                    owner,
                    waylandManagedClientDestroyed)
        else {
            unsafe wl_client_destroy(client)
            unsafe self.client = nil
            self.display = nil
            return nil
        }
        unsafe lifetimeListener = listener
        unsafe swift_wayland_client_lifetime_listener_attach(
            listener, client)
    }

    package func destroy() {
        display?.destroyManagedClient(self)
    }

    package var isAlive: Bool {
        unsafe client != nil
    }

    fileprivate var nativeClient: OpaquePointer? {
        unsafe client
    }

    fileprivate func clientDestroyed(
        _ listener:
            UnsafeMutablePointer<
                swift_wayland_resource_lifetime_listener
            >
    ) {
        guard unsafe lifetimeListener == listener else { return }
        unsafe lifetimeListener = nil
        unsafe client = nil
        let owner = display
        display = nil
        unsafe swift_wayland_resource_lifetime_listener_destroy(listener)
        owner?.forgetManagedClient(self)
    }
}

private let waylandManagedClientDestroyed:
    @convention(c) (
        UnsafeMutablePointer<wl_listener>?,
        UnsafeMutableRawPointer?
    ) -> Void = { listener, _ in
        guard let listener = unsafe listener,
            let owner = unsafe swift_wayland_resource_lifetime_listener_owner(
                listener),
            let box = unsafe swift_wayland_resource_lifetime_listener_box(
                listener)
        else { return }
        let managed = unsafe Unmanaged<WaylandManagedClient>
            .fromOpaque(owner).takeUnretainedValue()
        let actorManaged = managed
        nonisolated(unsafe) let actorBox = unsafe box
        MainActor.assumeIsolated {
            unsafe actorManaged.clientDestroyed(actorBox)
        }
    }

@MainActor
private final class WaylandGlobalFilter {
    let decision: @MainActor (WaylandClientID, String) -> Bool

    init(
        _ decision:
            @escaping @MainActor (
                WaylandClientID,
                String
            ) -> Bool
    ) {
        self.decision = decision
    }
}

private let waylandDisplayGlobalFilter:
    @convention(c) (
        OpaquePointer?,
        OpaquePointer?,
        UnsafeMutableRawPointer?
    ) -> Bool = { client, global, data in
        guard let client = unsafe client,
            let global = unsafe global,
            let data = unsafe data,
            let identity = unsafe WaylandClientID(client),
            let interface = unsafe wl_global_get_interface(global),
            let name = unsafe interface.pointee.name
        else { return false }
        let filter = unsafe Unmanaged<WaylandGlobalFilter>
            .fromOpaque(data).takeUnretainedValue()
        let interfaceName = unsafe String(cString: name)
        return MainActor.assumeIsolated {
            filter.decision(identity, interfaceName)
        }
    }
