import WaylandWire

/// Linux x86_64 fixtures. Spell the bytes independently of both codecs.
struct Vector {
    var kinds: [WireKind] = []
    var values: [WireValue] = []
    var rights = 0
    var bytes: [UInt8] = [7, 0, 0, 0, 0x34, 0x12, 0, 0]

    init(_ signature: String, null: Bool = false) {
        var nullable = false
        var nextID: UInt32 = 8
        for letter in signature {
            switch letter {
            case "?":
                nullable = true
                continue
            case "i":
                kinds.append(.int)
                values.append(.int(.min))
                bytes += [0, 0, 0, 128]
            case "u":
                kinds.append(.uint)
                values.append(.uint(.max))
                bytes += [255, 255, 255, 255]
            case "f":
                kinds.append(.fixed)
                values.append(.fixed(-257))
                bytes += [255, 254, 255, 255]
            case "o":
                kinds.append(.object(nullable: nullable))
                let id: UInt32? = nullable && null ? nil : 5
                values.append(.object(id))
                bytes += [UInt8(id ?? 0), 0, 0, 0]
            case "n":
                kinds.append(.newID)
                values.append(.newID(nextID))
                bytes += [UInt8(nextID), 0, 0, 0]
                nextID += 1
            case "s":
                kinds.append(.string(nullable: nullable))
                if nullable && null {
                    values.append(.string(nil))
                    bytes += [0, 0, 0, 0]
                } else {
                    values.append(.string("é"))
                    bytes += [3, 0, 0, 0, 0xc3, 0xa9, 0, 0]
                }
            case "a":
                kinds.append(.array)
                values.append(.array([0, 255, 127]))
                bytes += [3, 0, 0, 0, 0, 255, 127, 0]
            case "h":
                kinds.append(.descriptor)
                values.append(.descriptor(rights))
                rights += 1
            default: preconditionFailure("unhandled XML type")
            }
            nullable = false
        }
        bytes[6] = UInt8(bytes.count)
    }

    func encode() throws -> WireBatch {
        try WireCodec.encode(
            sender: 7, opcode: 0x1234, signature: kinds, values: values,
            byteCredit: bytes.count, descriptorCredit: rights)
    }
}
