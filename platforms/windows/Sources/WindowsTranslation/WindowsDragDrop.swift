// What an OLE drag carries, as BitmeadowUI's drag lifecycle names it: the
// content types its clipboard formats hold, the operations its effects
// allow, and the bytes a drop transfers.

#if os(Windows)
package import BitmeadowUI

package enum WindowsDragDrop {
    /// `CF_UNICODETEXT`.
    package static let unicodeTextFormat: UInt32 = 13
    /// `CF_HDROP`: files, as a `DROPFILES` list.
    package static let filesFormat: UInt32 = 15

    package static let plainText = "text/plain;charset=utf-8"
    package static let uriList = "text/uri-list"

    // MK_* key-state bits.
    private static let shiftKey: UInt32 = 0x4
    private static let controlKey: UInt32 = 0x8

    /// The content type a clipboard format carries: text, files, or a
    /// format registered under a content type's own name. Nil for a format
    /// the scene has no name for.
    package static func contentType(format: UInt32, name: String?) -> String? {
        switch format {
        case unicodeTextFormat: plainText
        case filesFormat: uriList
        default: name.flatMap { $0.contains("/") && !$0.contains(" ") ? $0 : nil }
        }
    }

    /// The operations a `DROPEFFECT` mask allows. BitmeadowUI numbers its
    /// operations as OLE's effects do.
    package static func operations(effect: UInt32) -> Set<DragOperation> {
        Set(DragOperation.allCases.filter { effect & $0.rawValue != 0 })
    }

    /// The effect a drop over the target's proposal makes: its operation,
    /// when the source allows it and the modifier keys ask for it. Control
    /// asks for a copy, Shift for a move, both for a link.
    package static func effect(_ proposal: DragOperation?, allowed: UInt32, keys: UInt32) -> UInt32
    {
        guard let proposal, allowed & proposal.rawValue != 0 else { return 0 }
        let requested: DragOperation? =
            switch (keys & controlKey != 0, keys & shiftKey != 0) {
            case (true, true): .link
            case (true, false): .copy
            case (false, true): .move
            case (false, false): nil
            }
        guard requested == nil || requested == proposal else { return 0 }
        return proposal.rawValue
    }

    /// The bytes a drop transfers for `contentType` from what the format
    /// held: text as UTF-8 with LF line endings, files as a URI list.
    package static func payload(_ bytes: [UInt8], contentType: String) -> [UInt8] {
        switch contentType {
        case plainText:
            let units = stride(from: 0, to: bytes.count - 1, by: 2).map {
                UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8
            }
            return Array(WindowsClipboardText.decode(units).utf8)
        case uriList:
            return uriList(files(bytes))
        default:
            return bytes
        }
    }

    /// The paths a `DROPFILES` block lists.
    package static func files(_ block: [UInt8]) -> [String] {
        // DROPFILES: the list's offset, a point, and whether it is wide.
        guard block.count >= 20 else { return [] }
        func word(_ at: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(block[at + $1]) << (8 * $1) }
        }
        let offset = Int(word(0))
        guard offset <= block.count else { return [] }
        var paths: [String] = []
        if word(16) != 0 {
            var units: [UInt16] = []
            var index = offset
            while index + 1 < block.count {
                let unit = UInt16(block[index]) | UInt16(block[index + 1]) << 8
                index += 2
                if unit != 0 {
                    units.append(unit)
                } else if units.isEmpty {
                    break
                } else {
                    paths.append(String(decoding: units, as: UTF16.self))
                    units.removeAll()
                }
            }
        } else {
            for path in block[offset...].split(separator: 0, omittingEmptySubsequences: false) {
                if path.isEmpty { break }
                paths.append(String(decoding: path, as: UTF8.self))
            }
        }
        return paths
    }

    /// File URIs for Windows paths, one per line, as `text/uri-list` holds
    /// them: `C:\a b` is `file:///C:/a%20b`, and `\\server\share` is
    /// `file://server/share`.
    package static func uriList(_ paths: [String]) -> [UInt8] {
        paths.map { path in
            let slashed = path.replacing("\\", with: "/")
            let uri =
                slashed.hasPrefix("//")
                ? "file:" + percentEncoded(slashed)
                : "file:///" + percentEncoded(slashed)
            return uri + "\r\n"
        }.joined().utf8.map { $0 }
    }

    private static func percentEncoded(_ path: String) -> String {
        var encoded = ""
        for byte in path.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."),
                UInt8(ascii: "_"), UInt8(ascii: "~"), UInt8(ascii: "/"), UInt8(ascii: ":"):
                encoded.unicodeScalars.append(UnicodeScalar(byte))
            default:
                let digits = Array("0123456789ABCDEF".unicodeScalars)
                encoded.unicodeScalars.append("%")
                encoded.unicodeScalars.append(digits[Int(byte >> 4)])
                encoded.unicodeScalars.append(digits[Int(byte & 0xF)])
            }
        }
        return encoded
    }
}
#endif
