import Glibc
import WaylandWire

/// All input mutations end before invoking a handler. A rejected request
/// keeps its rights here until the connection closes. Accepted requests
/// transfer just their own prefix, even if later rights arrived early.
@MainActor
struct WaylandInputQueue: ~Copyable {
    struct Request: ~Copyable {
        let header: WireHeader
        let values: [WireValue]
        var rights: WaylandRights
    }

    private var contiguous: WireHeader?
    private var framer = WireFramer()
    private var rights = WaylandRights()
    private var bytes: [UInt8] = []
    private var unread = 0..<0

    var rightCount: Int { rights.count }
    var byteCount: Int { unread.count + framer.bufferedCount }
    var hasWork: Bool { !unread.isEmpty || framer.complete != nil }

    mutating func read(_ socket: Int32, limit: Int, credit: Int) -> WaylandSocketResult {
        guard !hasWork else { return .failed(EBUSY) }
        if bytes.isEmpty { bytes = [UInt8](repeating: 0, count: WireHeader.maximumSize) }
        let result = WaylandSocket.receive(
            socket, into: &bytes, limit: min(limit, bytes.count), rights: &rights, credit: credit)
        if case .progress(let count) = result { unread = 0..<count }
        return result
    }

    mutating func peek() throws(WireFailure) -> WireHeader? {
        if let contiguous { return contiguous }
        if !unread.isEmpty && framer.complete == nil {
            // Decode whole frames in the receive buffer. Only the tail crossing
            // a recvmsg boundary needs to survive replacement of that buffer.
            let input = bytes[unread].span
            if framer.bufferedCount == 0, let header = try WireHeader.parse(input),
                input.count >= header.size
            {
                contiguous = header
                return header
            }
            let used = try framer.append(input)
            unread = unread.dropFirst(used)
        }
        return framer.complete
    }

    mutating func take(_ signature: [WireKind]?) throws(WireFailure) -> Request {
        let header: WireHeader
        let decoded: (values: [WireValue], rights: Int)
        if let frame = contiguous {
            guard let signature else { throw .unknownOpcode }
            header = frame
            let end = unread.lowerBound + header.size
            decoded = try header.decode(
                bytes[unread.lowerBound..<end].span, signature: signature,
                availableRights: rights.count)
            unread = end..<unread.upperBound
            contiguous = nil
        } else {
            guard let frame = framer.complete else { throw .truncated }
            header = frame
            decoded = try framer.arguments(signature, availableRights: rights.count)
            try framer.consume()
        }
        return Request(
            header: header, values: decoded.values, rights: rights.takePrefix(decoded.rights))
    }

    func finish() throws(WireFailure) {
        try framer.finish()
        guard unread.isEmpty, rights.count == 0 else { throw .truncated }
    }
}
