package struct WireBatch: Sendable {
    package let bytes: [UInt8]
    package let descriptorCount: Int
}

extension WireCodec {
    /// Check the complete signature and both queue credits before producing
    /// a byte. The caller commits the result and its rights together.
    package static func encode(
        sender: UInt32, opcode: UInt16, signature: [WireKind], values: [WireValue],
        byteCredit: Int, descriptorCredit: Int
    ) throws(WireFailure) -> WireBatch {
        guard sender != 0 else { throw .invalidSender }
        guard signature.count == values.count else { throw .wrongSignature }
        var size = 8
        var rights = 0
        for (kind, value) in zip(signature, values) {
            var length = 0
            switch (kind, value) {
            case (.int, .int), (.uint, .uint), (.fixed, .fixed): break
            case (.newID, .newID(let id)):
                guard id != 0 else { throw .nullArgument }
            case (.object(let nullable), .object(let id)):
                guard id != 0, nullable || id != nil else { throw .nullArgument }
            case (.string(let nullable), .string(let string)):
                if let string {
                    // Inspect at most one frame even for a very large string.
                    length = 1
                    for byte in string.utf8 {
                        guard length < WireHeader.maximumSize else { throw .invalidSize }
                        guard byte != 0 else { throw .invalidString }
                        length += 1
                    }
                } else if !nullable {
                    throw .nullArgument
                }
            case (.array, .array(let bytes)): length = bytes.count
            case (.descriptor, .descriptor(let index)):
                guard index == rights else { throw .wrongSignature }
                rights += 1
                continue
            default: throw .wrongSignature
            }
            guard length <= WireHeader.maximumSize - size - 4 else { throw .invalidSize }
            size += 4 + ((length + 3) & ~3)
        }
        guard size <= byteCredit, rights <= descriptorCredit else { throw .capacity }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(size)
        func put(_ value: UInt32) {
            let bits = value.littleEndian
            bytes.append(UInt8(truncatingIfNeeded: bits))
            bytes.append(UInt8(truncatingIfNeeded: bits >> 8))
            bytes.append(UInt8(truncatingIfNeeded: bits >> 16))
            bytes.append(UInt8(truncatingIfNeeded: bits >> 24))
        }
        put(sender)
        put(UInt32(size) << 16 | UInt32(opcode))
        for value in values {
            switch value {
            case .uint(let v), .newID(let v): put(v)
            case .int(let v), .fixed(let v): put(UInt32(bitPattern: v))
            case .object(let id): put(id ?? 0)
            case .string(let string):
                if let string {
                    put(UInt32(string.utf8.count + 1))
                    bytes.append(contentsOf: string.utf8)
                    bytes.append(0)
                } else {
                    put(0)
                }
            case .array(let data):
                put(UInt32(data.count))
                bytes.append(contentsOf: data)
            case .descriptor: continue
            }
            while !bytes.count.isMultiple(of: 4) { bytes.append(0) }
        }
        return WireBatch(bytes: bytes, descriptorCount: rights)
    }
}
