// Reusable in-process Wayland test client: the parity-fixture gate. It drives a
// libwayland-backed server over a socketpair (the server side becomes a wl_client
// on the display; no libwayland-client is linked), builds raw request wire bytes,
// pumps the server's event loop, and decodes the events the server flushes back.
//
// Fixtures built on this assert OBSERVABLE protocol behaviour at the wire level,
// independent of how the server is implemented.

import Glibc
import Testing
import WaylandProtocolTypes
import WaylandServer
import WaylandServerC
import WaylandWireTestC

@testable import NucleusCompositorWaylandRuntime

// SOCK_NONBLOCK == O_NONBLOCK on Linux; OR'd into socketpair's type so reads on
// the test side never block when the server has no more to say.
private let nonblock: Int32 = 0o4000

/// Builds Wayland wire bytes for the client→server direction. Argument order and
/// types are the fixture's responsibility (it knows the protocol); this only
/// handles framing, little-endian words, and 32-bit string/array padding.
struct WireBuilder {
    private(set) var bytes: [UInt8] = []

    mutating func uint(_ v: UInt32) { append32(v) }
    mutating func int(_ v: Int32) { append32(UInt32(bitPattern: v)) }
    mutating func object(_ v: UInt32) { append32(v) }
    mutating func newId(_ v: UInt32) { append32(v) }

    mutating func string(_ s: String) {
        let utf8 = Array(s.utf8)
        let len = utf8.count + 1  // wayland string length includes the NUL
        append32(UInt32(len))
        bytes.append(contentsOf: utf8)
        bytes.append(0)
        let pad = (4 - (len % 4)) % 4
        for _ in 0..<pad { bytes.append(0) }
    }

    mutating func array(_ data: [UInt8]) {
        append32(UInt32(data.count))
        bytes.append(contentsOf: data)
        let pad = (4 - (data.count % 4)) % 4
        for _ in 0..<pad { bytes.append(0) }
    }

    /// Frame one request: object id, then `(size << 16) | opcode`, then the
    /// payload built by `build`. Appends to the running stream so a fixture can
    /// queue several requests and send them in one write.
    mutating func message(object: UInt32, opcode: UInt16, _ build: (inout WireBuilder) -> Void) {
        var payload = WireBuilder()
        build(&payload)
        let size = UInt32(8 + payload.bytes.count)
        append32(object)
        append32((size << 16) | UInt32(opcode))
        bytes.append(contentsOf: payload.bytes)
    }

