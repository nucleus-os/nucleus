import Glibc
import WaylandWire

/// Only frames carrying descriptors need a boundary. A partial write
/// retires its entire control message, never the rights of a later frame.
@MainActor
struct WaylandOutputQueue: ~Copyable {
    private struct Boundary {
        var start: Int
        let count: Int
        let transfer: WaylandCharge?
    }

    private var bytes: [UInt8] = []
    private var offset = 0
    private var boundaries: [Boundary] = []
    private var rights = WaylandRights()

    mutating func reserve(_ capacity: Int) {
        if offset > 0 {
            bytes.removeFirst(offset)
            for i in boundaries.indices { boundaries[i].start -= offset }
            offset = 0
        }
        bytes.reserveCapacity(capacity)
    }

    var byteCount: Int { bytes.count - offset }
    var rightCount: Int { rights.count }
    var nextRightCount: Int {
        guard let first = boundaries.first, first.start == offset else { return 0 }
        return first.count
    }

    private mutating func makeRoom(for count: Int) {
        if offset > 0 && bytes.capacity - bytes.count < count { reserve(byteCount + count) }
    }

    mutating func appendUInt(sender: UInt32, opcode: UInt16, value: UInt32) {
        makeRoom(for: 12)
        WireBatch.appendUInt(to: &bytes, sender: sender, opcode: opcode, value: value)
    }

    mutating func announce(_ selection: WaylandDirectory.Selection, registry: UInt32) {
        makeRoom(for: selection.bytes)
        selection.forEach { $0.event.append(to: &bytes, sender: registry) }
    }

    mutating func append(
        _ batch: WireBatch, rights incoming: consuming WaylandRights,
        byteCredit: Int, rightCredit: Int, transfer: WaylandCharge? = nil
    ) throws(WireFailure) {
        guard batch.descriptorCount == incoming.count else { throw .wrongSignature }
        guard batch.bytes.count <= byteCredit, incoming.count <= rightCredit else {
            throw .capacity
        }
        makeRoom(for: batch.bytes.count)
        if incoming.count > 0 {
            boundaries.append(
                Boundary(start: bytes.count, count: incoming.count, transfer: transfer))
            rights.append(contentsOf: incoming)
        }
        bytes.append(contentsOf: batch.bytes)
    }

    mutating func write(
        limit: Int,
        using send: (ArraySlice<UInt8>, borrowing WaylandRights) -> WaylandSocketResult
    ) -> WaylandSocketResult {
        guard limit > 0, byteCount > 0 else { return .failed(EINVAL) }
        let count = nextRightCount
        let next = boundaries.dropFirst(count > 0 ? 1 : 0).first?.start ?? bytes.count
        let length = min(limit, next - offset)
        let outgoing = rights.takePrefix(count)
        let result = send(bytes[offset..<(offset + length)], outgoing)
        if case .progress(let written) = result {
            guard written > 0, written <= length else { return .failed(EIO) }
            if count > 0 { boundaries.removeFirst() }
            offset += written
            if offset == bytes.count {
                bytes.removeAll(keepingCapacity: true)
                offset = 0
            }
        } else if count > 0 {
            rights.prepend(outgoing)
        }
        return result
    }
}
