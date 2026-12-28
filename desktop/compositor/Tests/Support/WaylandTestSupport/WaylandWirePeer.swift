// Independent socketpair peer shared by the protocol suite and release benchmarks.
// Keep byte framing and event parsing independent of the server codec.

import Glibc
import WaylandProtocolTypes
import WaylandServer
import WaylandWireTestC

// SOCK_NONBLOCK == O_NONBLOCK on Linux; OR'd into socketpair's type so reads on
// the test side never block when the server has no more to say.
private let nonblock: Int32 = 0o4000

/// Builds Wayland wire bytes for the client→server direction. Argument order and
/// types are the fixture's responsibility (it knows the protocol); this only
/// handles framing, little-endian words, and 32-bit string/array padding.
package struct WireBuilder {
    package init() {}
    package private(set) var bytes: [UInt8] = []

    package mutating func uint(_ v: UInt32) { append32(v) }
    package mutating func int(_ v: Int32) { append32(UInt32(bitPattern: v)) }
    package mutating func object(_ v: UInt32) { append32(v) }
    package mutating func newId(_ v: UInt32) { append32(v) }

    package mutating func string(_ s: String) {
        let utf8 = Array(s.utf8)
        let len = utf8.count + 1  // wayland string length includes the NUL
        append32(UInt32(len))
        bytes.append(contentsOf: utf8)
        bytes.append(0)
        let pad = (4 - (len % 4)) % 4
        for _ in 0..<pad { bytes.append(0) }
    }

    package mutating func array(_ data: [UInt8]) {
        append32(UInt32(data.count))
        bytes.append(contentsOf: data)
        let pad = (4 - (data.count % 4)) % 4
        for _ in 0..<pad { bytes.append(0) }
    }

    /// Frame one request: object id, then `(size << 16) | opcode`, then the
    /// payload built by `build`. Appends to the running stream so a fixture can
    /// queue several requests and send them in one write.
    package mutating func message(
        object: UInt32, opcode: UInt16, _ build: (inout WireBuilder) -> Void
    ) {
        var payload = WireBuilder()
        build(&payload)
        let size = UInt32(8 + payload.bytes.count)
        append32(object)
        append32((size << 16) | UInt32(opcode))
        bytes.append(contentsOf: payload.bytes)
    }

    package mutating func request<Opcode: WaylandRequestOpcode>(
        object: UInt32,
        opcode: Opcode,
        _ build: (inout WireBuilder) -> Void
    ) {
        message(object: object, opcode: opcode.rawValue, build)
    }

    private mutating func append32(_ v: UInt32) {
        bytes.append(UInt8(v & 0xff))
        bytes.append(UInt8((v >> 8) & 0xff))
        bytes.append(UInt8((v >> 16) & 0xff))
        bytes.append(UInt8((v >> 24) & 0xff))
    }
}

/// One decoded event message read off the client socket. `body` is the argument
/// payload after the 8-byte header; accessors read individual args by offset.
package struct WireMessage {
    package let objectId: UInt32
    package let opcode: UInt16
    package let body: [UInt8]

    package func u32(_ offset: Int) -> UInt32 {
        UInt32(body[offset]) | (UInt32(body[offset + 1]) << 8)
            | (UInt32(body[offset + 2]) << 16) | (UInt32(body[offset + 3]) << 24)
    }
    package func i32(_ offset: Int) -> Int32 { Int32(bitPattern: u32(offset)) }

    package func string(_ offset: Int) -> String? {
        let len = Int(u32(offset))
        guard len > 0, offset + 4 + len <= body.count else { return nil }
        let chars = body[(offset + 4)..<(offset + 4 + len - 1)]  // drop trailing NUL
        return String(decoding: chars, as: UTF8.self)
    }

    /// Split a byte stream into messages by their framed size.
    package static func parse(_ bytes: inout [UInt8]) -> [WireMessage] {
        func word(_ o: Int) -> UInt32 {
            UInt32(bytes[o]) | (UInt32(bytes[o + 1]) << 8)
                | (UInt32(bytes[o + 2]) << 16) | (UInt32(bytes[o + 3]) << 24)
        }
        var out: [WireMessage] = []
        var off = 0
        while off + 8 <= bytes.count {
            let objectId = word(off)
            let sizeOpcode = word(off + 4)
            let size = Int(sizeOpcode >> 16)
            let opcode = UInt16(sizeOpcode & 0xffff)
            if size < 8 || off + size > bytes.count { break }
            out.append(
                WireMessage(
                    objectId: objectId, opcode: opcode,
                    body: Array(bytes[(off + 8)..<(off + size)])
                ))
            off += size
        }
        bytes.removeFirst(off)
        return out
    }

    /// First message matching object id and opcode, or nil.
    package static func first(_ messages: [WireMessage], object: UInt32, opcode: UInt16)
        -> WireMessage?
    {
        messages.first { $0.objectId == object && $0.opcode == opcode }
    }

    package static func first<Opcode: WaylandEventOpcode>(
        _ messages: [WireMessage],
        object: UInt32,
        event: Opcode
    ) -> WireMessage? {
        first(messages, object: object, opcode: event.rawValue)
    }

    /// Byte offset of the argument following a 32-bit-padded string starting at
    /// `offset` — for stepping past a string to the next wire argument.
    package func afterString(_ offset: Int) -> Int {
        let len = Int(u32(offset))
        let padded = ((len + 3) / 4) * 4
        return offset + 4 + padded
    }

    /// Decode a wl_registry.global event body: name(uint), interface(string),
    /// version(uint). Nil for a registry's other event, `global_remove`.
    package func registryGlobal() -> (name: UInt32, interface: String, version: UInt32)? {
        guard opcode == 0, let iface = string(4) else { return nil }
        let versionOffset = afterString(4)
        guard versionOffset + 4 <= body.count else { return nil }
        return (u32(0), iface, u32(versionOffset))
    }
}

