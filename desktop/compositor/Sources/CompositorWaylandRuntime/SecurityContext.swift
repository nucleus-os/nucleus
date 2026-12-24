// wp_security_context_v1 — sandbox identity, and the gate it exists to enable.
//
// The mechanism is the whole point: a sandboxed client is not identified by
// guessing at its pid, cgroup, or executable, but by *which socket it connected
// on*. A sandbox manager (Flatpak's portal, say) creates a listening socket,
// commits an identity for it, and hands that socket to the confined app. Every
// client that arrives on it carries that identity by construction, and nothing
// the client does can forge or shed it.
//
// Without this, every Wayland client on the system can read the clipboard
// through ext-data-control and capture the screen through wlr-screencopy, with
// no consent step. Those globals are hidden from sandboxed clients here.

import Glibc
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

/// The sandbox identity a client connected under.
package struct SecurityContextIdentity: Equatable, Hashable, Sendable {
    /// Reverse-DNS name of the sandbox technology, e.g. `org.flatpak`.
    package var sandboxEngine: String
    /// The confined application's identifier within that engine.
    package var appID: String
    /// Distinguishes two instances of the same application.
    package var instanceID: String

    package init(sandboxEngine: String, appID: String = "", instanceID: String = "") {
        self.sandboxEngine = sandboxEngine
        self.appID = appID
        self.instanceID = instanceID
    }
}

/// Globals withheld from sandboxed clients.
///
/// Each grants authority over the session as a whole rather than over the
/// client's own surfaces: reading what every other application copied, watching
/// or recording every other application's pixels, enumerating and controlling
/// windows the client does not own, or reconfiguring the display. A confined
/// application that could reach any of these would not be confined.
///
/// The security-context manager withholds itself, so a sandboxed client cannot
/// mint an identity — nesting is forbidden by the protocol, and hiding the
/// global is the enforcement that makes the error unreachable in practice.
package enum PrivilegedGlobals {
    package static let interfaceNames: Set<String> = [
        "ext_data_control_manager_v1",
        "zwlr_data_control_manager_v1",
        "zwlr_screencopy_manager_v1",
        "ext_image_copy_capture_manager_v1",
        "ext_output_image_capture_source_manager_v1",
        "ext_foreign_toplevel_image_capture_source_manager_v1",
        "zwlr_foreign_toplevel_manager_v1",
        "ext_foreign_toplevel_list_v1",
        "ext_workspace_manager_v1",
        "zwlr_gamma_control_manager_v1",
        "zwlr_output_manager_v1",
        "zwlr_output_power_manager_v1",
        "zwp_input_method_manager_v2",
        "zwp_virtual_keyboard_manager_v1",
        "xwayland_shell_v1",
        "wp_security_context_manager_v1",
    ]

    /// Whether a client carrying `identity` may see `interface`.
    ///
    /// Confinement is the only rule here. Xwayland's protocol is scoped to one
    /// specific client rather than to confinement, so `RouterHost` owns that
    /// rule and applies it before consulting this one.
    package static func allows(
        interface: String, identity: SecurityContextIdentity?
    ) -> Bool {
        guard identity != nil else { return true }
        return !interfaceNames.contains(interface)
    }
}

@MainActor
@safe final class SecurityContextManager: WpSecurityContextManagerV1Requests {
    private let display: WaylandDisplay
    /// Identity per connected client. Cleared when the client goes away.
    private var identities: [WaylandClientID: SecurityContextIdentity] = [:]

    init(display: WaylandDisplay) {
        self.display = display
    }

    /// The identity a client connected under, or nil if it is unconfined.
    func identity(of client: WaylandClientID) -> SecurityContextIdentity? {
        identities[client]
    }

    func createListener(
        _ request: WaylandRequest<WpSecurityContextManagerV1Server>,
        id: WlNewId<WpSecurityContextV1Server>,
        listen_fd: consuming WaylandOwnedFileDescriptor,
        close_fd: consuming WaylandOwnedFileDescriptor
    ) {
        let listen = listen_fd.take()
        let close = close_fd.take()

        // A sandboxed client must not be able to mint identities. The global
        // filter already hides this manager from one, so reaching here means
        // the filter is misconfigured — fail loudly rather than silently
        // granting the escape.
        if let client = request.clientID, identities[client] != nil {
            _ = Glibc.close(listen)
            _ = Glibc.close(close)
            request.postError(
                .nested,
                message: "a sandboxed client cannot create a security context")
            return
        }

        guard Self.isListeningSocket(listen) else {
            _ = Glibc.close(listen)
            _ = Glibc.close(close)
            request.postError(
                .invalidListenFd,
                message: "listen_fd is not a listening socket")
            return
        }

        let context = id.create(owner: { _ in
            SecurityContext(manager: self, listenFD: listen, closeFD: close)
        })
        if context == nil {
            _ = Glibc.close(listen)
            _ = Glibc.close(close)
        }
    }

