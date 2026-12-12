import Foundation
import Glibc
import NucleusControlProtocol
import NucleusIPCTransportC
import NucleusSessionTestSupport
import Testing
import WaylandTestSupport

private func monotonicNS() -> UInt64 {
    var t = timespec()
    precondition(unsafe clock_gettime(CLOCK_MONOTONIC, &t) == 0)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
}

/// One real SHM toplevel. All timing observations come from the public
/// socket, kernel input devices and the session's normal frame counters.
@MainActor
private final class DeliveryClient {
    private let peer: WaylandSocketPeer
    private var inbox: [WireMessage] = []
    private var image: OwnedTestFD?
    private var capture: OwnedTestFD?
    private var frameNumber = 0
    private static let stride = 640 * 4
    private static let bytes = stride * 360
    static let title = "Wayland delivery"

    init(_ session: TestSession) throws {
        peer = try WaylandSocketPeer(path: session.runtimeDirectory + "/wayland-0")
        var registry = WireBuilder()
        registry.message(object: 1, opcode: 1) { $0.newId(2) }
        registry.message(object: 1, opcode: 0) { $0.newId(3) }
        try send(registry)
        try deleted(3)
        let globals = inbox.filter { $0.objectId == 2 }.compactMap { $0.registryGlobal() }
        inbox.removeAll()
        var setup = WireBuilder()
        for (index, name) in [
            "wl_compositor", "wl_shm", "xdg_wm_base", "wp_presentation", "wl_seat",
            "zwlr_screencopy_manager_v1", "wl_output",
        ].enumerated() {
            let global = try #require(globals.first { $0.interface == name })
            setup.message(object: 2, opcode: 0) {
                $0.uint(global.name)
                $0.string(name)
                $0.uint(global.version)
                $0.newId(UInt32(index + 3))
            }
        }
        setup.message(object: 3, opcode: 0) { $0.newId(10) }
        setup.message(object: 5, opcode: 2) {
            $0.newId(11)
            $0.object(10)
        }
        setup.message(object: 11, opcode: 1) { $0.newId(12) }
        setup.message(object: 12, opcode: 2) { $0.string(Self.title) }
        setup.message(object: 7, opcode: 1) { $0.newId(13) }
        setup.message(object: 10, opcode: 6) { _ in }
        try send(setup)
        let clock = try event(6, 0)
        try #require(clock.u32(0) == UInt32(CLOCK_MONOTONIC))
        _ = try event(11, 0)
        image = try makeBuffer(pool: 14, width: 640, height: 360, stride: Self.stride, format: 1)
        _ = try present()
    }

    private func send(_ requests: WireBuilder) throws {
        guard peer.send(requests) else { throw TestSessionFailure("Wayland peer send failed") }
    }

    private func event(
        _ object: UInt32, _ opcode: UInt16,
        matching: (WireMessage) -> Bool = { _ in true }
    ) throws -> WireMessage {
        let end = monotonicNS() + 5_000_000_000
        for _ in 0..<128 {
            if let index = inbox.firstIndex(where: {
                $0.objectId == object && $0.opcode == opcode && matching($0)
            }) {
                return inbox.remove(at: index)
            }
            let time = monotonicNS()
            guard time < end else { break }
            do {
                try peer.waitReadable(milliseconds: Int32((end - time + 999_999) / 1_000_000))
            } catch {
                throw TestSessionFailure(
                    "waiting for \(object).\(opcode), queued \(inbox.map { [$0.objectId, UInt32($0.opcode)] }): \(error)"
                )
            }
            let batch = try peer.readAvailable()
            for message in batch.messages {
                var response = WireBuilder()
                switch (message.objectId, message.opcode) {
                case (1, 0):
                    throw TestSessionFailure(
                        "Wayland error \(message.u32(0)).\(message.u32(4)) \(message.string(8) ?? "")"
                    )
                case (5, 0):
                    response.message(object: 5, opcode: 3) { $0.uint(message.u32(0)) }
                case (11, 0):
                    response.message(object: 11, opcode: 4) { $0.uint(message.u32(0)) }
                case (16, 2), (17, 3):
                    throw TestSessionFailure(
                        "discarded presentation or failed capture on \(message.objectId)")
                default: break
                }
                if !response.bytes.isEmpty { try send(response) }
                if [1, 2, 6, 11, 13, 15, 16, 17].contains(message.objectId) {
                    inbox.append(message)
                }
            }
        }
        throw TestSessionFailure("no Wayland event \(object).\(opcode)")
    }

    private func deleted(_ id: UInt32) throws {
        _ = try event(1, 1) { $0.u32(0) == id }
    }

