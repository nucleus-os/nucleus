import Glibc
import IPCTransportC
import SessionTestSupport
import Testing
import WaylandTestSupport

/// A panel in the bottom left corner of the screen, above every window or
/// below them all.
@MainActor
final class LayerPanel {
    static let size = (width: 320, height: 180)
    private static let drawings = 9

    /// Where a panel lies, as `zwlr_layer_shell_v1.layer` numbers it.
    enum Layer: UInt32 { case bottom = 1, overlay = 3 }

    private let size: (width: Int, height: Int)
    private let peer: WaylandSocketPeer
    private let memory: OwnedTestFD
    private var globals: [(name: UInt32, interface: String, version: UInt32)] = []
    private var answered = false
    private var configured = false
    private let registry: UInt32 = 2
    private let sync: UInt32 = 3
    private let surface: UInt32 = 7
    private let pool: UInt32 = 8
    private let role: UInt32 = 9
    /// The next object's identity. The protocol wants them in order.
    private var next: UInt32 = 10
    private var drawn = 0
    private var pointer: UInt32?
    /// The serial of the pointer's last arrival over the panel.
    private var entered: UInt32?
    private var copy: Copy?

    /// A copy of the screen on its way.
    private struct Copy {
        let frame: UInt32
        var format: (code: UInt32, width: Int, height: Int, stride: Int)?
        var isReady = false
    }

    /// A panel of one color, which is premultiplied, alpha first.
    convenience init(
        _ session: TestSession, color: UInt32, size: (width: Int, height: Int) = LayerPanel.size,
        layer: Layer = .overlay
    ) throws {
        try self.init(session, size: size, layer: layer)
        try draw([UInt32](repeating: color, count: size.width * size.height))
    }

    /// A panel that has yet to draw.
    init(
        _ session: TestSession, size: (width: Int, height: Int) = LayerPanel.size,
        layer: Layer = .overlay
    ) throws {
        self.size = size
        peer = try WaylandSocketPeer(path: session.runtimeDirectory + "/wayland-0")
        let fd = unsafe bitmeadow_ipc_memfd("bitmeadow-layer-panel")
        guard fd >= 0 else { throw WaylandWireError.systemCall("memfd_create", errno) }
        memory = OwnedTestFD(fd)
        let bytes = size.width * size.height * 4 * Self.drawings
        try #require(ftruncate(fd, off_t(bytes)) == 0)

        var start = WireBuilder()
        start.message(object: 1, opcode: 1) { $0.newId(registry) }
        start.message(object: 1, opcode: 0) { $0.newId(sync) }
        try send(start)
        try serve { answered }

        let compositor: UInt32 = 4
        let shm: UInt32 = 5
        let layerShell: UInt32 = 6
        var setup = WireBuilder()
        for (interface, id) in [
            ("wl_compositor", compositor), ("wl_shm", shm), ("zwlr_layer_shell_v1", layerShell),
        ] {
            try bind(interface, as: id, in: &setup)
        }
        setup.message(object: compositor, opcode: 0) { $0.newId(surface) }
        setup.message(object: shm, opcode: 0) {
            $0.newId(pool)
            $0.int(Int32(bytes))
        }
        setup.message(object: layerShell, opcode: 0) {
            $0.newId(role)
            $0.object(surface)
            $0.object(0)
            $0.uint(layer.rawValue)
            $0.string("panel")
        }
        setup.message(object: role, opcode: 0) {
            $0.uint(UInt32(size.width))
            $0.uint(UInt32(size.height))
        }
        setup.message(object: role, opcode: 1) { $0.uint(6) }  // bottom left
        setup.message(object: surface, opcode: 6) { _ in }
        try peer.send(setup, fds: memory)
        try serve { configured }
    }

    /// Show `pixels`, which hold the panel's picture as `wl_output.transform`
    /// value `transform` stores it.
    func draw(_ pixels: [UInt32], transform: Int32 = 0) throws {
        let turned = transform % 2 == 1
        var draw = WireBuilder()
        let buffer = try store(
            pixels, width: turned ? size.height : size.width,
            height: turned ? size.width : size.height, in: &draw)
        draw.message(object: surface, opcode: 1) {
            $0.object(buffer)
            $0.int(0)
            $0.int(0)
        }
        draw.message(object: surface, opcode: 7) { $0.int(transform) }
        draw.message(object: surface, opcode: 2) {
            $0.int(0)
            $0.int(0)
            $0.int(Int32(size.width))
            $0.int(Int32(size.height))
        }
        draw.message(object: surface, opcode: 6) { _ in }
        try send(draw)
    }

    /// How a cursor's surface says that its buffer is denser than points.
    enum Density { case bufferScale, viewport }

    /// Listen to the pointer, so the panel can choose its cursor.
    func takePointer() throws {
        let (seat, pointer) = (next, next + 1)
        next += 2
        var take = WireBuilder()
        try bind("wl_seat", as: seat, in: &take)
        take.message(object: seat, opcode: 0) { $0.newId(pointer) }
        self.pointer = pointer
        try send(take)
    }