    /// `SO_ACCEPTCONN` is the only honest way to answer this: a socket the
    /// client never called `listen` on would silently accept nothing forever.
    private static func isListeningSocket(_ descriptor: Int32) -> Bool {
        var accepting: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        let result = withUnsafeMutablePointer(to: &accepting) {
            unsafe getsockopt(
                descriptor, SOL_SOCKET, SO_ACCEPTCONN, $0, &length)
        }
        return result == 0 && accepting != 0
    }

    func activate(
        owner: WaylandClientID, identity: SecurityContextIdentity, listenFD: Int32, closeFD: Int32
    ) -> Bool {
        display.listen(
            for: owner, socket: WaylandOwnedFileDescriptor(listenFD),
            revoke: WaylandOwnedFileDescriptor(closeFD),
            admitted: { [weak self] id in self?.identities[id] = identity },
            disconnected: { [weak self] id in self?.identities[id] = nil })
    }

    /// Whether a client may see a global. Installed as the display filter.
    func allows(client: WaylandClientID, interface: String) -> Bool {
        PrivilegedGlobals.allows(
            interface: interface, identity: identities[client])
    }
}

/// One uncommitted security context: metadata being assembled.
@MainActor
@safe final class SecurityContext: WpSecurityContextV1Requests {
    private let manager: SecurityContextManager
    private var listenFD: Int32
    private var closeFD: Int32
    private var sandboxEngine: String?
    private var appID: String?
    private var instanceID: String?
    private var committed = false

    init(manager: SecurityContextManager, listenFD: Int32, closeFD: Int32) {
        self.manager = manager
        self.listenFD = listenFD
        self.closeFD = closeFD
    }

    isolated deinit {
        // Uncommitted contexts own their descriptors; a committed one handed
        // them to its listener and zeroed these.
        if listenFD >= 0 { _ = Glibc.close(listenFD) }
        if closeFD >= 0 { _ = Glibc.close(closeFD) }
    }

    func destroy(_ request: WaylandRequest<WpSecurityContextV1Server>) {
        request.destroy()
    }

    func setSandboxEngine(
        _ request: WaylandRequest<WpSecurityContextV1Server>, name: String
    ) {
        guard check(request, current: sandboxEngine, value: name) else { return }
        sandboxEngine = name
    }

    func setAppId(
        _ request: WaylandRequest<WpSecurityContextV1Server>, app_id: String
    ) {
        guard check(request, current: appID, value: app_id) else { return }
        appID = app_id
    }

    func setInstanceId(
        _ request: WaylandRequest<WpSecurityContextV1Server>, instance_id: String
    ) {
        guard check(request, current: instanceID, value: instance_id)
        else { return }
        instanceID = instance_id
    }

    /// Shared precondition for every setter: not already committed, not already
    /// set, and the value itself well-formed.
    private func check(
        _ request: WaylandRequest<WpSecurityContextV1Server>,
        current: String?,
        value: String
    ) -> Bool {
        guard !committed else {
            request.postError(
                .alreadyUsed, message: "security context already committed")
            return false
        }
        guard current == nil else {
            request.postError(.alreadySet, message: "metadata already set")
            return false
        }
        guard !value.isEmpty, !value.utf8.contains(0) else {
            request.postError(
                .invalidMetadata, message: "metadata must be non-empty text")
            return false
        }
        return true
    }

    func commit(_ request: WaylandRequest<WpSecurityContextV1Server>) {
        guard !committed else {
            request.postError(
                .alreadyUsed, message: "security context already committed")
            return
        }
        // The engine names the confinement technology, which is what makes the
        // identity meaningful; an app id with no engine identifies nothing.
        guard let sandboxEngine else {
            request.postError(
                .invalidMetadata,
                message: "sandbox engine must be set before commit")
            return
        }
        guard let owner = request.clientID else { return }
        committed = true
        let accepted = manager.activate(
            owner: owner,
            identity: SecurityContextIdentity(
                sandboxEngine: sandboxEngine, appID: appID ?? "", instanceID: instanceID ?? ""),
            listenFD: listenFD, closeFD: closeFD)
        listenFD = -1
        closeFD = -1
        if !accepted { request.postNoMemory() }
    }
}
