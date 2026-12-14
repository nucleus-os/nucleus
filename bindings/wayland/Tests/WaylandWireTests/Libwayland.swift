import Testing
import WaylandWire
import WaylandWireOracleC

extension WaylandWireTests {
    @Test(arguments: wireSignatures)
    func libwaylandEcho(_ signature: String) throws {
        for null in signature.contains("?") ? [true, false] : [false] {
            let vector = Vector(signature, null: null)
            let batch = try WireCodec.encode(
                sender: 7, opcode: 0, signature: vector.kinds,
                values: vector.values, byteCredit: 4096, descriptorCredit: vector.rights)
            var result = [UInt8](repeating: 0, count: batch.bytes.count)
            let status = result.withUnsafeMutableBufferPointer { reply in
                batch.bytes.withUnsafeBufferPointer { request in
                    unsafe wayland_wire_echo(
                        signature, request.baseAddress, request.count,
                        batch.descriptorCount, reply.baseAddress, reply.count)
                }
            }
            try #require(status == 0)
            let values = try WireCodec.decode(
                result.span, signature: vector.kinds, availableRights: vector.rights)
            #expect(values == vector.values)
        }
    }
}
