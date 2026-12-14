/// Generated schemas expand an untyped new_id into string, uint and newID.
package enum WireKind: Equatable, Sendable {
    case int, uint, fixed, newID, array, descriptor
    case object(nullable: Bool)
    case string(nullable: Bool)
}

/// Descriptor positions refer to the accompanying batch. The transport
/// owns the actual rights until the entire message has been validated.
package enum WireValue: Equatable, Sendable {
    case int(Int32), uint(UInt32), fixed(Int32), newID(UInt32)
    case object(UInt32?), string(String?), array([UInt8]), descriptor(Int)
}

package enum WireCodec {
    package static func decode(
        _ bytes: Span<UInt8>, signature: [WireKind], availableRights: Int
    ) throws(WireFailure) -> [WireValue] {
        guard let header = try WireHeader.parse(bytes), bytes.count >= header.size else {
            throw .truncated
        }
        return try header.decode(bytes, signature: signature, availableRights: availableRights)
            .values
    }
}

extension WireHeader {
    /// Decode a frame whose header has already been checked by the transport.
    package func decode(
        _ bytes: Span<UInt8>, signature: [WireKind], availableRights: Int
    ) throws(WireFailure) -> (values: [WireValue], rights: Int) {
        guard bytes.count >= size else { throw .truncated }
        guard bytes.count == size else { throw .trailingBytes }
        var cursor = 8
        var rights = 0
        var values: [WireValue] = []
        values.reserveCapacity(signature.count)
        for kind in signature {
            if kind == .descriptor {
                guard rights < availableRights else { throw .missingDescriptor }
                values.append(.descriptor(rights))
                rights += 1
                continue
            }
            guard size - cursor >= 4 else { throw .truncated }
            let value = word(bytes, at: cursor)
            cursor += 4
            switch kind {
            case .int: values.append(.int(Int32(bitPattern: value)))
            case .uint: values.append(.uint(value))
            case .fixed: values.append(.fixed(Int32(bitPattern: value)))
            case .newID:
                guard value != 0 else { throw .nullArgument }
                values.append(.newID(value))
            case .object(let nullable):
                guard value != 0 || nullable else { throw .nullArgument }
                values.append(.object(value == 0 ? nil : value))
            case .array, .string:
                guard value <= UInt32(size - cursor) else { throw .invalidLength }
                let length = Int(value)
                let padded = (length + 3) & ~3
                guard padded <= size - cursor else { throw .invalidLength }
                if kind == .array {
                    values.append(.array((cursor..<(cursor + length)).map { bytes[$0] }))
                } else if length == 0 {
                    guard kind == .string(nullable: true) else { throw .nullArgument }
                    values.append(.string(nil))
                } else {
                    let last = cursor + length - 1
                    guard bytes[last] == 0 else { throw .invalidString }
                    let data = (cursor..<last).map { bytes[$0] }
                    guard !data.contains(0), let string = String(validating: data, as: UTF8.self)
                    else {
                        throw .invalidString
                    }
                    values.append(.string(string))
                }
                cursor += padded
            case .descriptor: throw .wrongSignature
            }
        }
        guard cursor == size else { throw .trailingBytes }
        return (values, rights)
    }
}
