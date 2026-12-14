import Testing
import WaylandWire

// Keep the mutation sequence reproducible across runs.
private struct Stream {
    var seed: UInt64 = 0xd862_932d_1375_8ee7

    mutating func next() -> UInt64 {
        seed ^= seed << 13
        seed ^= seed >> 7
        seed ^= seed << 17
        return seed
    }
}

extension WaylandWireTests {
    @Test func mutations() throws {
        var stream = Stream()
        for signature in wireSignatures {
            let vector = Vector(signature)
            for offset in vector.bytes.indices {
                for mask: UInt8 in [1, 128, 255] {
                    var bytes = vector.bytes
                    bytes[offset] ^= mask
                    guard
                        let values = try? WireCodec.decode(
                            bytes.span, signature: vector.kinds,
                            availableRights: vector.rights)
                    else { continue }
                    let header = try #require(try WireHeader.parse(bytes.span))
                    let encoded = try WireCodec.encode(
                        sender: header.sender, opcode: header.opcode,
                        signature: vector.kinds, values: values, byteCredit: bytes.count,
                        descriptorCredit: vector.rights)
                    let again = try WireCodec.decode(
                        encoded.bytes.span, signature: vector.kinds,
                        availableRights: encoded.descriptorCount)
                    #expect(again == values)
                }
            }
        }
        for _ in 0..<2048 {
            let count = Int(stream.next() % 8193)
            var bytes = (0..<count).map { _ in UInt8(truncatingIfNeeded: stream.next()) }
            if count >= 8 && stream.next().isMultiple(of: 2) {
                let size = 8 + 4 * Int(stream.next() % 1023)
                bytes[6] = UInt8(truncatingIfNeeded: size)
                bytes[7] = UInt8(size >> 8)
            }
            var framer = WireFramer()
            var offset = 0
            do {
                while offset < count {
                    let end = min(count, offset + 1 + Int(stream.next() % 512))
                    let chunk = Array(bytes[offset..<end])
                    let n = try framer.append(chunk.span)
                    try #require(n > 0 && n <= chunk.count)
                    offset += n
                    try #require(framer.bufferedCount <= 4096)
                    if framer.complete != nil {
                        let signature = wireSignatures[
                            Int(stream.next() % UInt64(wireSignatures.count))]
                        let vector = Vector(signature)
                        _ = try? framer.decode(vector.kinds, availableRights: vector.rights)
                        try framer.consume()
                    }
                }
                try framer.finish()
            } catch let failure as WireFailure {
                #expect([WireFailure.truncated, .invalidSize, .invalidSender].contains(failure))
            }
        }
    }
}
