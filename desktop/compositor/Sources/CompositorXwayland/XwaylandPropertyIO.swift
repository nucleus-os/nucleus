// Connection-bound ICCCM/EWMH property mechanics — the writeback/refresh half.
// The pure reply→state parsing lives in
// XwaylandProperties.swift; this file owns the XCB I/O that subscribes to,
// fetches, and publishes the tracked window properties over a live connection.
// The Swift XWM drives these operations on its owned XCB connection.

@unsafe import Glibc
@unsafe import CompositorXcbC

/// ICCCM WM_STATE values (§4.1.3.1).
enum WmStateValue: UInt32 {
    case withdrawn = 0
    case normal = 1
    case iconic = 3
}

/// Every property the XWM caches on an XwaylandSurface. Single source of truth for
/// both the tracked-atom membership check and the batched initial fetch.
let trackedPropertyAtoms: [AtomId] = [
    .WM_NAME, ._NET_WM_NAME, .WM_CLASS, .WM_NORMAL_HINTS, .WM_HINTS,
    .WM_TRANSIENT_FOR, .WM_PROTOCOLS, ._NET_WM_PID, ._NET_STARTUP_ID,
    ._MOTIF_WM_HINTS, ._NET_WM_WINDOW_TYPE, ._NET_WM_STATE,
    ._NET_WM_USER_TIME, ._NET_WM_SYNC_REQUEST_COUNTER,
]

/// X11 properties consumed by the compositor are bounded protocol metadata, not
/// bulk-transfer channels. Request the complete value up to this limit and
/// reject larger values instead of parsing a silent prefix.
private let maximumTrackedPropertyBytes: UInt32 = 64 * 1_024
private let maximumTrackedPropertyWords =
    maximumTrackedPropertyBytes / UInt32(MemoryLayout<UInt32>.size)

@unsafe private func completePropertyReply(
    _ reply: UnsafePointer<xcb_get_property_reply_t>
) -> Bool {
    unsafe reply.pointee.bytes_after == 0
}

/// Subscribe to PropertyNotify on a freshly-created X11 window.
@unsafe func subscribeWindow(_ conn: OpaquePointer, _ window: xcb_window_t) {
    var mask: [UInt32] = [XCB_EVENT_MASK_PROPERTY_CHANGE.rawValue]
    _ = unsafe xcb_change_window_attributes(conn, window, XCB_CW_EVENT_MASK.rawValue, &mask)
}

/// The worker transfers sole ownership of each complete allocation. The
/// actor borrows it only while applying one coherent property batch.
@safe final class XProperty: @unchecked Sendable {
    private let atom: UInt32
    private let raw: UnsafeMutablePointer<xcb_get_property_reply_t>

    private init(_ atom: UInt32, _ raw: UnsafeMutablePointer<xcb_get_property_reply_t>) {
        self.atom = atom
        unsafe self.raw = raw
    }

    deinit { unsafe free(raw) }

    @MainActor func apply(_ atoms: AtomTable, to surface: XwaylandSurface) {
        unsafe readSurfaceProperty(atoms, surface, atom, UnsafePointer(raw))
    }

    static func fetch(_ conn: OpaquePointer, _ window: UInt32, atoms: [UInt32]) -> [XProperty] {
        let cookies = atoms.map {
            unsafe xcb_get_property(
                conn, 0, window, $0,
                xcb_atom_t(XCB_ATOM_ANY.rawValue), 0, maximumTrackedPropertyWords)
        }
        _ = unsafe xcb_flush(conn)
        var values: [XProperty] = []
        for (atom, cookie) in zip(atoms, cookies) {
            guard let reply = unsafe xcb_get_property_reply(conn, cookie, nil) else { continue }
            guard unsafe completePropertyReply(UnsafePointer(reply)) else {
                unsafe free(reply)
                continue
            }
            unsafe values.append(XProperty(atom, reply))
        }
        return values
    }
}

func isTrackedAtom(_ atoms: AtomTable, _ atom: xcb_atom_t) -> Bool {
    for id in trackedPropertyAtoms where atoms[id] == atom { return true }
    return false
}

/// ICCCM WM_STATE writeback. Called on map, unmap/withdraw, or minimize.
@MainActor func setWmState(
    _ io: XIO, _ atoms: AtomTable, _ surface: XwaylandSurface, _ state: WmStateValue
) {
    unsafe io.write { [window = surface.windowID] conn in
        var data: [UInt32] = [state.rawValue, 0 /* XCB_NONE */]
        _ = unsafe xcb_change_property(
            conn, UInt8(XCB_PROP_MODE_REPLACE.rawValue), window,
            atoms[.WM_STATE], atoms[.WM_STATE], 32, 2, &data)
    }
}

/// Write an ATOM-list property (format 32, type ATOM). Empty list clears it.
@unsafe func writeAtomListProperty(
    _ conn: OpaquePointer, _ atoms: AtomTable, _ window: xcb_window_t,
    _ property: xcb_atom_t, _ values: [xcb_atom_t]
) {
    values.withUnsafeBytes { raw in
        _ = unsafe xcb_change_property(
            conn, UInt8(XCB_PROP_MODE_REPLACE.rawValue), window, property,
            atoms[.ATOM], 32, UInt32(values.count),
            values.isEmpty ? nil : raw.baseAddress)
    }
}
