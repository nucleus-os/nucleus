// A lease on the GPU performance service, held while someone uses the
// desktop. A GPU idles at clocks too low to compose the first frames of
// motion in time, and some drivers raise them only through a privileged
// control, so the compositor asks the service to hold a floor under them
// from the first input after a quiet stretch, which precedes every motion it
// animates, until input has been quiet for the hold time. Clients' own
// redraws, such as a blinking cursor, do not hold it: the driver raises its
// clocks for sustained work by itself.
//
// The lease is the connection: closing it, or the compositor dying,
// releases it. A machine without the service, or a GPU the service refuses,
// stops the compositor asking for the rest of the session.

import Glibc

package final class GPUPerformanceLease {
    /// Where the service listens.
    package static let servicePath = "/run/nucleus/gpu-performance.sock"
    /// How long the lease outlasts the last input.
    package static let holdNs: UInt64 = 5_000_000_000

    private let renderNode: String
    private let socketPath: String
    private let holdNs: UInt64
    private var connection: Int32 = -1
    private var lastInputNs: UInt64 = 0
    /// Whether the service is there and leases this GPU.
    private var available = true

    /// A holder for the GPU whose render node is `renderNode`, such as
    /// `renderD128`.
    package init(
        renderNode: String, socketPath: String = servicePath, holdNs: UInt64 = holdNs
    ) {
        self.renderNode = renderNode
        self.socketPath = socketPath
        self.holdNs = holdNs
    }

    deinit {
        if connection >= 0 { close(connection) }
    }

    /// Whether a lease is open.
    package var isHeld: Bool { connection >= 0 }

    /// When the lease lapses unless more input arrives.
    package var releaseDeadlineNs: UInt64? {
        connection >= 0 ? lastInputNs &+ holdNs : nil
    }

    /// Input arrived: hold the lease from now for the hold time.
    package func noteInput(nowNs: UInt64) {
        lastInputNs = nowNs
        if connection < 0, available { open() }
    }

    /// Read the service's answer, and release the lease once input has been
    /// quiet for the hold time.
    package func update(nowNs: UInt64) {
        guard connection >= 0 else { return }
        var answer: UInt8 = 0
        let count = unsafe recv(connection, &answer, 1, Int32(MSG_DONTWAIT))
        if count == 1, answer == UInt8(ascii: "0") {
            // Refused: the service floors no clock of this GPU.
            available = false
            release()
            return
        }
        if count == 0 {
            // The service ended; the next input asks again.
            release()
            return
        }
        if nowNs >= lastInputNs &+ holdNs { release() }
    }

    private func open() {
        let descriptor = socket(
            AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_NONBLOCK.rawValue | SOCK_CLOEXEC.rawValue),
            0)
        guard descriptor >= 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socketPath.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(descriptor)
            available = false
            return
        }
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            for (index, byte) in path.enumerated() { unsafe bytes[index] = byte }
        }
        let connected = withUnsafePointer(to: &address) {
            unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                unsafe connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            let failure = errno
            close(descriptor)
            // No service on this machine; a full backlog asks again later.
            if failure != EAGAIN { available = false }
            return
        }
        var request = Array((renderNode + "\n").utf8)
        let sent = request.withUnsafeMutableBytes {
            unsafe send(descriptor, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL))
        }
        guard sent == request.count else {
            close(descriptor)
            return
        }
        connection = descriptor
    }

    private func release() {
        close(connection)
        connection = -1
    }
}
