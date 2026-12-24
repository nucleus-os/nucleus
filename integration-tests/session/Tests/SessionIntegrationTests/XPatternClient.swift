@unsafe import CompositorXcbC
import Foundation
import SessionTestSupport
import Testing

/// Where an X window's content is on the X server's screen, in X pixels.
struct XPlace: Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int
}

/// An X client whose windows the X server itself paints, each with a small
/// pattern repeated from the window's corner. It draws nothing of its own, so
/// what a window shows depends only on its size and place.
@MainActor
@safe final class XPatternClient {
    /// Two muted colors a pattern alternates between.
    struct Pattern {
        var first: TestColor
        var second: TestColor
        /// The pattern repeats every two cells of this many pixels.
        var cell = 1

        func color(x: Int, y: Int) -> TestColor {
            (x / cell + y / cell).isMultiple(of: 2) ? first : second
        }

        static let window = Pattern(
            first: TestColor(red: 0x30, green: 0x50, blue: 0x70),
            second: TestColor(red: 0x70, green: 0x60, blue: 0x30))
        static let popup = Pattern(
            first: TestColor(red: 0x28, green: 0x60, blue: 0x40),
            second: TestColor(red: 0x60, green: 0x28, blue: 0x58))
    }

    private let connection: OpaquePointer
    private let screen: xcb_screen_t

    init(_ session: TestSession) async throws {
        // Resolve the display from a client of this session, never the
        // developer's own.
        let query = try session.launch("/usr/bin/printenv", arguments: ["DISPLAY"])
        let deadline = Date().addingTimeInterval(5)
        while query.log.isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let display = query.log.trimmingCharacters(in: .whitespacesAndNewlines)
        try #require(display.first == ":", "no X display: \(query.report)")
        // The connection waits for the X server it starts, which the desktop
        // brings up in processes of its own.
        unsafe connection = xcb_connect(display, nil)
        try #require(unsafe xcb_connection_has_error(connection) == 0, "no X server at \(display)")
        unsafe screen = xcb_setup_roots_iterator(xcb_get_setup(connection)).data.pointee
    }

    isolated deinit { unsafe xcb_disconnect(connection) }

    /// Open a window whose content is at `place`. An `overrideRedirect` one
    /// is placed by the client, as a menu is.
    func open(
        _ title: String, at place: XPlace, pattern: Pattern, overrideRedirect: Bool = false
    ) throws -> xcb_window_t {
        let side = 2 * pattern.cell
        var pixels: [UInt32] = []
        for y in 0..<side {
            for x in 0..<side {
                let color = pattern.color(x: x, y: y)
                pixels.append(
                    0xFF00_0000 | UInt32(color.red) << 16 | UInt32(color.green) << 8
                        | UInt32(color.blue))
            }
        }
        let tile = unsafe xcb_generate_id(connection)
        let context = unsafe xcb_generate_id(connection)
        let window = unsafe xcb_generate_id(connection)
        unsafe xcb_create_pixmap(
            connection, screen.root_depth, tile, screen.root, UInt16(side), UInt16(side))
        unsafe xcb_create_gc(connection, context, tile, 0, nil)
        pixels.withUnsafeBytes { bytes in
            _ = unsafe xcb_put_image(
                connection, UInt8(XCB_IMAGE_FORMAT_Z_PIXMAP.rawValue), tile, context,
                UInt16(side), UInt16(side), 0, 0, 0, screen.root_depth, UInt32(bytes.count),
                bytes.bindMemory(to: UInt8.self).baseAddress)
        }
        let values: [UInt32] = [tile, overrideRedirect ? 1 : 0]
        unsafe xcb_create_window(
            connection, UInt8(XCB_COPY_FROM_PARENT), window, screen.root, Int16(place.x),
            Int16(place.y), UInt16(place.width), UInt16(place.height), 0,
            UInt16(XCB_WINDOW_CLASS_INPUT_OUTPUT.rawValue), screen.root_visual,
            XCB_CW_BACK_PIXMAP.rawValue | XCB_CW_OVERRIDE_REDIRECT.rawValue, values)
        unsafe xcb_change_property(
            connection, UInt8(XCB_PROP_MODE_REPLACE.rawValue), window, XCB_ATOM_WM_NAME.rawValue,
            XCB_ATOM_STRING.rawValue, 8, UInt32(title.utf8.count), title)
        unsafe xcb_map_window(connection, window)
        try flush()
        return window
    }

    func move(_ window: xcb_window_t, x: Int, y: Int) throws {
        let values = [UInt32(bitPattern: Int32(x)), UInt32(bitPattern: Int32(y))]
        unsafe xcb_configure_window(
            connection, window,
            UInt16(XCB_CONFIG_WINDOW_X.rawValue | XCB_CONFIG_WINDOW_Y.rawValue), values)
        try flush()
    }

    func close(_ window: xcb_window_t) throws {
        unsafe xcb_destroy_window(connection, window)
        try flush()
    }

    /// Where the X server has `window`.
    func place(of window: xcb_window_t) throws -> XPlace {
        let geometry = unsafe xcb_get_geometry_reply(
            connection, xcb_get_geometry(connection, window), nil)
        defer { unsafe free(geometry) }
        let reply = try #require(unsafe geometry?.pointee, "the X server has no such window")
        return XPlace(
            x: Int(reply.x), y: Int(reply.y), width: Int(reply.width), height: Int(reply.height))
    }

    /// Where the X server has the pointer.
    func pointer() throws -> (x: Int, y: Int) {
        let answer = unsafe xcb_query_pointer_reply(
            connection, xcb_query_pointer(connection, screen.root), nil)
        defer { unsafe free(answer) }
        let reply = try #require(unsafe answer?.pointee)
        return (Int(reply.root_x), Int(reply.root_y))
    }

    /// The `Xft.dpi` clients read from the root window.
    func fontDPI() throws -> Int? {
        let answer = unsafe xcb_get_property_reply(
            connection,
            xcb_get_property(
                connection, 0, screen.root, XCB_ATOM_RESOURCE_MANAGER.rawValue,
                XCB_ATOM_STRING.rawValue, 0, 4096), nil)
        defer { unsafe free(answer) }
        guard let answer = unsafe answer, let bytes = unsafe xcb_get_property_value(answer)
        else { return nil }
        let text = unsafe String(
            decoding: UnsafeRawBufferPointer(
                start: bytes, count: Int(xcb_get_property_value_length(answer))), as: UTF8.self)
        let line = text.split(separator: "\n").first { $0.hasPrefix("Xft.dpi:") }
        return line.flatMap { Int($0.dropFirst(8).trimmingCharacters(in: .whitespaces)) }
    }

    private func flush() throws {
        unsafe xcb_flush(connection)
        try #require(unsafe xcb_connection_has_error(connection) == 0, "the X server left")
    }
}
