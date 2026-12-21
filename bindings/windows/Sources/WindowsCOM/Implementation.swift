// Swift objects that COM calls. An object implements interfaces through the
// tables the generated bindings declare, one per interface. Its
// `ComIdentity` holds one slot per table, and an interface pointer is a
// slot's address: the slot's first word is the table and its second the
// object that answers. AddRef and Release retain and release the object, so
// Swift frees it, with its slots, once neither COM nor Swift holds it.

#if os(Windows)
package import WinSDK

/// One interface a Swift object implements: the identifiers it answers to,
/// its own and its bases', and the table COM calls through. A table lives
/// as long as the process.
@safe package struct ComTable: @unchecked Sendable, Equatable {
    /// `IUnknown`'s identifier, which every table answers to.
    package static let unknown = GUID(
        Data1: 0, Data2: 0, Data3: 0, Data4: (0xC0, 0, 0, 0, 0, 0, 0, 0x46))

    package let identifiers: [IID]
    package let vtable: UnsafeRawPointer

    /// Keeps `vtable`, a vtable structure the headers declare, for the
    /// process.
    package init<Vtable>(identifiers: [IID], vtable: Vtable) {
        let storage = UnsafeMutablePointer<Vtable>.allocate(capacity: 1)
        unsafe storage.initialize(to: vtable)
        self.identifiers = identifiers
        unsafe self.vtable = UnsafeRawPointer(storage)
    }

    package static func == (lhs: ComTable, rhs: ComTable) -> Bool {
        unsafe lhs.vtable == rhs.vtable
    }

    func answers(_ identifier: IID) -> Bool {
        identifiers.contains { same($0, identifier) }
    }
}

/// A Swift object that implements COM interfaces. COM may call it from any
/// thread, so its implementations are nonisolated.
package protocol ComObject: AnyObject {
    /// The interfaces the object implements.
    var com: ComIdentity { get }
    /// Whether the object answers through `table` now. Every table answers
    /// unless the object says otherwise.
    func answers(_ table: ComTable) -> Bool
}

extension ComObject {
    package func answers(_ table: ComTable) -> Bool { true }

    /// An interface pointer through `table` that holds one reference to the
    /// object. The reference is taken on the object itself, so the optimizer
    /// sees that it outlives the caller's own.
    package func interface(_ table: ComTable) -> UnsafeMutableRawPointer {
        _ = unsafe Unmanaged.passUnretained(self).retain()
        return unsafe com.slot(table)
    }
}

/// The interface pointers of one `ComObject`.
@safe package final class ComIdentity: @unchecked Sendable {
    private let tables: [ComTable]
    /// Two words per table: the table and the object.
    private let slots: UnsafeMutablePointer<UnsafeRawPointer?>

    /// Slots for `tables`; the first answers `IUnknown`.
    package init(_ tables: [ComTable]) {
        precondition(!tables.isEmpty, "A COM object implements at least one interface")
        self.tables = tables
        unsafe slots = .allocate(capacity: 2 * tables.count)
        for (index, table) in tables.enumerated() {
            unsafe (slots + 2 * index).initialize(to: table.vtable)
            unsafe (slots + 2 * index + 1).initialize(to: nil)
        }
    }

    deinit { unsafe slots.deallocate() }

    /// Makes `object` answer through every slot. Call it once `object` is
    /// initialized; it owns this identity.
    package func bind(_ object: some ComObject) {
        let address = unsafe UnsafeRawPointer(Unmanaged.passUnretained(object).toOpaque())
        for index in tables.indices { unsafe slots[2 * index + 1] = address }
    }

    /// The slot that answers through `table`.
    fileprivate func slot(_ table: ComTable) -> UnsafeMutableRawPointer {
        guard let index = tables.firstIndex(of: table) else {
            preconditionFailure("The object implements no such interface")
        }
        return unsafe UnsafeMutableRawPointer(slots + 2 * index)
    }

    // MARK: What the tables call

    private static func owner<Pointee>(_ interface: UnsafeMutablePointer<Pointee>?)
        -> Unmanaged<AnyObject>
    {
        guard let interface = unsafe interface,
            let address = unsafe UnsafeMutableRawPointer(interface).load(
                fromByteOffset: MemoryLayout<UnsafeRawPointer>.stride, as: UnsafeRawPointer?.self)
        else { preconditionFailure("COM called through an unbound interface") }
        return unsafe Unmanaged<AnyObject>.fromOpaque(address)
    }

    /// The object behind an interface pointer COM passes back.
    package static func object<Pointee, Object>(
        _ interface: UnsafeMutablePointer<Pointee>?, as _: Object.Type
    ) -> Object {
        unsafe owner(interface).takeUnretainedValue() as! Object
    }

    package static func addRef<Pointee>(_ interface: UnsafeMutablePointer<Pointee>?) -> ULONG {
        _ = unsafe owner(interface).retain()
        // COM's count serves diagnostics; Swift keeps the real one.
        return 1
    }

    package static func release<Pointee>(_ interface: UnsafeMutablePointer<Pointee>?) -> ULONG {
        unsafe owner(interface).release()
        return 0
    }

    package static func queryInterface<Pointee>(
        _ interface: UnsafeMutablePointer<Pointee>?, _ identifier: UnsafePointer<IID>?,
        _ out: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
    ) -> HRESULT {
        guard let identifier = unsafe identifier else { return Self.pointer }
        return unsafe queryInterface(interface, identifier.pointee, out)
    }

    /// The headers pass the identifier by value where Swift imports a
    /// reference to a constant `IID`.
    package static func queryInterface<Pointee>(
        _ interface: UnsafeMutablePointer<Pointee>?, _ identifier: IID,
        _ out: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
    ) -> HRESULT {
        guard let out = unsafe out else { return Self.pointer }
        unsafe out.pointee = nil
        guard let object = unsafe owner(interface).takeUnretainedValue() as? any ComObject,
            let table = object.com.tables.first(where: {
                $0.answers(identifier) && object.answers($0)
            })
        else { return Self.noInterface }
        unsafe out.pointee = object.interface(table)
        return S_OK
    }

    // E_POINTER and E_NOINTERFACE, which the headers define through casts.
    private static let pointer = HRESULT(bitPattern: 0x8000_4003)
    private static let noInterface = HRESULT(bitPattern: 0x8000_4002)
}

func same(_ lhs: IID, _ rhs: IID) -> Bool {
    guard lhs.Data1 == rhs.Data1, lhs.Data2 == rhs.Data2, lhs.Data3 == rhs.Data3 else {
        return false
    }
    return withUnsafeBytes(of: lhs.Data4) { lhs in
        withUnsafeBytes(of: rhs.Data4) { rhs in unsafe lhs.elementsEqual(rhs) }
    }
}
#endif
