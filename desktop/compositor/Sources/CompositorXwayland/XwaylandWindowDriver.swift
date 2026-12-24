package import CompositorWindowManager

/// The X11 peer addresses managed windows by identity and never owns scene nodes.
@MainActor
package protocol XwaylandWindowDriver: AnyObject {
    var policy: any XwaylandPolicy { get }
    func shellFractionalScale() -> Double
    func desktopBounds() -> (x: Double, y: Double, w: Double, h: Double)
    func desktopWorkarea() -> (x: Double, y: Double, w: Double, h: Double)
    /// Whether an X client decides the cursor that shows now.
    var pointerIsOverX11Window: Bool { get }
    func updateCursor(_ cursor: XCursor)
    func createWindow(
        ticket: SurfaceTicket, x11WindowID: UInt64, overrideRedirect: Bool,
        x: Int32, y: Int32, w: UInt32, h: UInt32
    ) -> UInt64
    func applyGeometry(windowID: UInt64, x: Int32, y: Int32, w: UInt32, h: UInt32)
    func placeForFirstMap(windowID: UInt64)
    func fitToWorkArea(windowID: UInt64, hints: SizeHints)
    func setMapped(windowID: UInt64, mapped: Bool)
    func destroy(windowID: UInt64)
    func applyStateConfigure(windowID: UInt64)
    func activateWindow(windowID: UInt64)
    func raiseWindow(windowID: UInt64)
}
