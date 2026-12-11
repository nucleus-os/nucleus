// ext_foreign_toplevel_list_v1: the read-only list of the desktop's
// application windows, projected from the window model as the wlr toplevel
// manager is, without its control requests. Each window's handle carries an
// identifier no other window ever has, which image capture sources and other
// protocols name a toplevel by.

internal import NucleusCompositorServer
import WaylandServer
import WaylandServerC
import WaylandServerDispatch

/// The list's global, shared by every client's projection.
@MainActor
final class ExtForeignToplevelList {
    fileprivate let server: NucleusCompositorServer
    /// Distinguishes this compositor's windows from any earlier one's, whose
    /// window IDs start over.
    private let epoch = UInt64.random(in: 1...UInt64.max)

    init(server: NucleusCompositorServer) {
        self.server = server
    }

    /// The identifier of `windowID`: the same in every client's list, and
    /// never another window's.
    func identifier(of windowID: UInt64) -> String {
        let epoch = String(epoch, radix: 16)
        let window = String(windowID, radix: 16)
        return String(repeating: "0", count: 16 - epoch.count) + epoch
            + String(repeating: "0", count: 16 - window.count) + window
    }

    /// The window a client's handle names, while it is listed.
    func windowID(
        of handle: WaylandBorrowedObject<ExtForeignToplevelHandleV1Server>
    ) -> UInt64? {
        handle.owner(as: ExtForeignToplevelListHandle.self).flatMap(\.windowID)
    }
}

/// One client's list: a model observer that lists each application window as
/// it maps and closes its handle when it goes.
@MainActor
@safe final class ExtForeignToplevelListClient: DesktopModelObserver {
    private let list: ExtForeignToplevelList
    private let resource: WaylandResourceHandle<ExtForeignToplevelListV1Server>
    private var handles = WeakObjectMap<UInt64, ExtForeignToplevelListHandle>()
    private var stopped = false

    init(
        resource: WaylandResourceHandle<ExtForeignToplevelListV1Server>,
        list: ExtForeignToplevelList
    ) {
        self.resource = resource
        self.list = list
    }

    /// Observe the model; its replay lists the windows already mapped.
    func start() { list.server.addObserver(self) }

    func desktopModelDidChange(_ changes: [DesktopChange]) {
        guard !stopped else { return }
        for change in changes {
            switch change {
            case .windowAdded(let id), .windowChanged(let id): reconcile(id)
            case .windowRemoved(let id): close(id)
            default: break
            }
        }
    }

    /// The windows a taskbar lists: mapped application toplevels, not the
    /// shell's own layer surfaces.
    private func qualifies(_ window: Window) -> Bool {
        window.mapped && window.isManagedAppWindow() && window.layerHost == nil
    }

    private func reconcile(_ windowID: UInt64) {
        guard resource.isLive, let window = list.server.window(id: windowID) else { return }
        guard qualifies(window) else { return close(windowID) }
        let handle: ExtForeignToplevelListHandle
        if let listed = handles.value(forKey: windowID) {
            handle = listed
        } else {
            guard
                let created = resource.createToplevel(
                    owner: { ExtForeignToplevelListHandle(resource: $0, windowID: windowID) },
                    installed: { _ in })
            else { return }
            handles.insert(created, forKey: windowID)
            created.resource.sendIdentifier(identifier: list.identifier(of: windowID))
            handle = created
        }
        var changed = false
        if handle.titleSent != window.title {
            handle.titleSent = window.title
            handle.resource.sendTitle(title: window.title)
            changed = true
        }
        if handle.appIdSent != window.appId {
            handle.appIdSent = window.appId
            handle.resource.sendAppId(app_id: window.appId)
            changed = true
        }
        if changed || !handle.announced {
            handle.announced = true
            handle.resource.sendDone()
        }
    }

    private func close(_ windowID: UInt64) {
        guard let handle = handles.value(forKey: windowID) else { return }
        handles.removeValue(forKey: windowID)
        handle.windowID = nil
        handle.resource.sendClosed()
    }

    fileprivate func stop() {
        guard !stopped else { return }
        stopped = true
        list.server.removeObserver(self)
        resource.sendFinished()
    }
}

extension ExtForeignToplevelListClient: ExtForeignToplevelListV1Requests {
    func stop(_ request: WaylandRequest<ExtForeignToplevelListV1Server>) {
        stop()
    }
}

/// One listed window in one client's list. Its window ID clears when the
/// window closes, so a source made from a closed handle captures nothing.
@MainActor
@safe final class ExtForeignToplevelListHandle: ExtForeignToplevelHandleV1Requests {
    let resource: WaylandResourceHandle<ExtForeignToplevelHandleV1Server>
    fileprivate(set) var windowID: UInt64?
    fileprivate var titleSent: String?
    fileprivate var appIdSent: String?
    fileprivate var announced = false

    init(resource: WaylandResourceHandle<ExtForeignToplevelHandleV1Server>, windowID: UInt64) {
        self.resource = resource
        self.windowID = windowID
    }
}
