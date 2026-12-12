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
        if !unread.isEmpty && framer.complete == nil {
            let used = try framer.append(bytes[unread].span)
            unread = unread.dropFirst(used)
        }
        return framer.complete
    }

    mutating func take(_ signature: [WireKind]?) throws(WireFailure) -> Request {
        guard let header = framer.complete else { throw .truncated }
        let values = try framer.decode(signature, availableRights: rights.count)
        let count = values.count { if case .descriptor = $0 { true } else { false } }
        try framer.consume()
        return Request(header: header, values: values, rights: rights.takePrefix(count))
    }

    func finish() throws(WireFailure) {
        try framer.finish()
        guard unread.isEmpty, rights.count == 0 else { throw .truncated }
    }
}
