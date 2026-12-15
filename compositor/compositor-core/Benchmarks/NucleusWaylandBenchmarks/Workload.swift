import Glibc
import NucleusBenchmarkSupport
import NucleusCompositorServer
import NucleusCompositorWindowManager
import WaylandServer
import WaylandTestSupport

@testable import NucleusCompositorWaylandRuntime

extension WaylandShmSnapshot {
    func matches(_ expected: [UInt8]) -> Bool {
        withPixels { bytes in
            guard bytes.count == expected.count, !expected.isEmpty else { return false }
            // Both nonempty buffers remain borrowed for the full comparison.
            return bytes.withUnsafeBufferPointer { actual in
                expected.withUnsafeBytes { reference in
                    unsafe memcmp(actual.baseAddress!, reference.baseAddress!, reference.count) == 0
                }
            }
        }
    }
}

enum Workload: String, CaseIterable, Codable {
    case sync, churn, input, descriptors, registries, shmImport, screencopy

    /// IDs 1...10 are permanent for the measured connection. Each batch
    /// waits for delete_id before reusing a transient ID.
    func requests() -> WireBuilder {
        var b = WireBuilder()
        switch self {
        case .sync:
            b.message(object: 1, opcode: 0) { $0.newId(11) }
        case .churn:
            for id in UInt32(11)..<43 {
                b.message(object: 3, opcode: 1) { $0.newId(id) }
            }
            for id in UInt32(11)..<43 {
                b.message(object: id, opcode: 0) { _ in }
            }
            // Sync marks the end of the ordered deletion burst.
            b.message(object: 1, opcode: 0) { $0.newId(43) }
        case .input:
            b.message(object: 8, opcode: 2) {
                $0.int(0)
                $0.int(0)
                $0.int(16)
                $0.int(16)
            }
            b.message(object: 8, opcode: 6) { _ in }
        case .descriptors:
            b.message(object: 4, opcode: 0) {
                $0.newId(11)
                $0.int(4096)
            }
            b.message(object: 11, opcode: 1) { _ in }
            b.message(object: 1, opcode: 0) { $0.newId(12) }
        case .registries:
            for id in UInt32(2)..<18 {
                b.message(object: 1, opcode: 1) { $0.newId(id) }
            }
        case .shmImport:
            b.message(object: 8, opcode: 1) {
                $0.object(11)
                $0.int(0)
                $0.int(0)
            }
            b.message(object: 8, opcode: 6) { _ in }
        case .screencopy:
            b.message(object: 7, opcode: 0) {
                $0.newId(12)
                $0.int(0)
                $0.object(6)
            }
            b.message(object: 12, opcode: 0) { $0.object(11) }
        }
        return b
    }
}

@MainActor
final class Server {
    let router: NucleusWaylandRouter
    let compositor: WlCompositor
    let seat: WlSeat
    let transfer: PixelTransfer
    let memory: OwnedTestFD

    init(width: Int, height: Int) throws {
        guard let router = NucleusWaylandRouter() else {
            throw BenchmarkFailure.semantic("display")
        }
        self.router = router
        let server = NucleusCompositorServer()
        let model = RouterModel(server: server, windowManager: WindowManager(server: server))
        compositor = WlCompositor(scheduling: SurfaceScheduling(model))
        compositor.register(in: router)
        transfer = PixelTransfer(compositor: compositor, width: width, height: height)
        compositor.sceneDelegate = transfer
        seat = WlSeat(inputState: model, display: router.display)
        seat.updateCapabilities(pointer: true, keyboard: false, touch: false)
        seat.register(in: router)
        var mode = DisplayMode()
        mode.pixelWidth = UInt32(transfer.width)
        mode.pixelHeight = UInt32(transfer.height)
        mode.refreshMhz = 60_000
        let output = WlOutput(state: OutputState(id: 1, name: "DP-1", mode: mode))
        guard output.register(in: router) else { throw BenchmarkFailure.semantic("output") }
        let capture = ScreencopyManager()
        capture.delegate = transfer
        capture.register(in: router)
        let fd = unsafe memfd_create("wayland-benchmark", 0)
        guard fd >= 0 else { throw WaylandWireError.systemCall("memfd_create", errno) }
        memory = OwnedTestFD(fd)
        guard ftruncate(fd, off_t(transfer.byteCount)) == 0 else {
            throw WaylandWireError.systemCall("ftruncate", errno)
        }
        // Include the scheduler's persistent worker wake descriptor in the
        // steady-state baseline before checking each peer for leaks.
        let warmup = try connect()
        _ = try prepare(warmup, for: .sync)
        warmup.destroy()
    }

