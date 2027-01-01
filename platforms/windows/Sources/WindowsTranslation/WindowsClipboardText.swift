// Text as the Windows clipboard holds it: UTF-16 that ends at its first
// NUL, with lines ending CRLF, which Windows applications expect. BitmeadowUI
// text ends lines with LF alone.

#if os(Windows)
package enum WindowsClipboardText {
    private static let carriageReturn: UInt16 = 0x0D
    private static let lineFeed: UInt16 = 0x0A

    /// The units `CF_UNICODETEXT` holds for `text`, NUL included. A line
    /// feed that ends a line alone ends it CRLF.
    package static func encode(_ text: String) -> [UInt16] {
        var units: [UInt16] = []
        units.reserveCapacity(text.utf16.count + 1)
        var previous: UInt16 = 0
        for unit in text.utf16 {
            if unit == lineFeed && previous != carriageReturn { units.append(carriageReturn) }
            units.append(unit)
            previous = unit
        }
        units.append(0)
        return units
    }

    /// The text of `CF_UNICODETEXT`'s units, which end at the first NUL or
    /// where the allocation does. CRLF ends a line with LF; a carriage return
    /// alone stays.
    package static func decode(_ units: some Collection<UInt16>) -> String {
        var text: [UInt16] = []
        text.reserveCapacity(units.count)
        var pendingReturn = false
        for unit in units {
            if unit == 0 { break }
            if pendingReturn && unit != lineFeed { text.append(carriageReturn) }
            pendingReturn = unit == carriageReturn
            if !pendingReturn { text.append(unit) }
        }
        if pendingReturn { text.append(carriageReturn) }
        return String(decoding: text, as: UTF16.self)
    }
}
#endif