    private func makeBuffer(pool: UInt32, width: Int, height: Int, stride: Int, format: UInt32)
        throws -> OwnedTestFD
    {
        let fd = unsafe nucleus_ipc_memfd("nucleus-session-delivery")
        guard fd >= 0 else { throw WaylandWireError.systemCall("memfd_create", errno) }
        let memory = OwnedTestFD(fd)
        let size = stride * height
        guard ftruncate(fd, off_t(size)) == 0 else {
            throw WaylandWireError.systemCall("ftruncate", errno)
        }
        var create = WireBuilder()
        create.message(object: 4, opcode: 0) {
            $0.newId(pool)
            $0.int(Int32(size))
        }
        create.message(object: pool, opcode: 0) {
            $0.newId(pool + 1)
            $0.int(0)
            $0.int(Int32(width))
            $0.int(Int32(height))
            $0.int(Int32(stride))
            $0.uint(format)
        }
        try peer.send(create, fds: memory)
        return memory
    }

    func present() throws -> UInt64 {
        let image = try #require(image)
        frameNumber += 1
        let color: UInt32 = frameNumber.isMultiple(of: 2) ? 0xff_22_cc_22 : 0xff_cc_22_22
        let pixels = [UInt32](repeating: color, count: Self.bytes / 4)
        let written = pixels.withUnsafeBytes {
            unsafe pwrite(image.rawValue, $0.baseAddress, $0.count, 0)
        }
        try #require(written == Self.bytes)
        var commit = WireBuilder()
        commit.message(object: 10, opcode: 1) {
            $0.object(15)
            $0.int(0)
            $0.int(0)
        }
        commit.message(object: 10, opcode: 2) {
            $0.int(0)
            $0.int(0)
            $0.int(640)
            $0.int(360)
        }
        commit.message(object: 6, opcode: 1) {
            $0.object(10)
            $0.newId(16)
        }
        commit.message(object: 10, opcode: 6) { _ in }
        let start = monotonicNS()
        try send(commit)
        let feedback = try event(16, 1)
        let sec = UInt64(feedback.u32(0)) << 32 | UInt64(feedback.u32(4))
        let presented = sec * 1_000_000_000 + UInt64(feedback.u32(8))
        _ = try event(15, 0)
        try deleted(16)
        inbox.removeAll()
        try #require(presented >= start)
        return presented - start
    }

    func input(_ session: TestSession) throws -> UInt64 {
        let start = monotonicNS()
        session.keyboard.strike(30)
        _ = try event(13, 3) { $0.u32(8) == 30 && $0.u32(12) == 1 }
        let elapsed = monotonicNS() - start
        _ = try event(13, 3) { $0.u32(8) == 30 && $0.u32(12) == 0 }
        return elapsed
    }

    func captureCenter(_ frame: ControlRect) throws -> UInt64 {
        var request = WireBuilder()
        request.message(object: 8, opcode: 1) {
            $0.newId(17)
            $0.int(0)
            $0.object(9)
            $0.int(Int32(frame.x + frame.width / 2) - 32)
            $0.int(Int32(frame.y + frame.height / 2) - 32)
            $0.int(64)
            $0.int(64)
        }
        let start = monotonicNS()
        try send(request)
        let layout = try event(17, 0)
        let format = layout.u32(0)
        let width = Int(layout.u32(4))
        let height = Int(layout.u32(8))
        let stride = Int(layout.u32(12))
        try #require(format == 0 || format == 1)
        try #require(width == 64 && height == 64 && stride >= 256)
        _ = try event(17, 6)
        if capture == nil {
            capture = try makeBuffer(
                pool: 18, width: width, height: height, stride: stride, format: format)
        }
        var copy = WireBuilder()
        copy.message(object: 17, opcode: 0) { $0.object(19) }
        try send(copy)
        _ = try event(17, 2)
        let elapsed = monotonicNS() - start
        let memory = try #require(capture)
        var pixel: UInt32 = 0
        let count = unsafe pread(memory.rawValue, &pixel, 4, off_t(32 * stride + 32 * 4))
        try #require(count == 4)
        let red = (pixel >> 16) & 255
        let green = (pixel >> 8) & 255
        try #require(frameNumber.isMultiple(of: 2) ? green > red : red > green, "pixel \(pixel)")
        var release = WireBuilder()
        release.message(object: 17, opcode: 1) { _ in }
        release.message(object: 1, opcode: 0) { $0.newId(20) }
        try send(release)
        try deleted(17)
        try deleted(20)
        inbox.removeAll()
        return elapsed
    }
}

/// Leave work outstanding while the foreground client handles input, presents
/// and captures. Reap each batch before issuing the next one.
@MainActor
private final class DeliveryPressure {
    private let path: String
    private let writer: WaylandSocketPeer
    private var blocked: WaylandSocketPeer
    private var nextID: UInt32 = 2
    private var delayed: WaylandSocketPeer?
    private let storage: OwnedTestFD
    private var burst = WireBuilder()
    private(set) var blockedReplacements = 0