    isolated deinit { router.display.destroyClients() }

    // Populate every page outside the timed region. Poison the capture
    // destination before each trial so a skipped write cannot pass validation.
    func preparePixels(for workload: Workload) throws {
        guard workload == .shmImport || workload == .screencopy else { return }
        let bytes =
            workload == .shmImport
            ? transfer.pattern
            : [UInt8](repeating: 0, count: transfer.byteCount)
        let count = bytes.withUnsafeBytes {
            unsafe pwrite(memory.rawValue, $0.baseAddress, $0.count, 0)
        }
        guard count == bytes.count else { throw BenchmarkFailure.semantic("populate SHM") }
    }

    func verifyPixels(for workload: Workload) throws {
        if workload == .shmImport {
            defer { transfer.image = nil }
            guard transfer.image?.matches(transfer.pattern) == true else {
                throw BenchmarkFailure.semantic("imported pixels")
            }
        }
        guard workload == .screencopy else { return }
        var bytes = [UInt8](repeating: 0, count: transfer.byteCount)
        let count = bytes.withUnsafeMutableBytes {
            unsafe pread(memory.rawValue, $0.baseAddress, $0.count, 0)
        }
        guard count == bytes.count, bytes == transfer.pattern else {
            throw BenchmarkFailure.semantic("captured pixels")
        }
    }

    func connect() throws -> WaylandTestClient {
        guard let peer = WaylandTestClient(display: router.display) else {
            throw BenchmarkFailure.semantic("client")
        }
        return peer
    }

    func prepare(_ peer: WaylandTestClient, for workload: Workload) throws -> WlSurface {
        var registry = WireBuilder()
        registry.message(object: 1, opcode: 1) { $0.newId(2) }
        guard peer.send(registry) else { throw BenchmarkFailure.semantic("registry request") }
        peer.pump()
        let globals = try peer.receiveEvents().messages.compactMap { $0.registryGlobal() }
        var setup = WireBuilder()
        let interfaces = [
            "wl_compositor", "wl_shm", "wl_seat", "wl_output", "zwlr_screencopy_manager_v1",
        ]
        for (index, interface) in interfaces.enumerated() {
            guard let global = globals.first(where: { $0.interface == interface }) else {
                throw BenchmarkFailure.semantic(interface)
            }
            setup.message(object: 2, opcode: 0) {
                $0.uint(global.name)
                $0.string(interface)
                $0.uint(global.version)
                $0.newId(UInt32(index + 3))
            }
        }
        setup.message(object: 3, opcode: 0) { $0.newId(8) }
        setup.message(object: 5, opcode: 0) { $0.newId(9) }
        setup.message(object: 4, opcode: 0) {
            $0.newId(10)
            $0.int(Int32(transfer.byteCount))
        }
        if workload == .shmImport || workload == .screencopy {
            setup.message(object: 10, opcode: 0) {
                $0.newId(11)
                $0.int(0)
                $0.int(Int32(transfer.width))
                $0.int(Int32(transfer.height))
                $0.int(Int32(transfer.stride))
                $0.uint(1)
            }
        }
        try peer.send(setup, fds: memory)
        peer.pump()
        guard let id = compositor.liveSurfaceIDs.first, let surface = compositor.surface(id: id)
        else {
            throw BenchmarkFailure.semantic("surface")
        }
        _ = seat.pointerEnter(surface, surfaceX: 0, surfaceY: 0)
        let events = try peer.receiveEvents().messages
        guard WireMessage.first(events, object: 9, opcode: 0) != nil,
            WireMessage.first(events, object: 1, opcode: 0) == nil
        else { throw BenchmarkFailure.semantic("initial state") }
        return surface
    }
}
