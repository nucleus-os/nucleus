// XwaylandSurface — the X11 window-state record.
//
// Caches X11-side window state (geometry, class, WM_* hints, _NET_WM_* props,
// WM_PROTOCOLS bitset). Pure device/protocol state with no upward edges; the
// router xwayland driver pairs it with the Swift window model by surface object
// id. A reference type: it has identity (keyed by `windowID` in the XWM's window
// map) and the property parsers mutate it in place. ARC reclaims its owned
// strings + atom lists — no manual free.
//
// There is no XWM back-reference (a convenience for issuing XCB calls); the
// parsers take the connection + atoms explicitly.

import CompositorXcbC

/// ICCCM/EWMH WM_PROTOCOLS bits the compositor cares about. Parsed from the
/// WM_PROTOCOLS property. The bit order (delete_window=0 … sync_request=3) that
/// `protocolMask` depends on.
struct WmProtocols: Equatable {
    var deleteWindow = false
    var takeFocus = false
    var ping = false
    var syncRequest = false
}

/// The point of a window and of its frame that lie together where the client
/// put its window (`win_gravity`).
package enum WindowGravity: UInt32 {
    case northWest = 1
    case north, northEast, west, center, east, southWest, south, southEast
    /// The content lies where the client put it, whatever its frame.
    case `static`

    /// How far the frame's corner is from where the client put its window's,
    /// with chrome of these insets around the content.
    package func frameOffset(
        top: Double, left: Double, bottom: Double, right: Double
    ) -> (x: Double, y: Double) {
        guard self != .static else { return (-left, -top) }
        let place = Double((rawValue - 1) % 3) / 2
        let row = Double((rawValue - 1) / 3) / 2
        return (-(left + right) * place, -(top + bottom) * row)
    }
}

/// WM_NORMAL_HINTS size constraints + resize steps (ICCCM §4.1.2.3). Zero = unset.
package struct SizeHints: Equatable {
    /// The user chose the window's position (`USPosition`), as with a
    /// `-geometry` argument: the desktop leaves it where it asked to be, by
    /// this gravity.
    var userPosition: WindowGravity?
    /// The user chose the window's size (`USSize`), as with a `-geometry`
    /// argument: the desktop leaves it the size it asked to be.
    package var userSize = false
    var minWidth: UInt16 = 0
    var minHeight: UInt16 = 0
    var maxWidth: UInt16 = 0
    var maxHeight: UInt16 = 0
    var baseWidth: UInt16 = 0
    var baseHeight: UInt16 = 0
    var incWidth: UInt16 = 0
    var incHeight: UInt16 = 0

    /// The largest size within `width` by `height` the window draws at: a
    /// whole number of its resize steps past its base size, which is its
    /// minimum when it names no base, and never under its minimum, which is
    /// its base when it names no minimum.
    package func largestSize(within width: Int, _ height: Int) -> (width: Int, height: Int) {
        func fit(_ limit: Int, min: UInt16, base: UInt16, step: UInt16) -> Int {
            let floor = Int(min != 0 ? min : base)
            let origin = Int(base != 0 ? base : min)
            guard limit > floor else { return Swift.max(1, floor) }
            guard step > 1, limit > origin else { return limit }
            return Swift.max(floor, origin + (limit - origin) / Int(step) * Int(step))
        }
        return (
            fit(width, min: minWidth, base: baseWidth, step: incWidth),
            fit(height, min: minHeight, base: baseHeight, step: incHeight)
        )
    }

    /// The size the window draws at nearest to `width` by `height`, within
    /// the smallest and largest it takes.
    package func nearestSize(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
        func limit(_ size: Int, step: UInt16, max: UInt16) -> Int {
            let halfway = size + Int(step) / 2
            return max == 0 ? halfway : Swift.min(halfway, Int(max))
        }
        return largestSize(
            within: limit(width, step: incWidth, max: maxWidth),
            limit(height, step: incHeight, max: maxHeight))
    }
}

/// ICCCM WM_HINTS — we surface only `input` (willing to receive SetInputFocus;
/// defaults true per ICCCM §4.1.7) and `urgent`.
struct WmHints: Equatable {
    var input = true
    var urgent = false
}

final class XwaylandSurface {
    /// X11 window id. Primary key in the XWM window map.
    let windowID: xcb_window_t
    /// Pairing serial (xwayland_shell_v1.set_serial). Nil until learned.
    var serial: UInt64?
    /// Router model window id, set once this X window is paired with its router
    /// wl_surface (Xwayland is a router client). 0 until paired.
    var routerWindowID: UInt64 = 0

    // ── X11-side geometry (client-requested). Compositor-authoritative position
    //    lives on the paired Window once paired.
    var x: Int16 = 0
    var y: Int16 = 0
    var width: UInt16 = 0
    var height: UInt16 = 0
    let overrideRedirect: Bool
    /// Raw X11 MapNotify/UnmapNotify state for ICCCM/EWMH bookkeeping;
    /// compositor visibility is owned by the paired Window.
    var x11Mapped = false

    // ── Property cache. Populated lazily on PropertyNotify / before map.
    /// `_NET_WM_NAME`, the UTF-8 title, while the window has one.
    var netName: String?
    /// `WM_NAME`, the ICCCM title, while the window has one.
    var name: String?
    /// The window's title: its UTF-8 name, or its ICCCM name while it has
    /// no UTF-8 one. A client that removes one keeps the other.
    var title: String? { netName ?? name }
    var className: String?
    var instance: String?
    var startupID: String?
    var pid: UInt32?
    var transientFor: xcb_window_t?
    var protocols = WmProtocols()
    var hints = WmHints()
    var sizeHints = SizeHints()
    var windowTypes: [xcb_atom_t] = []
    var states: [xcb_atom_t] = []
    var userTime: UInt32 = 0
    /// Client requested no decorations via _MOTIF_WM_HINTS. Advisory.
    var decorationsOff = false

    // ── _NET_WM_SYNC_REQUEST protocol state.
    /// Counter XID from _NET_WM_SYNC_REQUEST_COUNTER (an `xcb_sync_counter_t`,
    /// itself a uint32 XID). 0 = client doesn't use the sync protocol.
    var syncCounter: UInt32 = 0
    /// Next value handed to the client in a _NET_WM_SYNC_REQUEST; must always grow.
    var pendingSyncValue: Int64 = 0

    init(windowID: xcb_window_t, overrideRedirect: Bool) {
        self.windowID = windowID
        self.overrideRedirect = overrideRedirect
    }
}
