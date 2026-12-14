/// An array borrows the request payload. Wire data may start at a
/// four-byte boundary even when the element requires greater alignment.
@MainActor
@safe package struct WaylandArrayView: ~Escapable {
    private let storage: [UInt8]

    @_lifetime(copy bytes)
    package init(_ bytes: RawSpan) {
        storage = bytes.withUnsafeBytes { unsafe Array($0) }
    }

    @_lifetime(borrow frame)
    init<I>(_ frame: borrowing WaylandInbound<I>, storage: [UInt8]) {
        self.storage = storage
    }

    package var byteCount: Int { storage.count }
    package var isEmpty: Bool { storage.isEmpty }

    package func copiedElements<Element: FixedWidthInteger & ConvertibleFromBytes>(
        of _: Element.Type = Element.self
    ) -> [Element]? {
        let width = MemoryLayout<Element>.size
        guard width > 0, byteCount.isMultiple(of: width) else { return nil }
        return stride(from: 0, to: byteCount, by: width).map {
            storage.span.bytes.load(fromByteOffset: $0, as: Element.self)
        }
    }
}