@MainActor
package final class WaylandTestClient: WaylandSocketPeer {
    private let display: WaylandDisplay

    package convenience init?(display: WaylandDisplay) {
        self.init(display: display) { serverEndpoint in
            display.adoptClient(fd: serverEndpoint) != nil
        }
    }

    package init?(
        display: WaylandDisplay,
        adoptServerEndpoint: (consuming WaylandOwnedFileDescriptor) -> Bool
    ) {
        var sv: [Int32] = [0, 0]
        guard
            unsafe socketpair(
                AF_UNIX, Int32(SOCK_STREAM.rawValue) | nonblock, 0, &sv) == 0
        else {
            return nil
        }
        guard adoptServerEndpoint(WaylandOwnedFileDescriptor(sv[0])) else {
            close(sv[1])
            return nil
        }
        self.display = display
        super.init(adopting: sv[1])
    }

    /// Dispatch the server's event loop until `done` holds or `maxIters` is hit.
    package func pump(_ maxIters: Int = 32, until done: () -> Bool = { false }) {
        let deadline = ContinuousClock.now + .seconds(3)
        for _ in 0..<maxIters {
            display.dispatch()
            if done() { return }
            if maxIters == 32 {
                while display.hasPendingStorage && ContinuousClock.now < deadline {
                    usleep(100)
                    display.dispatch()
                    if done() { return }
                }
            }
        }
    }

    /// Dispatch until no storage work is pending. The worker can be the last
    /// to let go of its reservation, which then returns on the main actor:
    /// only a wait that gives the actor up sees it.
    package func settleStorage() async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while display.hasPendingStorage && ContinuousClock.now < deadline {
            display.dispatch()
            try await Task.sleep(for: .microseconds(100))
        }
    }

    /// Descriptors can precede their event. Preserve their stream order
    /// separately and let tests consume them according to the event schema.
    ///
    /// A flush ends with its turn, which can pass before the first write when
    /// the machine takes the processor away. The server then sends the rest
    /// on later turns, so take several.
    package func receiveEvents() throws -> (messages: [WireMessage], rights: [OwnedTestFD]) {
        for _ in 0..<32 {
            display.flushClients()
            if !display.hasUnsentOutput { break }
        }
        return try readAvailable()
    }

    /// Destroy this client's server-side state now, while the caller still has
    /// its graph. Closing the descriptor is what the server notices; the
    /// dispatch is what makes it act on it.
    package func destroy() {
        closeEndpoint()
        display.dispatch()
    }

}

