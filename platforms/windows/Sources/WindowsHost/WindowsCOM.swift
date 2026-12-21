// What the host's COM objects share. Each is a Swift object behind C
// vtables: the object holds one `NucleusComSlot` per interface, and an
// interface pointer is a slot's address, so its first word is the vtable
// and its second the object. AddRef and Release retain and release the
// object, so Swift frees it, with its slots, once the last reference goes.

#if os(Windows)
import WindowsHostC
import WinSDK

enum WindowsCOM {
    // HRESULTs the SDK defines through casts, which Swift cannot import.
    static let E_POINTER = HRESULT(bitPattern: 0x8000_4003)
    static let E_NOINTERFACE = HRESULT(bitPattern: 0x8000_4002)
    static let E_OUTOFMEMORY = HRESULT(bitPattern: 0x8007_000E)
    static let E_UNEXPECTED = HRESULT(bitPattern: 0x8000_FFFF)

    static let unknownID = iid(0, 0, 0, (0xC0, 0, 0, 0, 0, 0, 0, 0x46))

    static func iid(
        _ data1: UInt32, _ data2: UInt16, _ data3: UInt16,
        _ data4: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
    ) -> IID {
        IID(Data1: data1, Data2: data2, Data3: data3, Data4: data4)
    }

    static func same(_ lhs: IID, _ rhs: IID) -> Bool {
        guard lhs.Data1 == rhs.Data1, lhs.Data2 == rhs.Data2, lhs.Data3 == rhs.Data3 else {
            return false
        }
        return withUnsafeBytes(of: lhs.Data4) { lhs in
            withUnsafeBytes(of: rhs.Data4) { rhs in unsafe lhs.elementsEqual(rhs) }
        }
    }

    /// A vtable that lives as long as the process.
    static func vtable<Vtable>(_ vtable: Vtable) -> UnsafeRawPointer {
        let storage = UnsafeMutablePointer<Vtable>.allocate(capacity: 1)
        unsafe storage.initialize(to: vtable)
        return UnsafeRawPointer(storage)
    }

    /// Slots for `vtables`, which `bind` gives their owner once it exists.
    static func slots(_ vtables: [UnsafeRawPointer]) -> UnsafeMutablePointer<NucleusComSlot> {
        let slots = unsafe UnsafeMutablePointer<NucleusComSlot>.allocate(capacity: vtables.count)
        for unsafe (index, vtable) in unsafe vtables.enumerated() {
            unsafe (slots + index).initialize(to: NucleusComSlot(vtable: vtable, owner: nil))
        }
        return unsafe slots
    }

    /// Make `owner` answer every one of `count` slots.
    static func bind(_ slots: UnsafeMutablePointer<NucleusComSlot>, count: Int, to owner: AnyObject)
    {
        let opaque = unsafe Unmanaged.passUnretained(owner).toOpaque()
        for index in 0..<count { unsafe slots[index].owner = opaque }
    }

    /// The object behind an interface pointer COM passes back.
    static func owner<Object: AnyObject>(_ interface: UnsafeMutableRawPointer?, as: Object.Type)
        -> Object
    {
        unsafe Unmanaged<Object>.fromOpaque(
            interface!.assumingMemoryBound(to: NucleusComSlot.self).pointee.owner!
        ).takeUnretainedValue()
    }

    /// An interface pointer to `slot` that holds one reference to `owner`.
    static func interface(_ slot: UnsafeMutablePointer<NucleusComSlot>, of owner: AnyObject)
        -> UnsafeMutableRawPointer
    {
        _ = unsafe Unmanaged.passUnretained(owner).retain()
        return UnsafeMutableRawPointer(slot)
    }

    static func addRef(_ interface: UnsafeMutableRawPointer?) -> ULONG {
        _ = unsafe Unmanaged<AnyObject>.fromOpaque(
            interface!.assumingMemoryBound(to: NucleusComSlot.self).pointee.owner!
        ).retain()
        // COM's count is for diagnostics; Swift keeps the real one.
        return 1
    }

    static func release(_ interface: UnsafeMutableRawPointer?) -> ULONG {
        unsafe Unmanaged<AnyObject>.fromOpaque(
            interface!.assumingMemoryBound(to: NucleusComSlot.self).pointee.owner!
        ).release()
        return 0
    }
}
#endif
