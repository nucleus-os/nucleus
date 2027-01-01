@unsafe import Glibc
@unsafe import CompositorXcbC

struct XSetup: Sendable {
    let rootWindow: UInt32
    let rootVisual: UInt32
    let wmWindow: UInt32
    let atoms: AtomTable
    let fixes: UInt8?
    /// The ids of the windows that stand for Wayland clients.
    let clipboard, drag, dragCover: UInt32
}

package struct XCursor: Sendable {
    package let width, height, hotX, hotY: UInt16
    /// Premultiplied ARGB8888, rows packed.
    package let pixels: [UInt8]

    static func read(_ conn: OpaquePointer) -> Self? {
        let cookie = unsafe xcb_xfixes_get_cursor_image_and_name(conn)
        guard let reply = unsafe xcb_xfixes_get_cursor_image_and_name_reply(conn, cookie, nil)
        else { return nil }
        defer { unsafe free(reply) }
        let info = unsafe reply.pointee
        guard info.width > 0, info.height > 0 else { return nil }
        let count = Int(info.width) * Int(info.height)
        guard
            let image = unsafe xcb_xfixes_get_cursor_image_and_name_cursor_image(reply),
            unsafe Int(xcb_xfixes_get_cursor_image_and_name_cursor_image_length(reply)) == count
        else { return nil }
        let pixels = unsafe [UInt8](UnsafeRawBufferPointer(start: image, count: count * 4))
        return Self(
            width: info.width, height: info.height, hotX: info.xhot, hotY: info.yhot,
            pixels: pixels)
    }
}

/// Confined to the X channel's worker from handshake to disconnect.
@safe final class XSession {
    let conn: OpaquePointer
    let rootWindow: UInt32
    let rootVisual: UInt32
    var wmWindow: UInt32 = 0
    let atoms: AtomTable
    let xsettings: XSettingsManager
    var fixes: UInt8?
    private var clipboard: UInt32 = 0
    private var drag: UInt32 = 0
    private var dragCover: UInt32 = 0
    var setup: XSetup {
        XSetup(
            rootWindow: rootWindow, rootVisual: rootVisual, wmWindow: wmWindow,
            atoms: atoms, fixes: fixes, clipboard: clipboard, drag: drag, dragCover: dragCover)
    }

    init?(_ wmFd: Int32) {
        guard let c = unsafe xcb_connect_to_fd(wmFd, nil) else {
            close(wmFd)
            return nil
        }
        if unsafe xcb_connection_has_error(c) != 0 {
            unsafe xcb_disconnect(c)
            return nil
        }
        guard let setup = unsafe xcb_get_setup(c) else {
            unsafe xcb_disconnect(c)
            return nil
        }
        let iter = unsafe xcb_setup_roots_iterator(setup)
        guard unsafe iter.rem != 0,
            let screenPtr = unsafe iter.data
        else {
            unsafe xcb_disconnect(c)
            return nil
        }
        let screen = unsafe screenPtr.pointee
        let interned = unsafe internAllAtoms(c)

        unsafe self.conn = c
        self.rootWindow = screen.root
        self.rootVisual = screen.root_visual
        self.atoms = interned
        self.xsettings = unsafe XSettingsManager(
            conn: c, root: screen.root, rootVisual: screen.root_visual, atoms: interned)

        selectRootEvents()
        createWmWindow()
        advertiseEwmh()
        enableCompositeRedirect()
        initXfixes()
        if fixes != nil {
            clipboard = unsafe xcb_generate_id(c)
            drag = unsafe xcb_generate_id(c)
            dragCover = unsafe xcb_generate_id(c)
        }
        guard unsafe xcb_flush(c) > 0 else { return nil }
    }

    deinit { unsafe xcb_disconnect(conn) }

    private func selectRootEvents() {
        var mask: [UInt32] = [
            XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY.rawValue
                | XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT.rawValue
                | XCB_EVENT_MASK_PROPERTY_CHANGE.rawValue
        ]
        _ = unsafe xcb_change_window_attributes(
            conn, rootWindow, XCB_CW_EVENT_MASK.rawValue, &mask)
    }

