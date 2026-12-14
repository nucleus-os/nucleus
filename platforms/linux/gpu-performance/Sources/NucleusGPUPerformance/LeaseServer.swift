// The performance lease protocol. A client connects to the service's
// socket and writes the render node it composes on, such as
// `renderD128\n`. The service answers `1\n` and holds that GPU's clock
// floor for as long as the connection stays open, or answers `0\n` and
// closes it. The floor clears when the last connection holding it closes,
// however its process ended, so a crashed compositor never leaves the
// clocks raised.

import Glibc
import NucleusGPUPerformanceC

/// Serves leases on a listening socket.
package final class LeaseServer {
    /// A request is one short line.
    private static let requestLimit = 32

    private enum Client {
        case requesting(descriptor: Int32, request: [UInt8])
        case holding(descriptor: Int32, busID: String)

        var descriptor: Int32 {
            switch self {
            case .requesting(let descriptor, _), .holding(let descriptor, _): descriptor
            }
        }
    }

    private let listener: Int32
    private let system: any LeaseSystem
    private var clients: [Client] = []
    /// The number of connections holding each floored GPU, by bus ID.
    private var holders: [String: Int] = [:]

    /// Serves on `listener`, which the server keeps open and the caller
    /// owns.
    /// A server accepting leases on `listener`, which it makes non-blocking:
    /// systemd passes a blocking socket, and the server accepts every
    /// waiting connection at once.
    package init(listener: Int32, system: any LeaseSystem) {
        self.listener = listener
        self.system = system
        _ = fcntl(listener, F_SETFL, fcntl(listener, F_GETFL) | O_NONBLOCK)
    }

    deinit {
        for client in clients { close(client.descriptor) }
    }

    /// The bus IDs of the GPUs whose floors are held.
    package var flooredBusIDs: [String] { holders.keys.sorted() }

    /// Whether no client is connected.
    package var isIdle: Bool { clients.isEmpty }

    /// Wait up to `timeoutMilliseconds` for connections and requests, or
    /// for `stop` to turn readable, and serve them. Returns false once
    /// `stop` is readable.
    package func step(timeoutMilliseconds: Int32, stop: Int32 = -1) -> Bool {
        var entries = [pollfd(fd: listener, events: Int16(POLLIN), revents: 0)]
        for client in clients {
            entries.append(pollfd(fd: client.descriptor, events: Int16(POLLIN), revents: 0))
        }
        if stop >= 0 { entries.append(pollfd(fd: stop, events: Int16(POLLIN), revents: 0)) }
        let ready = entries.withUnsafeMutableBufferPointer {
            unsafe poll($0.baseAddress, nfds_t($0.count), timeoutMilliseconds)
        }
        guard ready > 0 else { return true }
        if stop >= 0, entries[entries.count - 1].revents != 0 { return false }
        let served = clients
        clients = []
        for (index, client) in served.enumerated() {
            if entries[index + 1].revents == 0 {
                clients.append(client)
            } else if let next = serve(client) {
                clients.append(next)
            }
        }
        if entries[0].revents & Int16(POLLIN) != 0 { accept() }
        return true
    }

    /// Clear every floor and drop every client.
    package func releaseAll() {
        for client in clients {
            close(client.descriptor)
        }
        clients = []
        for busID in flooredBusIDs { system.clearFloor(busID: busID) }
        holders = [:]
    }

    private func accept() {
        while true {
            let descriptor = nucleus_accept(listener)
            guard descriptor >= 0 else { return }
            clients.append(.requesting(descriptor: descriptor, request: []))
        }
    }

    /// Read what `client` sent: the rest of its request, or, once it holds
    /// a lease, its end. Nil once the client is gone.
    private func serve(_ client: Client) -> Client? {
        var buffer = [UInt8](repeating: 0, count: Self.requestLimit)
        let count = buffer.withUnsafeMutableBytes {
            unsafe read(client.descriptor, $0.baseAddress, $0.count)
        }
        if count < 0, errno == EAGAIN || errno == EINTR { return client }
        switch client {
        case .holding(let descriptor, let busID):
            // A holder sends nothing more, so anything readable is its end.
            close(descriptor)
            release(busID)
            return nil
        case .requesting(let descriptor, var request):
            guard count > 0 else {
                close(descriptor)
                return nil
            }
            request += buffer[..<count]
            guard let end = request.firstIndex(of: UInt8(ascii: "\n")) else {
                if request.count >= Self.requestLimit {
                    close(descriptor)
                    return nil
                }
                return .requesting(descriptor: descriptor, request: request)
            }
            let renderNode = String(decoding: request[..<end], as: UTF8.self)
            guard end == request.count - 1, let busID = grant(descriptor, renderNode) else {
                reply(descriptor, granted: false)
                close(descriptor)
                return nil
            }
            reply(descriptor, granted: true)
            return .holding(descriptor: descriptor, busID: busID)
        }
    }

    /// Hold the floor of the GPU `renderNode` names for the peer of
    /// `descriptor`, returning its bus ID, or nil when refused.
    private func grant(_ descriptor: Int32, _ renderNode: String) -> String? {
        guard Self.isRenderNode(renderNode) else { return nil }
        let uid = nucleus_peer_uid(descriptor)
        guard uid >= 0, let device = system.device(renderNode: renderNode) else {
            system.log("refused a lease on \(renderNode): no floor applies to it")
            return nil
        }
        guard system.userIsActive(uid: UInt32(uid), onSeat: device.seat) else {
            system.log(
                "refused a lease on \(renderNode) to user \(uid): not active on \(device.seat)")
            return nil
        }
        if holders[device.busID, default: 0] == 0 {
            guard system.setFloor(on: device) else {
                system.log("could not floor \(device.busID)")
                return nil
            }
            system.log(
                "floored \(device.busID) at \(device.floor.graphicsMHz) MHz graphics, \(device.floor.memoryMHz) MHz memory"
            )
        }
        holders[device.busID, default: 0] += 1
        return device.busID
    }

    private func release(_ busID: String) {
        let remaining = holders[busID, default: 1] - 1
        if remaining > 0 {
            holders[busID] = remaining
            return
        }
        holders[busID] = nil
        system.clearFloor(busID: busID)
        system.log("cleared the floor of \(busID)")
    }

    private func reply(_ descriptor: Int32, granted: Bool) {
        var answer: [UInt8] = granted ? [UInt8(ascii: "1"), 10] : [UInt8(ascii: "0"), 10]
        _ = answer.withUnsafeMutableBytes {
            unsafe send(descriptor, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL))
        }
    }

    /// Whether `name` is a DRM render node's name: `renderD` and a number.
    package static func isRenderNode(_ name: String) -> Bool {
        guard name.hasPrefix("renderD") else { return false }
        let number = name.dropFirst("renderD".count)
        return !number.isEmpty && number.count <= 4
            && number.allSatisfy { $0.isASCII && $0.isNumber }
    }
}