/// The client half of a socketpair or a connection to a separate test session.
@MainActor
package class WaylandSocketPeer {
    private let testFd: Int32
    private var pendingEvents: [UInt8] = []
    private var endpointClosed = false

    fileprivate init(adopting fd: Int32) { testFd = fd }

    package convenience init(path: String) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw WaylandWireError.systemCall("socket path", ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            for (index, byte) in path.utf8.enumerated() { unsafe bytes[index] = byte }
        }
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue) | nonblock, 0)
        guard fd >= 0 else { throw WaylandWireError.systemCall("socket", errno) }
        let connected = withUnsafePointer(to: &address) {
            unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                unsafe connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            let failure = errno
            close(fd)
            throw WaylandWireError.systemCall("connect", failure)
        }
        self.init(adopting: fd)
    }

    /// Only for a server in another process. A closed socket must end a wait.
    package func waitReadable(milliseconds: Int32) throws {
        var state = pollfd(fd: testFd, events: Int16(POLLIN), revents: 0)
        let result = unsafe poll(&state, 1, milliseconds)
        guard result >= 0 else { throw WaylandWireError.systemCall("poll", errno) }
        guard result != 0 else { throw WaylandWireError.systemCall("poll", ETIMEDOUT) }
        guard state.revents & Int16(POLLIN) != 0 else {
            throw WaylandWireError.systemCall("poll", ECONNRESET)
        }
    }

    @discardableResult
    package func send(_ builder: WireBuilder) -> Bool {
        sendFragment(builder.bytes[...])
    }

    package func sendFragment(_ bytes: ArraySlice<UInt8>) -> Bool {
        var remaining = bytes
        while !remaining.isEmpty {
            let count = remaining.withUnsafeBytes {
                unsafe Glibc.send(testFd, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL))
            }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return false }
            remaining = remaining.dropFirst(count)
        }
        return true
    }

    package func finishSending() -> Bool {
        shutdown(testFd, Int32(SHUT_WR)) == 0
    }

    /// Send a request stream with ancillary file descriptors (SCM_RIGHTS), the
    /// wire encoding for `fd` arguments such as wl_shm.create_pool's. The
    /// descriptors occupy no wire bytes; they travel in the control message, in
    /// the order the stream's `fd` arguments consume them.
    package func send(_ builder: WireBuilder, fds: OwnedTestFD...) throws {
        let bytes = builder.bytes
        guard !bytes.isEmpty else { throw WaylandWireError.emptyMessage }
        defer { withExtendedLifetime(fds) {} }
        let descriptors = fds.map(\.rawValue)
        let code = bytes.withUnsafeBytes { bytes in
            descriptors.withUnsafeBufferPointer {
                unsafe swift_wayland_test_send_fds(
                    testFd, bytes.baseAddress, bytes.count, $0.baseAddress, $0.count)
            }
        }
        guard code == 0 else { throw WaylandWireError.systemCall("sendmsg", code) }
    }

    /// Drain bytes and rights without running any server code.
    package func readAvailable() throws -> (messages: [WireMessage], rights: [OwnedTestFD]) {
        var rights: [OwnedTestFD] = []
        var bytes = [UInt8](repeating: 0, count: 8192)
        var fds = [Int32](repeating: -1, count: 28)
        while true {
            var count = 0
            var fdCount = 0
            let result = bytes.withUnsafeMutableBytes { buffer in
                fds.withUnsafeMutableBufferPointer { descriptors in
                    unsafe swift_wayland_test_receive(
                        testFd, buffer.baseAddress, buffer.count, &count,
                        descriptors.baseAddress, descriptors.count, &fdCount)
                }
            }
            if result == EAGAIN || result == ECONNRESET { break }
            guard result == 0 else { throw WaylandWireError.systemCall("recvmsg", result) }
            rights.append(contentsOf: fds.prefix(fdCount).map(OwnedTestFD.init))
            if count == 0 { break }
            pendingEvents.append(contentsOf: bytes.prefix(count))
        }
        return (WireMessage.parse(&pendingEvents), rights)
    }

    /// Whether the server closed this client's connection, discarding any
    /// events still unread.
    package func serverClosedConnection() -> Bool {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes {
                unsafe recv(testFd, $0.baseAddress, $0.count, Int32(MSG_DONTWAIT))
            }
            if count > 0 { continue }
            return count == 0 || errno == ECONNRESET
        }
    }

    isolated deinit {
        // Only this client's own descriptor. Dispatching here would let the
        // server notice the closed socket and destroy the `wl_client`, which
        // tears down every resource it owns and runs the router's destruction
        // paths -- outward work, at whatever moment ARC happens to release this
        // object, which by then may be after the graph it would call into is
        // gone. A test that wants the client destroyed calls `destroy()`.
        closeEndpoint()
    }

    fileprivate func closeEndpoint() {
        guard !endpointClosed else { return }
        endpointClosed = true
        close(testFd)
    }
}

package enum WaylandWireError: Error, CustomStringConvertible {
    case emptyMessage
    case sizeOverflow
    case systemCall(String, Int32)

    package var description: String {
        switch self {
        case .emptyMessage: "empty Wayland wire message"
        case .sizeOverflow: "Wayland SHM allocation size overflow"
        case .systemCall(let operation, let code):
            "\(operation) failed: \(unsafe String(cString: strerror(code)))"
        }
    }
}

package final class OwnedTestFD {
    package let rawValue: Int32
    package init(_ rawValue: Int32) { self.rawValue = rawValue }
    package func withDescriptor<T>(_ body: (Int32) throws -> T) rethrows -> T {
        try withExtendedLifetime(self) { try body(rawValue) }
    }
    deinit { close(rawValue) }
}
