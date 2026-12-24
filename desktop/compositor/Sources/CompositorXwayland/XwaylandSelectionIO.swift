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
        guard (0...XwaylandSelectionTransfers.pieceBytes).contains(count) else { return nil }
        let bytes = unsafe Array(
            UnsafeRawBufferPointer(
                start: xcb_get_property_value(reply), count: count))
        return unsafe Self(bytes: bytes, after: reply.pointee.bytes_after, type: reply.pointee.type)
    }
}

enum XSelectionAtoms {
    /// The targets `property` of `window` lists, deleting it if it was written
    /// for this connection.
    static func targets(
        _ conn: OpaquePointer, window: UInt32, property: UInt32, deletes: Bool, atoms: AtomTable
    ) -> [(String, UInt32)] {
        unsafe named(
            conn, list(conn, window: window, property: property, deletes: deletes, atoms: atoms))
    }

    /// `targets`, each with its name.
    static func named(_ conn: OpaquePointer, _ targets: [UInt32]) -> [(String, UInt32)] {
        targets.prefix(XwaylandSelectionTransfers.maximumTargets).compactMap { target in
            unsafe name(conn, of: target).map { ($0, target) }
        }
    }

    /// The atoms `property` of `window` holds.
    static func list(
        _ conn: OpaquePointer, window: UInt32, property: UInt32, deletes: Bool, atoms: AtomTable
    ) -> [UInt32] {
        let cookie = unsafe xcb_get_property(
            conn, deletes ? 1 : 0, window, property,
            xcb_atom_t(XCB_ATOM_ANY.rawValue), 0, 1024)
        guard let reply = unsafe xcb_get_property_reply(conn, cookie, nil) else { return [] }
        defer { unsafe free(reply) }
        guard unsafe reply.pointee.type == atoms[.ATOM], unsafe reply.pointee.format == 32,
            unsafe reply.pointee.bytes_after == 0, let value = unsafe xcb_get_property_value(reply)
        else { return [] }
        let count = Int(unsafe xcb_get_property_value_length(reply)) / 4
        guard (0...1024).contains(count) else { return [] }
        let listed = unsafe UnsafeRawBufferPointer(start: value, count: count * 4)
        return (0..<count).map {
            unsafe listed.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)
        }
    }

    static func atom(_ conn: OpaquePointer, named name: String) -> xcb_atom_t? {
        let length = name.utf8.count
        guard length > 0, length <= XwaylandSelectionTransfers.maximumNameBytes else { return nil }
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
        guard length > 0, length <= XwaylandSelectionTransfers.maximumNameBytes,
            let characters = unsafe xcb_get_atom_name_name(reply)
        else { return nil }
        let name = unsafe String(
            decoding: UnsafeRawBufferPointer(start: characters, count: length), as: UTF8.self)
        return name
    }
}
