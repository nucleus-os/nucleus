package enum WireFailure: Error, Equatable, Sendable {
    case invalidSender, invalidSize, truncated, unknownOpcode
    case invalidLength, invalidString, nullArgument, trailingBytes
    case missingDescriptor, wrongSignature, capacity
}

package struct WireHeader: Equatable, Sendable {
    package static let maximumSize = 4096
    package let sender: UInt32
    package let opcode: UInt16
    package let size: Int

    /// A short header needs more input. Once complete, validate its length
    /// before using it for any allocation or offset.
    package static func parse(_ bytes: Span<UInt8>) throws(WireFailure) -> Self? {
        guard bytes.count >= 8 else { return nil }
        let sender = word(bytes, at: 0)
        guard sender != 0 else { throw .invalidSender }
        let envelope = word(bytes, at: 4)
        let size = Int(envelope >> 16)
        guard (8...maximumSize).contains(size), size.isMultiple(of: 4) else { throw .invalidSize }
        return Self(sender: sender, opcode: UInt16(truncatingIfNeeded: envelope), size: size)
    }
}

/// Read four already checked bytes without requiring aligned storage.
func word(_ bytes: Span<UInt8>, at offset: Int) -> UInt32 {
    let bits =
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
        | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    return UInt32(littleEndian: bits)
}

/// Retain at most one partial frame. The caller keeps the unconsumed tail
/// when a read contains more than one frame.
package struct WireFramer {
    private var bytes: [UInt8] = []
    private var header: WireHeader?

    package init() {}

    package var bufferedCount: Int { bytes.count }
    package var complete: WireHeader? {
        guard let header, bytes.count == header.size else { return nil }
        return header
    }

    package mutating func append(_ input: Span<UInt8>) throws(WireFailure) -> Int {
        var consumed = 0
        if header == nil {
            while bytes.count < 8 && consumed < input.count {
                bytes.append(input[consumed])
                consumed += 1
            }
            header = try WireHeader.parse(bytes.span)
        }
        if let header {
            let count = min(input.count - consumed, header.size - bytes.count)
            bytes.reserveCapacity(bytes.count + count)
            for index in consumed..<(consumed + count) { bytes.append(input[index]) }
            consumed += count
        }
        return consumed
    }

    package func finish() throws(WireFailure) {
        guard bytes.isEmpty || complete != nil else { throw .truncated }
    }

    /// The bytes remain available if dispatch must yield before decoding.
    package func decode(_ signature: [WireKind]?, availableRights: Int) throws(WireFailure)
        -> [WireValue]
    {
        try arguments(signature, availableRights: availableRights).values
    }

    package func arguments(_ signature: [WireKind]?, availableRights: Int) throws(WireFailure)
        -> (values: [WireValue], rights: Int)
    {
        guard let header = complete else { throw .truncated }
        guard let signature else { throw .unknownOpcode }
        return try header.decode(
            bytes.span, signature: signature, availableRights: availableRights)
    }

    package mutating func consume() throws(WireFailure) {
        guard complete != nil else { throw .truncated }
        header = nil
        bytes.removeAll(keepingCapacity: true)
    }
}
