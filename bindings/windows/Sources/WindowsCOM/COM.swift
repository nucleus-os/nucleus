// What every generated binding shares: owners of the interfaces Swift calls,
// and the failed HRESULT their calls throw.

#if os(Windows)
package import WinSDK

/// The owner of one reference to a COM interface. The generated owners
/// conform; each releases its reference when it goes.
package protocol ComInterface: ~Copyable {
    /// The interface's identifier.
    static var iid: IID { get }
    /// Takes over one reference a call returned.
    init(owning raw: UnsafeMutableRawPointer)
    /// The interface pointer, borrowed for as long as the owner lives.
    var raw: UnsafeMutableRawPointer { get }
}

/// A failed HRESULT.
package struct WindowsError: Error, Equatable, CustomStringConvertible {
    package let result: HRESULT

    package init(_ result: HRESULT) { self.result = result }

    package var description: String {
        "HRESULT 0x" + String(UInt32(bitPattern: result), radix: 16, uppercase: true)
    }
}

/// Throws a failed HRESULT.
@inline(__always)
package func check(_ result: HRESULT) throws(WindowsError) {
    if result < 0 { throw WindowsError(result) }
}

extension ComInterface where Self: ~Copyable {
    /// Asks the object for another of its interfaces.
    package func query<Other: ComInterface & ~Copyable>() throws(WindowsError) -> Other {
        let unknown = unsafe raw.assumingMemoryBound(to: IUnknown.self)
        var iid = Other.iid
        var other: UnsafeMutableRawPointer? = nil
        try check(unsafe unknown.pointee.lpVtbl.pointee.QueryInterface(unknown, &iid, &other))
        return unsafe Other(owning: other!)
    }
}
#endif
