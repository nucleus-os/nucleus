import Glibc
import IPCTransportC
import SessionTestSupport
import Testing
import WaylandTestSupport

/// A panel of one color in the bottom left corner of the screen, above every window. It
/// draws once.
@MainActor
final class LayerPanel {
    private static let size = (width: 320, height: 180)

    private let peer: WaylandSocketPeer
    private let memory: OwnedTestFD
    private var globals: [(name: UInt32, interface: String, version: UInt32)] = []
    private var answered = false
    private var configured = false
    private let registry: UInt32 = 2
    private let sync: UInt32 = 3
    private let role: UInt32 = 9

    /// `color` is premultiplied, alpha first.
    init(_ session: TestSession, color: UInt32) throws {
        peer = try WaylandSocketPeer(path: session.runtimeDirectory + "/wayland-0")
        let fd = unsafe nucleus_ipc_memfd("nucleus-layer-panel")
        guard fd >= 0 else { throw WaylandWireError.systemCall("memfd_create", errno) }
        memory = OwnedTestFD(fd)
        let pixels = [UInt32](repeating: color, count: Self.size.width * Self.size.height)
        let written = pixels.withUnsafeBytes { unsafe pwrite(fd, $0.baseAddress, $0.count, 0) }
        try #require(written == pixels.count * 4)

        var start = WireBuilder()
        start.message(object: 1, opcode: 1) { $0.newId(registry) }
        start.message(object: 1, opcode: 0) { $0.newId(sync) }
        try send(start)
        try serve { answered }

        let compositor: UInt32 = 4
        let shm: UInt32 = 5
        let layerShell: UInt32 = 6
        let surface: UInt32 = 7
        let pool: UInt32 = 8
        let buffer: UInt32 = 10
        var setup = WireBuilder()
        for (interface, id) in [
            ("wl_compositor", compositor), ("wl_shm", shm), ("zwlr_layer_shell_v1", layerShell),
        ] {
            let global = try #require(globals.first { $0.interface == interface })
            setup.message(object: registry, opcode: 0) {
                $0.uint(global.name)
                $0.string(interface)
                $0.uint(min(global.version, 4))
                $0.newId(id)
            }
        }
        setup.message(object: compositor, opcode: 0) { $0.newId(surface) }
        setup.message(object: shm, opcode: 0) {
            $0.newId(pool)
            $0.int(Int32(written))
        }
        setup.message(object: layerShell, opcode: 0) {
            $0.newId(role)
            $0.object(surface)
            $0.object(0)
            $0.uint(3)  // the overlay layer
            $0.string("panel")
        }
        setup.message(object: role, opcode: 0) {
            $0.uint(UInt32(Self.size.width))
            $0.uint(UInt32(Self.size.height))
        }
        setup.message(object: role, opcode: 1) { $0.uint(6) }  // bottom left
        setup.message(object: surface, opcode: 6) { _ in }
        try peer.send(setup, fds: memory)
        try serve { configured }

        var draw = WireBuilder()
        draw.message(object: pool, opcode: 0) {
            $0.newId(buffer)
            $0.int(0)
            $0.int(Int32(Self.size.width))
            $0.int(Int32(Self.size.height))
            $0.int(Int32(Self.size.width * 4))
            $0.uint(0)  // ARGB8888
        }
        draw.message(object: surface, opcode: 1) {
            $0.object(buffer)
            $0.int(0)
            $0.int(0)
        }
        draw.message(object: surface, opcode: 6) { _ in }
        try send(draw)
    }

    private func send(_ requests: WireBuilder) throws {
        guard peer.send(requests) else { throw TestSessionFailure("Wayland peer send failed") }
    }

    private func serve(until done: () -> Bool) throws {
        let end = monotonicNS() + 10_000_000_000
        while !done() {
            let now = monotonicNS()
            guard now < end else { throw TestSessionFailure("the panel was never configured") }
            try peer.waitReadable(milliseconds: Int32((end - now + 999_999) / 1_000_000))
            for message in try peer.readAvailable().messages { try handle(message) }
        }
    }

    private func handle(_ message: WireMessage) throws {
        switch (message.objectId, message.opcode) {
        case (1, 0):
            throw TestSessionFailure(
                "Wayland error \(message.u32(0)).\(message.u32(4)) \(message.string(8) ?? "")")
        case (registry, 0):
            if let global = message.registryGlobal() { globals.append(global) }
        case (sync, 0):
            answered = true
        case (role, 0):
            var acknowledge = WireBuilder()
            acknowledge.message(object: role, opcode: 6) { $0.uint(message.u32(0)) }
            try send(acknowledge)
            configured = true
        case (role, 1):
            throw TestSessionFailure("the session closed the panel")
        default: break
        }
    }
}
