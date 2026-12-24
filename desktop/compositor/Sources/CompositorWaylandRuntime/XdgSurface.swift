// ConfigurePolicy by the production router.

import RenderModel
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

@MainActor
@safe final class XdgSurface: WlSurfaceRole {
    let shell: XdgShell
    weak var surface: WlSurface?
    private let resource: WaylandResourceHandle<XdgSurfaceServer>
    private let wmBaseResource: WaylandResourceHandle<XdgWmBaseServer>

    private let configureLedger = XdgConfigureLedger()
    var lastConsumedConfigure: XdgConfigureRecord? {
        configureLedger.lastConsumed
    }
    private var pendingWindowGeometry: WlRect?
    private var pendingWindowGeometrySet = false
    private(set) var windowGeometry: WlRect?
    weak var toplevel: XdgToplevel?
    weak var popup: XdgPopup?
    private var roleAssigned = false
    private var mapped = false
    private var needsInitialConfigure = true
    var isMapped: Bool { mapped }
    var hasSentInitialConfigure: Bool {
        !needsInitialConfigure
    }

    init(
        resource: WaylandResourceHandle<XdgSurfaceServer>,
        shell: XdgShell,
        surface: WlSurface,
        wmBaseResource: WaylandResourceHandle<XdgWmBaseServer>
    ) {
        self.resource = resource
        self.shell = shell
        self.surface = surface
        self.wmBaseResource = wmBaseResource
    }

    /// Reserve before the first event of the role-specific configure sequence.
    @discardableResult
    func sendConfigure(initial: Bool, roleState: () -> XdgRoleConfigure) -> XdgConfigureSerial? {
        guard let retention = resource.reserve(.configures) else { return nil }
        let serial = shell.nextSerial()
        guard !configureLedger.contains(serial: serial) else {
            resource.postNoMemory()
            return nil
        }
        let state = roleState()
        configureLedger.append(
            XdgConfigureRecord(
                retention: retention, serial: serial, roleState: state, initial: initial))
        resource.sendConfigure(serial: serial.rawValue)
        return serial
    }

    func configureToplevel(initial: Bool) {
        guard let toplevel else { return }
        let sent = sendConfigure(initial: initial) {
            toplevel.decoration?.sendConfigureIfNeeded()
            let plan =
                shell.delegate?.configure(for: toplevel, initial: initial) ?? XdgToplevelConfigure()
            toplevel.sendConfigure(plan)
            return .toplevel(plan)
        }
        guard let serial = sent else { return }
        shell.delegate?.toplevelConfigureSent(toplevel, serial: serial, initial: initial)
        shell.reconfigureReactivePopups(parent: self)
    }

    func hasConfigure(serial: XdgConfigureSerial) -> Bool {
        configureLedger.contains(serial: serial)
    }

    func validatePositionerParentConfigure(
        _ snapshot: XdgPositionerSnapshot
    ) -> Bool {
        if let serial = snapshot.parentConfigureSerial,
            !hasConfigure(serial: XdgConfigureSerial(rawValue: serial))
        {
            return false
        }
        let width =
            windowGeometry?.width
            ?? Int32(
                clamping: Int(
                    max(0, surface?.committedLogicalWidth.rounded(.up) ?? 0)))
        let height =
            windowGeometry?.height
            ?? Int32(
                clamping: Int(
                    max(0, surface?.committedLogicalHeight.rounded(.up) ?? 0)))
        return mapped
            && snapshot.isValid(
                parentWidth: width, parentHeight: height)
    }

    func roleObjectDestroyed(_ object: AnyObject) {
        if toplevel === object { toplevel = nil }
        if popup === object { popup = nil }
    }

    func postWmError(_ code: XdgWmBaseError, _ message: String) {
        wmBaseResource.postError(code, message: message)
    }

    // MARK: WlSurfaceRole

    func captureCommitState(_ surface: WlSurface) -> SurfaceRoleState {
        defer { pendingWindowGeometrySet = false }
        return .xdgSurface(
            XdgSurfaceCommitState(
                windowGeometryChanged: pendingWindowGeometrySet,
                windowGeometry: pendingWindowGeometry,
                acknowledgement: configureLedger.takePendingAcknowledgement()))
    }