    init(_ session: TestSession) throws {
        path = session.runtimeDirectory + "/wayland-0"
        writer = try WaylandSocketPeer(path: path)
        blocked = try WaylandSocketPeer(path: path)
        let fd = unsafe nucleus_ipc_memfd("nucleus-delayed-pool")
        guard fd >= 0 else { throw WaylandWireError.systemCall("memfd_create", errno) }
        storage = OwnedTestFD(fd)
        guard ftruncate(fd, 4096) == 0 else {
            throw WaylandWireError.systemCall("ftruncate", errno)
        }
        for id in 2..<1026 {
            burst.message(object: 1, opcode: 0) { $0.newId(UInt32(id)) }
        }
    }

    func begin() throws {
        let client = try WaylandSocketPeer(path: path)
        delayed = client
        var start = WireBuilder()
        start.message(object: 1, opcode: 1) { $0.newId(2) }
        start.message(object: 1, opcode: 0) { $0.newId(3) }
        // Queue the right a full presentation cycle before create_pool.
        try client.send(start, fds: storage)
        var requests = WireBuilder()
        for _ in 0..<1024 {
            requests.message(object: 1, opcode: 0) { $0.newId(nextID) }
            nextID += 1
        }
        if !blocked.send(requests) {
            try #require(blocked.serverClosedConnection())
            blockedReplacements += 1
            blocked = try WaylandSocketPeer(path: path)
            nextID = 2
        }
        try #require(writer.send(burst))
    }

    private func throughDelete(_ id: UInt32, on client: WaylandSocketPeer) throws -> [WireMessage] {
        var events: [WireMessage] = []
        for _ in 0..<128 {
            try client.waitReadable(milliseconds: 1000)
            let batch = try client.readAvailable()
            guard !batch.messages.isEmpty else {
                throw TestSessionFailure("pressure peer disconnected")
            }
            events += batch.messages
            if batch.messages.contains(where: {
                $0.objectId == 1 && $0.opcode == 1 && $0.u32(0) == id
            }) {
                return events
            }
        }
        throw TestSessionFailure("pressure peer missing delete_id")
    }

    func finish() throws {
        let replies = try throughDelete(1025, on: writer)
        try #require(replies.count == 2048)
        let client = try #require(delayed)
        let registry = try throughDelete(3, on: client)
        let shm = try #require(
            registry.filter { $0.objectId == 2 }.compactMap { $0.registryGlobal() }.first {
                $0.interface == "wl_shm"
            })
        var end = WireBuilder()
        end.message(object: 2, opcode: 0) {
            $0.uint(shm.name)
            $0.string("wl_shm")
            $0.uint(1)
            $0.newId(3)
        }
        end.message(object: 3, opcode: 0) {
            $0.newId(4)
            $0.int(4096)
        }
        end.message(object: 4, opcode: 1) { _ in }
        end.message(object: 1, opcode: 0) { $0.newId(5) }
        try #require(client.send(end))
        let results = try throughDelete(5, on: client)
        try #require(results.contains { $0.objectId == 1 && $0.opcode == 1 && $0.u32(0) == 4 })
        delayed = nil
    }
}

extension SessionTests {
    @MainActor @Suite(.kmsTier)
    struct WaylandDeliveryTests {
        @Test(arguments: [false, true])
        func inputPresentationAndCapture(loaded: Bool) async throws {
            try await TestSession.run { session in
                let client = try DeliveryClient(session)
                let window = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                try await session.awaitQuiet(output)
                let pressure = loaded ? try DeliveryPressure(session) : nil
                let label = loaded ? "pressure" : "delivery"
                for _ in 0..<3 {
                    try pressure?.begin()
                    _ = try client.input(session)
                    _ = try client.present()
                    _ = try client.captureCenter(window.frame)
                    try pressure?.finish()
                }
                let before = try #require(try session.frames().first { $0.output == output })
                let pairs = 10
                let perSide = 25
                for pair in 0..<pairs {
                    for side in 0..<2 {
                        var samples = [[UInt64]]()
                        for _ in 0..<perSide {
                            try pressure?.begin()
                            let key = try client.input(session)
                            let present = try client.present()
                            let capture = try client.captureCenter(window.frame)
                            try pressure?.finish()
                            samples.append([key, present, capture])
                        }
                        print("Wayland \(label) pair=\(pair) side=\(side) ns=\(samples)")
                    }
                }
                if let pressure {
                    print("Wayland blocked reader replacements=\(pressure.blockedReplacements)")
                    #expect(pressure.blockedReplacements > 0)
                }
                let after = try #require(try session.frames().first { $0.output == output })
                #expect(
                    after.presentedFrames >= before.presentedFrames + UInt64(pairs * 2 * perSide))
                print(
                    "Wayland \(label) refresh_ns=\(after.refreshNanoseconds) presented=\(after.presentedFrames - before.presentedFrames) missed=\(after.missedDeadlines - before.missedDeadlines)"
                )
            }
        }
    }
}