    mutating func request<Opcode: WaylandRequestOpcode>(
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
struct WireMessage {
    let objectId: UInt32
    let opcode: UInt16
    let body: [UInt8]

    func u32(_ offset: Int) -> UInt32 {
        UInt32(body[offset]) | (UInt32(body[offset + 1]) << 8)
            | (UInt32(body[offset + 2]) << 16) | (UInt32(body[offset + 3]) << 24)
    }
    func i32(_ offset: Int) -> Int32 { Int32(bitPattern: u32(offset)) }

    func string(_ offset: Int) -> String? {
        let len = Int(u32(offset))
        guard len > 0, offset + 4 + len <= body.count else { return nil }
        let chars = body[(offset + 4)..<(offset + 4 + len - 1)]  // drop trailing NUL
        return String(decoding: chars, as: UTF8.self)
    }

    /// Split a byte stream into messages by their framed size.
    static func parse(_ bytes: inout [UInt8]) -> [WireMessage] {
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
    static func first(_ messages: [WireMessage], object: UInt32, opcode: UInt16) -> WireMessage? {
        messages.first { $0.objectId == object && $0.opcode == opcode }
    }

    static func first<Opcode: WaylandEventOpcode>(
        _ messages: [WireMessage],
        object: UInt32,
        event: Opcode
    ) -> WireMessage? {
        first(messages, object: object, opcode: event.rawValue)
    }

    /// Byte offset of the argument following a 32-bit-padded string starting at
    /// `offset` — for stepping past a string to the next wire argument.
    func afterString(_ offset: Int) -> Int {
        let len = Int(u32(offset))
        let padded = ((len + 3) / 4) * 4
        return offset + 4 + padded
    }

    /// Decode a wl_registry.global event body: name(uint), interface(string),
    /// version(uint).
    func registryGlobal() -> (name: UInt32, interface: String, version: UInt32)? {
        guard let iface = string(4) else { return nil }
        let versionOffset = afterString(4)
        guard versionOffset + 4 <= body.count else { return nil }
        return (u32(0), iface, u32(versionOffset))
    }
}

@MainActor
final class WaylandTestClient {
    let display: WaylandDisplay
    private let testFd: Int32  // our end; the server end (sv[0]) is owned by wl_client
    private var pendingEvents: [UInt8] = []
    private var endpointClosed = false

    convenience init?(display: WaylandDisplay) {
        self.init(display: display) { serverEndpoint in
            unsafe display.createClient(fd: serverEndpoint) != nil
        }
    }

    init?(
        display: WaylandDisplay,
        adoptServerEndpoint: (Int32) -> Bool
    ) {
        var sv: [Int32] = [0, 0]
        guard
            unsafe socketpair(
                AF_UNIX, Int32(SOCK_STREAM.rawValue) | nonblock, 0, &sv) == 0
        else {
            return nil
        }
        guard adoptServerEndpoint(sv[0]) else {
            close(sv[0])
            close(sv[1])
            return nil
        }
        self.display = display
        self.testFd = sv[1]
    }

    @discardableResult
    func send(_ builder: WireBuilder) -> Bool {
        sendFragment(builder.bytes[...])
    }

    func sendFragment(_ bytes: ArraySlice<UInt8>) -> Bool {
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

    func finishSending() -> Bool {
        shutdown(testFd, Int32(SHUT_WR)) == 0
    }

    /// Send a request stream with ancillary file descriptors (SCM_RIGHTS), the
    /// wire encoding for `fd` arguments such as wl_shm.create_pool's. The
    /// descriptors occupy no wire bytes; they travel in the control message, in
    /// the order the stream's `fd` arguments consume them.
    func send(_ builder: WireBuilder, fds: OwnedTestFD...) throws {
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

    /// Dispatch the server's event loop until `done` holds or `maxIters` is hit.
    func pump(_ maxIters: Int = 32, until done: () -> Bool = { false }) {
        for _ in 0..<maxIters {
            display.dispatch()
            if done() { break }
        }
    }

    /// Send wl_display.get_registry and return the advertised globals parsed from
    /// the wl_registry.global events. `registryId` is the new_id minted for the
    /// registry (default 2). Consumes the registry events; later requests bind
    /// globals by the names discovered here.
    func globals(
        registryId: UInt32 = 2
    ) -> [(name: UInt32, interface: String, version: UInt32)] {
        var req = WireBuilder()
        req.message(object: 1, opcode: 1) { $0.newId(registryId) }  // wl_display.get_registry
        _ = send(req)
        pump()
        var out: [(name: UInt32, interface: String, version: UInt32)] = []
        for m in drainEvents() where m.objectId == registryId && m.opcode == 0 {
            if let g = m.registryGlobal() { out.append(g) }
        }
        return out
    }

    /// Flush server-queued events to the socket and decode everything available.
    func drainEvents() -> [WireMessage] {
        do {
            return try receiveEvents().messages
        } catch {
            Issue.record("Could not drain Wayland events: \(error)")
            return []
        }
    }

    /// Descriptors can precede their event. Preserve their stream order
    /// separately and let tests consume them according to the event schema.
    func receiveEvents() throws -> (messages: [WireMessage], rights: [OwnedTestFD]) {
        display.flushClients()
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
    func serverClosedConnection() -> Bool {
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

    /// Destroy this client's server-side state now, while the caller still has
    /// its graph. Closing the descriptor is what the server notices; the
    /// dispatch is what makes it act on it.
    func destroy() {
        closeEndpoint()
        display.dispatch()
    }

    private func closeEndpoint() {
        guard !endpointClosed else { return }
        endpointClosed = true
        close(testFd)
    }
}

enum WaylandWireError: Error, CustomStringConvertible {
    case emptyMessage
    case sizeOverflow
    case systemCall(String, Int32)

    var description: String {
        switch self {
        case .emptyMessage: "empty Wayland wire message"
        case .sizeOverflow: "Wayland SHM allocation size overflow"
        case .systemCall(let operation, let code):
            "\(operation) failed: \(unsafe String(cString: strerror(code)))"
        }
    }
}

final class OwnedTestFD {
    let rawValue: Int32
    init(_ rawValue: Int32) { self.rawValue = rawValue }
    func withDescriptor<T>(_ body: (Int32) throws -> T) rethrows -> T {
        try withExtendedLifetime(self) { try body(rawValue) }
    }
    deinit { close(rawValue) }
}