    func validateSurfaceCommit(
        _ surface: WlSurface,
        context: SurfaceRoleCommitContext
    ) -> Bool {
        guard roleAssigned else {
            resource.postError(
                .notConstructed,
                message:
                    "xdg_surface must be given a role before wl_surface.commit")
            return false
        }
        guard context.willHaveBuffer, !mapped else { return true }
        if let popup, !popup.hasValidParent {
            wmBaseResource.postError(
                .invalidPopupParent,
                message:
                    "popup must be adopted by a valid parent before mapping")
            return false
        }
        let state = context.roleState.xdgSurface
        guard state?.acknowledgement ?? configureLedger.applied != nil else {
            resource.postError(
                .unconfiguredBuffer,
                message:
                    "buffer committed before an initial configure was acknowledged")
            return false
        }
        return true
    }

    func roleSurfaceCommit(
        _ surface: WlSurface, isInitial _: Bool, state: SurfaceRoleState
    ) {
        let start = surface.contentStart
        var moved = false
        defer {
            if moved || surface.contentStart != start {
                surface.compositor?.sceneDelegate?.surfaceChildrenMoved(surface)
            }
        }
        if let state = state.xdgSurface {
            if state.windowGeometryChanged {
                windowGeometry = clampedWindowGeometry(
                    state.windowGeometry, surface: surface)
            }
            configureLedger.apply(state.acknowledgement)
        }
        if !surface.hasCurrentBuffer {
            if mapped {
                mapped = false
                shell.dismissPopups(parent: self)
                popup?.mappedChanged()
                if let toplevel {
                    shell.toplevelDidUnmap(toplevel)
                    shell.delegate?.toplevelDidCommit(
                        toplevel,
                        ackedSerial: lastConsumedConfigure?.serial
                            ?? XdgConfigureSerial(rawValue: 0),
                        hasBuffer: false)
                }
                configureLedger.resetForUnmap()
                needsInitialConfigure = true
            }
            if needsInitialConfigure, toplevel != nil {
                configureToplevel(initial: true)
                needsInitialConfigure = false
            } else if needsInitialConfigure, let popup {
                popup.reconfigureUnderNewParent()
                needsInitialConfigure = false
            }
            return
        }
        let consumed = configureLedger.consumeApplied()
        let appears = !mapped
        mapped = true
        if let popup {
            if case .popup(let rect) = consumed?.roleState { moved = popup.show(at: rect) }
            if appears { popup.mappedChanged() }
        }
        if let toplevel, let consumed = lastConsumedConfigure {
            shell.delegate?.toplevelDidCommit(
                toplevel,
                ackedSerial: consumed.serial,
                hasBuffer: true)
        }
    }

    func roleSurfaceDestroyed(_ surface: WlSurface) { self.surface = nil }

    private func clampedWindowGeometry(
        _ geometry: WlRect?, surface: WlSurface
    ) -> WlRect? {
        guard let geometry else { return nil }
        let surfaceWidth = Int32(
            clamping: Int(
                max(1, surface.committedLogicalWidth.rounded(.up))))
        let surfaceHeight = Int32(
            clamping: Int(
                max(1, surface.committedLogicalHeight.rounded(.up))))
        let x = min(max(geometry.x, 0), surfaceWidth - 1)
        let y = min(max(geometry.y, 0), surfaceHeight - 1)
        let width = min(geometry.width, surfaceWidth - x)
        let height = min(geometry.height, surfaceHeight - y)
        return WlRect(
            x: x, y: y,
            width: max(1, width), height: max(1, height))
    }

}

// MARK: xdg_surface requests

extension XdgSurface: XdgSurfaceRequests {
    func destroy(_ request: WaylandRequest<XdgSurfaceServer>) {
        guard toplevel == nil, popup == nil else {
            request.postError(
                .defunctRoleObject,
                message: "destroy the XDG role object before xdg_surface")
            return
        }
        surface?.releaseRole(self)
        request.destroy()
    }

