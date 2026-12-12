import Testing
import WaylandWire

@Suite struct WaylandWireTests {
    @Test(arguments: wireSignatures)
    func independentVectors(_ signature: String) throws {
        for null in signature.contains("?") ? [true, false] : [false] {
            let vector = Vector(signature, null: null)
            let batch = try vector.encode()
            #expect(batch.bytes == vector.bytes)
            #expect(batch.descriptorCount == vector.rights)
            let decoded = try WireCodec.decode(
                vector.bytes.span, signature: vector.kinds,
                availableRights: vector.rights + 1)
            #expect(decoded == vector.values)
            let bytes = vector.bytes
            for split in 0...bytes.count {
                var framer = WireFramer()
                let prefix = Array(bytes.prefix(split))
                let n = try framer.append(prefix.span)
                #expect(n == split)
                if split > 0 && split < bytes.count {
                    #expect(framer.complete == nil)
                    #expect(throws: WireFailure.truncated) { try framer.finish() }
                } else {
                    try framer.finish()
                }
                let tail = Array(bytes.dropFirst(split)) + bytes
                let consumed = try framer.append(tail.span)
                #expect(consumed == bytes.count - split)
                #expect(framer.complete?.sender == 7)
                #expect(framer.complete?.opcode == 0x1234)
                let values = try framer.decode(vector.kinds, availableRights: vector.rights)
                #expect(values == vector.values)
                try framer.consume()
                let suffix = Array(tail.dropFirst(consumed))
                let second = try framer.append(suffix.span)
                #expect(second == bytes.count)
                try framer.consume()
                try framer.finish()
            }
        }
    }

    @Test func malformed() throws {
        for size in [0, 4, 7, 9, 4095, 4100, 65535] {
            let bytes: [UInt8] = [
                1, 0, 0, 0, 0, 0, UInt8(truncatingIfNeeded: size), UInt8(size >> 8),
            ]
            #expect(throws: WireFailure.invalidSize) { try WireHeader.parse(bytes.span) }
        }
        let zero: [UInt8] = [0, 0, 0, 0, 1, 0, 8, 0]
        #expect(throws: WireFailure.invalidSender) { try WireHeader.parse(zero.span) }
        let string = WireKind.string(nullable: false)
        func read(_ body: [UInt8], _ kind: WireKind) throws -> [WireValue] {
            let bytes: [UInt8] = [1, 0, 0, 0, 0, 0, UInt8(body.count + 8), 0] + body
            return try WireCodec.decode(bytes.span, signature: [kind], availableRights: 0)
        }
        for kind in [string, .array] {
            #expect(throws: WireFailure.invalidLength) { try read([255, 255, 255, 255], kind) }
            #expect(throws: WireFailure.invalidLength) { try read([5, 0, 0, 0, 1, 2, 3, 4], kind) }
        }
        for kind in [string, .object(nullable: false), .newID] {
            #expect(throws: WireFailure.nullArgument) { try read([0, 0, 0, 0], kind) }
        }
        for data: [UInt8] in [[0xc0, 0x80, 0, 0], [65, 0, 0, 0], [65, 66, 67, 0]] {
            #expect(throws: WireFailure.invalidString) { try read([3, 0, 0, 0] + data, string) }
        }
        #expect(try read([1, 0, 0, 0, 0, 11, 22, 33], string) == [.string("")])
        #expect(try read([1, 0, 0, 0, 0, 11, 22, 33], .array) == [.array([0])])
        #expect(throws: WireFailure.trailingBytes) { try read([0, 0, 0, 0, 0, 0, 0, 0], .uint) }
        #expect(throws: WireFailure.missingDescriptor) { try read([], .descriptor) }
    }

    @Test func dynamicBind() throws {
        let bytes: [UInt8] = [
            2, 0, 0, 0, 0, 0, 32, 0,
            13, 0, 0, 0, 7, 0, 0, 0, 119, 108, 95, 115, 104, 109, 0, 128,
            1, 0, 0, 0, 3, 0, 0, 0,
        ]
        var framer = WireFramer()
        for byte in bytes {
            let consumed = try framer.append([byte].span)
            #expect(consumed == 1)
        }
        #expect(throws: WireFailure.unknownOpcode) {
            try framer.decode(nil, availableRights: 0)
        }
        let values = try framer.decode(
            [.uint, .string(nullable: false), .uint, .newID], availableRights: 0)
        #expect(values == [.uint(13), .string("wl_shm"), .uint(1), .newID(3)])
    }

    @Test func capacities() throws {
        func batch(_ count: Int, _ credit: Int, _ rights: Int, _ index: Int = 1) throws -> WireBatch
        {
            try WireCodec.encode(
                sender: 1, opcode: .max, signature: [.descriptor, .array, .descriptor],
                values: [
                    .descriptor(0), .array(Array(repeating: 1, count: count)), .descriptor(index),
                ],
                byteCredit: credit, descriptorCredit: rights)
        }
        let full = try batch(4084, 4096, 2)
        #expect(full.bytes.count == 4096)
        #expect(throws: WireFailure.invalidSize) { try batch(4085, .max, 2) }
        #expect(throws: WireFailure.capacity) { try batch(4084, 4095, 2) }
        #expect(throws: WireFailure.capacity) { try batch(4084, 4096, 1) }
        #expect(throws: WireFailure.wrongSignature) { try batch(4084, 4096, 2, 0) }
    }
}
