@unsafe import Glibc
@unsafe import CompositorXcbC

/// All allocation and XCB reply lifetimes stay on the connection worker.
struct XSelectionPiece: Sendable {
    let bytes: [UInt8]
    let after: UInt32
    let type: UInt32

    static func read(
        _ conn: OpaquePointer, window: UInt32, property: UInt32,
        offset: UInt32, words: UInt32
    ) -> Self? {
        let cookie = unsafe xcb_get_property(
            conn, 0, window, property,
            xcb_atom_t(XCB_ATOM_ANY.rawValue), offset, words)
        guard let reply = unsafe xcb_get_property_reply(conn, cookie, nil) else { return nil }
        defer { unsafe free(reply) }
        let count = Int(unsafe xcb_get_property_value_length(reply))
        guard (0...XwaylandClipboard.pieceBytes).contains(count) else { return nil }
        let bytes = unsafe Array(
            UnsafeRawBufferPointer(
                start: xcb_get_property_value(reply), count: count))
        return unsafe Self(bytes: bytes, after: reply.pointee.bytes_after, type: reply.pointee.type)
    }
}

enum XSelectionAtoms {
    static func targets(_ conn: OpaquePointer, window: UInt32, atoms: AtomTable)
        -> [(String, UInt32)]
    {
        let cookie = unsafe xcb_get_property(
            conn, 1, window, atoms[._NUCLEUS_SELECTION],
            xcb_atom_t(XCB_ATOM_ANY.rawValue), 0, 1024)
        guard let reply = unsafe xcb_get_property_reply(conn, cookie, nil) else { return [] }
        defer { unsafe free(reply) }
        guard unsafe reply.pointee.type == atoms[.ATOM], unsafe reply.pointee.format == 32,
            unsafe reply.pointee.bytes_after == 0, let value = unsafe xcb_get_property_value(reply)
        else { return [] }
        let count = Int(unsafe xcb_get_property_value_length(reply)) / 4
        guard (0...1024).contains(count) else { return [] }
        let listed = unsafe UnsafeRawBufferPointer(start: value, count: count * 4)
        var result: [(String, UInt32)] = []
        for index in 0..<min(count, XwaylandClipboard.maximumTargets) {
            let target = unsafe listed.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
            if let name = unsafe name(conn, of: target) { result.append((name, target)) }
        }
        return result
    }

    static func atom(_ conn: OpaquePointer, named name: String) -> xcb_atom_t? {
        let length = name.utf8.count
        guard length > 0, length <= XwaylandClipboard.maximumNameBytes else { return nil }
        let cookie = name.withCString {
            unsafe xcb_intern_atom(conn, 0 /* create */, UInt16(length), $0)
        }
        guard let reply = unsafe xcb_intern_atom_reply(conn, cookie, nil) else { return nil }
        defer { unsafe free(reply) }
        let atom = unsafe reply.pointee.atom
        guard atom != 0 else { return nil }
        return atom
    }

    static func name(_ conn: OpaquePointer, of atom: xcb_atom_t) -> String? {
        guard atom != 0 else { return nil }
        let cookie = unsafe xcb_get_atom_name(conn, atom)
        guard let reply = unsafe xcb_get_atom_name_reply(conn, cookie, nil) else { return nil }
        defer { unsafe free(reply) }
        let length = Int(unsafe xcb_get_atom_name_name_length(reply))
        guard length > 0, length <= XwaylandClipboard.maximumNameBytes,
            let characters = unsafe xcb_get_atom_name_name(reply)
        else { return nil }
        let name = unsafe String(
            decoding: UnsafeRawBufferPointer(start: characters, count: length), as: UTF8.self)
        return name
    }
}