    func getToplevel(
        _ request: WaylandRequest<XdgSurfaceServer>,
        id: WlNewId<XdgToplevelServer>
    ) {
        guard let surface else { return }
        _ = id.create(
            owner: { handle -> XdgToplevel? in
                guard !self.roleAssigned else {
                    self.resource.postError(
                        .alreadyConstructed,
                        message: "xdg_surface already has a role")
                    return nil
                }
                guard surface.identifyXdgSurface(self, as: .xdgToplevel) else {
                    self.postWmError(.role, "wl_surface already has another role")
                    return nil
                }
                self.roleAssigned = true
                return XdgToplevel(
                    resource: handle, shell: self.shell, xdgSurface: self)
            },
            installed: { toplevel in
                self.toplevel = toplevel
                toplevel.installed()
            })
        // The initial configure is sent at the surface's first commit (xdg-shell
        // requires the configure follow the first commit, not the role request).
    }

    func getPopup(
        _ request: WaylandRequest<XdgSurfaceServer>,
        id: WlNewId<XdgPopupServer>,
        parent parentRes: WaylandBorrowedObject<XdgSurfaceServer>?,
        positioner positionerRes: WaylandBorrowedObject<XdgPositionerServer>
    ) {
        guard let surface,
            let positioner = positionerRes.owner(as: XdgPositioner.self)
        else { return }
        guard let snapshot = positioner.snapshot() else {
            wmBaseResource.postError(
                .invalidPositioner,
                message: "positioner is incomplete")
            return
        }
        let parent = parentRes?.owner(as: XdgSurface.self)
        guard parent?.validatePositionerParentConfigure(snapshot) ?? true else {
            wmBaseResource.postError(
                .invalidPositioner,
                message:
                    "positioner is not valid for the mapped parent geometry")
            return
        }
        _ = id.create(
            owner: { handle -> XdgPopup? in
                guard !self.roleAssigned else {
                    self.resource.postError(
                        .alreadyConstructed,
                        message: "xdg_surface already has a role")
                    return nil
                }
                guard surface.identifyXdgSurface(self, as: .xdgPopup) else {
                    self.postWmError(.role, "wl_surface already has another role")
                    return nil
                }
                self.roleAssigned = true
                return XdgPopup(
                    resource: handle,
                    clientID: id.clientID,
                    shell: self.shell,
                    xdgSurface: self,
                    parent: parent)
            },
            installed: { popup in
                self.popup = popup
                popup.installed()
                self.sendConfigure(initial: true) {
                    .popup(popup.configure(positioner: snapshot))
                }
                self.needsInitialConfigure = false
            })
    }

    func setWindowGeometry(
        _ request: WaylandRequest<XdgSurfaceServer>, x: Int32, y: Int32, width: Int32, height: Int32
    ) {
        guard width > 0, height > 0 else {
            request.postError(
                .invalidSize,
                message: "window geometry must have positive dimensions")
            return
        }
        pendingWindowGeometry = WlRect(
            x: x, y: y, width: width, height: height)
        pendingWindowGeometrySet = true
    }

    func ackConfigure(_ request: WaylandRequest<XdgSurfaceServer>, serial: UInt32) {
        do {
            try configureLedger.acknowledge(
                serial: XdgConfigureSerial(rawValue: serial))
        } catch {
            request.postError(
                .invalidSerial,
                message:
                    "configure serial was not outstanding on this xdg_surface")
            return
        }
    }
}

/// The xdg_surface state one content update carries.
struct XdgSurfaceCommitState {
    let windowGeometryChanged: Bool
    let windowGeometry: WlRect?
    /// The configure acknowledged since the previous commit.
    let acknowledgement: XdgConfigureRecord?
}

extension SurfaceRoleState {
    fileprivate var xdgSurface: XdgSurfaceCommitState? {
        if case .xdgSurface(let state) = self { return state }
        return nil
    }

    /// The configure an xdg_surface update acknowledges, if it acknowledges
    /// one.
    var acknowledgedConfigureSerial: UInt32? {
        xdgSurface?.acknowledgement?.serial.rawValue
    }
}

// MARK: - xdg_toplevel

/// A toplevel window role. Owns its protocol identity; the window model + configure
/// policy live behind the XdgShellDelegate. A request mutates no window state here:
/// it is decoded and handed to the delegate, then a re-plan configure is sent for
/// state-changing requests.
