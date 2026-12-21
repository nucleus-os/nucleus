// The values UI Automation passes properties and runtime IDs in: a VARIANT,
// whose tag names which of its union's members it holds, and a SAFEARRAY.
// Written by hand beside the generated bindings.

#if os(Windows)
package import WinSDK

extension VARIANT {
    /// A 32-bit integer.
    package static func integer(_ value: Int32) -> VARIANT {
        var variant = unsafe VARIANT()
        unsafe variant.vt = VARTYPE(VT_I4.rawValue)
        unsafe variant.lVal = value
        return unsafe variant
    }

    /// A Boolean, whose true is all bits set.
    package static func boolean(_ value: Bool) -> VARIANT {
        var variant = unsafe VARIANT()
        unsafe variant.vt = VARTYPE(VT_BOOL.rawValue)
        unsafe variant.boolVal = value ? -1 : 0
        return unsafe variant
    }

    /// A string the variant owns, or nil when it could not be allocated.
    /// Whoever receives the variant frees the string.
    package static func string(_ value: String) -> VARIANT? {
        guard let string = value.withCString(encodedAs: UTF16.self, { unsafe SysAllocString($0) })
        else { return nil }
        var variant = unsafe VARIANT()
        unsafe variant.vt = VARTYPE(VT_BSTR.rawValue)
        unsafe variant.bstrVal = string
        return unsafe variant
    }
}

extension SAFEARRAY {
    /// A new array of 32-bit integers, such as a runtime ID, or nil when it
    /// could not be allocated. Whoever receives it destroys it.
    package static func integers(_ values: [Int32]) -> UnsafeMutablePointer<SAFEARRAY>? {
        guard
            let array = unsafe SafeArrayCreateVector(
                VARTYPE(VT_I4.rawValue), 0, ULONG(values.count))
        else { return nil }
        for (index, value) in values.enumerated() {
            var index = Int32(index)
            var value = value
            guard unsafe SafeArrayPutElement(array, &index, &value) >= 0 else {
                _ = unsafe SafeArrayDestroy(array)
                return nil
            }
        }
        return unsafe array
    }
}
#endif