    private func createWmWindow() {
        let wid = unsafe xcb_generate_id(conn)
        _ = unsafe xcb_create_window(
            conn, 0 /* XCB_COPY_FROM_PARENT */, wid, rootWindow,
            0, 0, 10, 10, 0,
            UInt16(XCB_WINDOW_CLASS_INPUT_OUTPUT.rawValue), rootVisual, 0, nil)
        wmWindow = wid
        changeProperty8(
            window: wid, property: atoms[._NET_WM_NAME], type: atoms[.UTF8_STRING],
            bytes: Array("Bitmeadow".utf8))
    }

    private func enableCompositeRedirect() {
        _ = unsafe xcb_composite_redirect_subwindows(
            conn, rootWindow, UInt8(XCB_COMPOSITE_REDIRECT_MANUAL.rawValue))
    }

    private func advertiseEwmh() {
        let check: [UInt32] = [wmWindow]
        check.withUnsafeBytes { raw in
            _ = unsafe xcb_change_property(
                conn, UInt8(XCB_PROP_MODE_REPLACE.rawValue), rootWindow,
                atoms[._NET_SUPPORTING_WM_CHECK], xcb_atom_t(XCB_ATOM_WINDOW.rawValue), 32, 1,
                raw.baseAddress)
            _ = unsafe xcb_change_property(
                conn, UInt8(XCB_PROP_MODE_REPLACE.rawValue), wmWindow,
                atoms[._NET_SUPPORTING_WM_CHECK], xcb_atom_t(XCB_ATOM_WINDOW.rawValue), 32, 1,
                raw.baseAddress)
        }
        changeProperty8(
            window: wmWindow, property: atoms[._NET_WM_NAME], type: atoms[.UTF8_STRING],
            bytes: Array("Bitmeadow".utf8))

        let supported: [xcb_atom_t] = [
            atoms[._NET_ACTIVE_WINDOW], atoms[._NET_SUPPORTING_WM_CHECK],
            atoms[._NET_NUMBER_OF_DESKTOPS], atoms[._NET_CURRENT_DESKTOP],
            atoms[._NET_DESKTOP_GEOMETRY], atoms[._NET_DESKTOP_VIEWPORT],
            atoms[._NET_WORKAREA], atoms[._NET_WM_NAME], atoms[._NET_WM_STATE],
            atoms[._NET_WM_STATE_FOCUSED], atoms[._NET_WM_STATE_FULLSCREEN],
            atoms[._NET_WM_STATE_MAXIMIZED_VERT], atoms[._NET_WM_STATE_MAXIMIZED_HORZ],
            atoms[._NET_WM_STATE_HIDDEN], atoms[._NET_WM_WINDOW_TYPE],
            atoms[._NET_CLIENT_LIST], atoms[._NET_CLIENT_LIST_STACKING],
            atoms[._NET_WM_MOVERESIZE], atoms[._NET_WM_SYNC_REQUEST],
        ]
        supported.withUnsafeBytes { raw in
            _ = unsafe xcb_change_property(
                conn, UInt8(XCB_PROP_MODE_REPLACE.rawValue), rootWindow,
                atoms[._NET_SUPPORTED], atoms[.ATOM], 32, UInt32(supported.count), raw.baseAddress)
        }
    }

    private func initXfixes() {
        let verCookie = unsafe xcb_xfixes_query_version(conn, 4, 0)
        guard
            let verReply = unsafe xcb_xfixes_query_version_reply(
                conn, verCookie, nil)
        else {
            return
        }
        unsafe free(verReply)
        var present: UInt8 = 0
        let base = unsafe bitmeadow_xcb_xfixes_event_base(conn, &present)
        guard present != 0 else {
            return
        }
        fixes = base
        _ = unsafe xcb_xfixes_select_cursor_input(
            conn, rootWindow, UInt32(XCB_XFIXES_CURSOR_NOTIFY_MASK_DISPLAY_CURSOR.rawValue))
    }

    private func changeProperty8(
        window: xcb_window_t, property: xcb_atom_t, type: xcb_atom_t, bytes: [UInt8]
    ) {
        bytes.withUnsafeBytes { raw in
            _ = unsafe xcb_change_property(
                conn, UInt8(XCB_PROP_MODE_REPLACE.rawValue), window, property, type, 8,
                UInt32(bytes.count), raw.baseAddress)
        }
    }

}
