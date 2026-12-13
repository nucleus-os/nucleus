import Glibc
import WaylandSocketC

/// A FIFO independent of stream byte boundaries. Only the syscall adapter
/// borrows the raw numbers. Removing a right transfers its sole close duty.
@MainActor
struct WaylandRights: ~Copyable {
    fileprivate var descriptors: [Int32] = []
    var count: Int { descriptors.count }

    mutating func append(_ right: consuming WaylandOwnedFileDescriptor) {
        descriptors.append(right.take())
    }

    mutating func append(contentsOf rights: consuming Self) {
        descriptors.append(contentsOf: rights.descriptors)
        rights.descriptors.removeAll()
    }

    mutating func take() -> WaylandOwnedFileDescriptor? {
        guard !descriptors.isEmpty else { return nil }
        return WaylandOwnedFileDescriptor(descriptors.removeFirst())
    }

    mutating func prepend(_ rights: consuming Self) {
        descriptors.insert(contentsOf: rights.descriptors, at: 0)
        rights.descriptors.removeAll()
    }

    mutating func takePrefix(_ count: Int) -> Self {
        var result = Self()
        guard count != 0 else { return result }
        result.descriptors = Array(descriptors.prefix(count))
        descriptors.removeFirst(count)
        return result
    }

    deinit {
        for fd in descriptors { _ = close(fd) }
    }
}

/// One syscall per attempt so interruption cannot extend a service turn.
enum WaylandSocketResult: Equatable {
    case progress(Int)
    case blocked, interrupted, eof
    case failed(Int32)

    init(_ result: Int32) {
        switch result {
        case 1...: self = .progress(Int(result))
        case 0: self = .eof
        case -EAGAIN: self = .blocked
        case -EINTR: self = .interrupted
        default: self = .failed(-result)
        }
    }
}

@MainActor
enum WaylandSocket {
    static let maximumRights = Int(WAYLAND_SOCKET_RIGHTS)

    static func receive(
        _ socket: Int32, into bytes: inout [UInt8], limit: Int,
        rights: inout WaylandRights, credit: Int
    ) -> WaylandSocketResult {
        guard limit > 0, limit <= bytes.count, (0...maximumRights).contains(credit) else {
            return .failed(EINVAL)
        }
        var delivered = 0
        // The syscall adapter writes only the reported prefix, at most
        // maximumRights descriptors. No temporary buffer escapes the call.
        return withUnsafeTemporaryAllocation(of: Int32.self, capacity: maximumRights) { incoming in
            let result = unsafe wayland_socket_receive(
                socket, &bytes, limit, incoming.baseAddress, credit, &delivered)
            if delivered > 0 {
                unsafe rights.descriptors.append(contentsOf: incoming.prefix(delivered))
            }
            return WaylandSocketResult(result)
        }
    }

    static func send(
        _ socket: Int32, bytes: ArraySlice<UInt8>, rights: borrowing WaylandRights
    ) -> WaylandSocketResult {
        bytes.withUnsafeBufferPointer { buffer in
            unsafe WaylandSocketResult(
                wayland_socket_send(
                    socket, buffer.baseAddress, buffer.count, rights.descriptors, rights.count))
        }
    }
}
