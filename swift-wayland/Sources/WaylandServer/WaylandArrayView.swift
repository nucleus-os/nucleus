package import WaylandServerC

/// An array borrows the request payload. Wire data may start at a
/// four-byte boundary even when the element requires greater alignment.
@MainActor
@safe package struct WaylandArrayView: ~Escapable {
    private let bytes: RawSpan

    @_lifetime(copy bytes)
    package init(_ bytes: RawSpan) {
        self.bytes = bytes
    }

    /// The dispatcher provides storage that remains valid for the callback.
    @_lifetime(borrow array)
    @unsafe package init(_ array: UnsafeMutablePointer<wl_array>) {
        let count = unsafe array.pointee.size
        if count == 0 {
            bytes = RawSpan()
        } else {
            let storage = unsafe RawSpan(_unsafeStart: array.pointee.data!, byteCount: count)
            bytes = unsafe _overrideLifetime(storage, borrowing: array)
        }
    }

    package var byteCount: Int { bytes.byteCount }
    package var isEmpty: Bool { bytes.isEmpty }

    package func copiedElements<Element: FixedWidthInteger & ConvertibleFromBytes>(
        of _: Element.Type = Element.self
    ) -> [Element]? {
        let width = MemoryLayout<Element>.size
        guard width > 0, byteCount.isMultiple(of: width) else { return nil }
        return stride(from: 0, to: byteCount, by: width).map {
            bytes.load(fromByteOffset: $0, as: Element.self)
        }
    }
}