    /// Show a square cursor of one color once the pointer is over the panel:
    /// `side` pixels, `scale` of them to a point, its hot spot in points.
    func showCursor(
        _ color: UInt32, side: Int, scale: Int, hotSpot: (x: Int32, y: Int32), by density: Density
    ) throws {
        try serve { entered != nil }
        let serial = try #require(entered)
        let pointer = try #require(pointer)
        var show = WireBuilder()
        let cursor = next
        next += 1
        show.message(object: 4, opcode: 0) { $0.newId(cursor) }
        let buffer = try store(
            [UInt32](repeating: color, count: side * side), width: side, height: side, in: &show)
        switch density {
        case .bufferScale:
            show.message(object: cursor, opcode: 8) { $0.int(Int32(scale)) }
        case .viewport:
            let (viewporter, viewport) = (next, next + 1)
            next += 2
            try bind("wp_viewporter", as: viewporter, in: &show)
            show.message(object: viewporter, opcode: 1) {
                $0.newId(viewport)
                $0.object(cursor)
            }
            show.message(object: viewport, opcode: 2) {
                $0.int(Int32(side / scale))
                $0.int(Int32(side / scale))
            }
        }
        show.message(object: pointer, opcode: 0) {
            $0.uint(serial)
            $0.object(cursor)
            $0.int(hotSpot.x)
            $0.int(hotSpot.y)
        }
        show.message(object: cursor, opcode: 1) {
            $0.object(buffer)
            $0.int(0)
            $0.int(0)
        }
        show.message(object: cursor, opcode: 2) {
            $0.int(0)
            $0.int(0)
            $0.int(Int32(side))
            $0.int(Int32(side))
        }
        show.message(object: cursor, opcode: 6) { _ in }
        try send(show)
    }

    /// The first output as a screenshot tool copies it, with or without the
    /// cursor: all of it, or a region in points.
    func screenshot(
        withCursor: Bool, region: (x: Int, y: Int, width: Int, height: Int)? = nil
    ) throws -> TestCapture {
        let (output, manager, frame) = (next, next + 1, next + 2)
        next += 3
        copy = Copy(frame: frame)
        var ask = WireBuilder()
        try bind("wl_output", as: output, in: &ask)
        // The first version names one shared-memory format and no more.
        try bind("zwlr_screencopy_manager_v1", as: manager, version: 1, in: &ask)
        ask.message(object: manager, opcode: region == nil ? 0 : 1) {
            $0.newId(frame)
            $0.int(withCursor ? 1 : 0)
            $0.object(output)
            if let region {
                $0.int(Int32(region.x))
                $0.int(Int32(region.y))
                $0.int(Int32(region.width))
                $0.int(Int32(region.height))
            }
        }
        try send(ask)
        try serve { copy?.format != nil }
        let format = try #require(copy?.format)

        let bytes = format.stride * format.height
        let fd = unsafe bitmeadow_ipc_memfd("bitmeadow-screenshot")
        guard fd >= 0 else { throw WaylandWireError.systemCall("memfd_create", errno) }
        let memory = OwnedTestFD(fd)
        try #require(ftruncate(fd, off_t(bytes)) == 0)
        let (pool, buffer) = (next, next + 1)
        next += 2
        var fill = WireBuilder()
        fill.message(object: 5, opcode: 0) {
            $0.newId(pool)
            $0.int(Int32(bytes))
        }
        fill.message(object: pool, opcode: 0) {
            $0.newId(buffer)
            $0.int(0)
            $0.int(Int32(format.width))
            $0.int(Int32(format.height))
            $0.int(Int32(format.stride))
            $0.uint(format.code)
        }
        fill.message(object: frame, opcode: 0) { $0.object(buffer) }
        try peer.send(fill, fds: memory)
        try serve { copy?.isReady == true }
        var pixels = [UInt8](repeating: 0, count: bytes)
        let count = pixels.withUnsafeMutableBytes {
            unsafe pread(fd, $0.baseAddress, $0.count, 0)
        }
        try #require(count == bytes)
        return TestCapture(
            width: format.width, height: format.height, stride: format.stride, pixels: pixels)
    }

    /// Bind the first global of `interface`.
    private func bind(
        _ interface: String, as id: UInt32, version: UInt32 = 4, in requests: inout WireBuilder
    ) throws {
        let global = try #require(globals.first { $0.interface == interface })
        requests.message(object: registry, opcode: 0) {
            $0.uint(global.name)
            $0.string(interface)
            $0.uint(min(global.version, version))
            $0.newId(id)
        }
    }

    /// Write `pixels` where no drawing has been, and make a buffer of them.
    private func store(
        _ pixels: [UInt32], width: Int, height: Int, in requests: inout WireBuilder
    ) throws -> UInt32 {
        let room = size.width * size.height
        try #require(drawn < Self.drawings && pixels.count <= room)
        let offset = room * 4 * drawn
        let written = pixels.withUnsafeBytes {
            unsafe pwrite(memory.rawValue, $0.baseAddress, $0.count, off_t(offset))
        }
        try #require(written == pixels.count * 4)
        let buffer = next
        next += 1
        drawn += 1
        requests.message(object: pool, opcode: 0) {
            $0.newId(buffer)
            $0.int(Int32(offset))
            $0.int(Int32(width))
            $0.int(Int32(height))
            $0.int(Int32(width * 4))
            $0.uint(0)  // ARGB8888
        }
        return buffer
    }

    private func send(_ requests: WireBuilder) throws {
        guard peer.send(requests) else { throw TestSessionFailure("Wayland peer send failed") }
    }

    private func serve(until done: () -> Bool) throws {
        let end = monotonicNS() + 10_000_000_000
        while !done() {
            let now = monotonicNS()
            guard now < end else {
                throw TestSessionFailure("the session never answered the panel")
            }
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
        case (pointer, 0):
            entered = message.u32(0)
        case (copy?.frame, 0):
            copy?.format = (
                message.u32(0), Int(message.u32(4)), Int(message.u32(8)), Int(message.u32(12))
            )
        case (copy?.frame, 2):
            copy?.isReady = true
        case (copy?.frame, 3):
            throw TestSessionFailure("the session refused a screenshot")
        default: break
        }
    }
}
