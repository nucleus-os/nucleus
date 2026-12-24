package import CompositorServer
package import CompositorWindowManager

/// The X11 peer addresses managed windows by identity and never owns scene nodes.
@MainActor
package protocol XwaylandWindowDriver: AnyObject {
    var policy: any XwaylandPolicy { get }
    /// X pixels in one point of the desktop. Every rectangle that crosses here
    /// is in X pixels.
    var pixelsPerPoint: Double { get }
    func desktopBounds() -> (x: Double, y: Double, w: Double, h: Double)
    func desktopWorkarea() -> (x: Double, y: Double, w: Double, h: Double)
    /// Whether an X client decides the cursor that shows now.
    var pointerIsOverX11Window: Bool { get }
    /// Whether a mouse button is held that was pressed on an X window.
    var pressIsOnX11Window: Bool { get }
    func updateCursor(_ cursor: XCursor)
    func createWindow(
        ticket: SurfaceTicket, x11WindowID: UInt64, overrideRedirect: Bool,
        x: Int32, y: Int32, w: UInt32, h: UInt32
    ) -> UInt64
    /// An X client moved or sized a window it places itself, as with a menu.
    func applyGeometry(windowID: UInt64, x: Int32, y: Int32, w: UInt32, h: UInt32)
    /// Place a window about to map: near where its client put it if
    /// `positioned`, by that gravity, else where the desktop opens windows.
    func placeForFirstMap(windowID: UInt64, positioned: WindowGravity?)
    /// Size a window that just mapped.
    func sizeForFirstMap(windowID: UInt64, hints: SizeHints)
    func setMapped(windowID: UInt64, mapped: Bool)
    func destroy(windowID: UInt64)
    /// Configure a window for `request`, or for the fullscreen and maximized
    /// state asked of it. Returns whether that changed anything.
    @discardableResult
    func applyStateConfigure(windowID: UInt64, request: ConfigureRequest?) -> Bool
    /// Follow the pointer with a window its client has pressed, moving it, or
    /// sizing it by `edges` when there are any.
    func beginMoveResize(windowID: UInt64, edges: ResizeEdges)
    func activateWindow(windowID: UInt64)
    func raiseWindow(windowID: UInt64)
}
