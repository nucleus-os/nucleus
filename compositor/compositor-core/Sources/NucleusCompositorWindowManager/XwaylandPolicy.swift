package import NucleusCompositorServer

/// Decisions and snapshots available to the X11 window manager.
@MainActor
package protocol XwaylandPolicy: AnyObject {
    func xwaylandApplyMetadata(windowID: UInt64, metadata: XwaylandWindowMetadata)
    func xwaylandNetStateSnapshot(windowID: UInt64) -> XwaylandNetState
    func xwaylandHandleStateRequest(_ request: XwaylandStateRequest) -> XwaylandStatePlan
    func xwaylandFocusPlan(windowID: UInt64) -> XwaylandFocusPlan
    func xwaylandClearFocusPlan() -> XwaylandFocusPlan
    func xwaylandClosePlan(windowID: UInt64) -> XwaylandClosePlan
    func xwaylandClientXIDs() -> [UInt32]
    func activeXwaylandXID() -> UInt64
    func xwaylandSetTitle(windowID: UInt64, title: String)
    func xwaylandSetClass(windowID: UInt64, windowClass: String, instance: String)
}

extension WindowManager: XwaylandPolicy {}
