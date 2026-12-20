import Foundation
import Glibc
import IPCTransportC
import SessionTestSupport
import Testing
import ThreadHoldC
import WaylandTestSupport

extension SessionTests {
    /// The desktop and the display never wait for the renderer. The shipped
    /// compositor runs with its renderer's thread stopped while a client, the
    /// keyboard and two displays go on, so nothing here depends on the GPU.
    @MainActor
    @Suite(.kmsTier)
    struct RendererStallTests {
        /// Two outputs at different refresh rates, whose phases drift across
        /// each other.
        private static let configuration = """
            {"config_version": 1,
             "outputs": [
                {"name": "@CONNECTOR-1@", "position": {"x": 0, "y": 0}},
                {"name": "@CONNECTOR-2@", "position": {"x": 1024, "y": 0},
                 "mode": {"width": 1024, "height": 768, "refresh": 75, "custom": true}}
             ]}
            """

        @Test func aStoppedRendererHoldsUpNeitherInputNorRequestsNorFlips() async throws {
            try await TestSession.run(connectors: 2, configuration: Self.configuration) { session in
                let client = try DrawingClient(session)
                var serviced = false
                // A frame waits for its flip only in the part of a refresh
                // after the renderer drew it. Each try stops the renderer a
                // millisecond later in the refresh than the one before.
                for attempt in 0..<64 where !serviced {
                    try client.draw(for: UInt64(attempt % 16) * 1_000_000)
                    let hold = try await ThreadHold.idle("nucleus-render", in: session)
                    defer { hold.release() }
                    let during = try client.exchange(with: session, since: hold.startNs)
                    try #require(during.key, "the key waited for the renderer")
                    try #require(during.reply, "the request waited for the renderer")
                    for panel in DrawingClient.panelIndices {
                        #expect(
                            during.flips.count { $0 == panel } <= 1,
                            "a stopped renderer drew a frame")
                    }
                    serviced = !during.flips.isEmpty

                    // What waited for the renderer is only late.
                    hold.release()
                    try client.drawOnEachPanel()
                }
                #expect(serviced, "no flip arrived while the renderer was stopped")
            }
        }
    }
}

/// Keeps one thread of a session stopped. The thread that stops another has to
/// be the one that lets it go, so each hold has one of its own.
private struct ThreadHold {
    /// When the thread was known to have stopped, on `CLOCK_MONOTONIC`.
    let startNs: UInt64
    private let end = DispatchSemaphore(value: 0)

    /// Let the thread go on. Only the first call does anything.
    func release() { end.signal() }

    /// Stop the session's thread `name` where it sleeps with nothing to do.
    @MainActor
    static func idle(_ name: String, in session: TestSession) async throws -> ThreadHold {
        let found = session.sessionProcesses.flatMap { process in
            let tasks = "/proc/\(process)/task"
            return ((try? FileManager.default.contentsOfDirectory(atPath: tasks)) ?? [])
                .filter {
                    (try? String(contentsOfFile: "\(tasks)/\($0)/comm", encoding: .utf8))
                        == name + "\n"
                }
                .compactMap { pid_t($0) }.map { (process: process, thread: $0) }
        }
        // Those it starts, as a GPU driver does on it, take its name and come
        // after it.
        let (process, thread) = try #require(
            found.min { $0.thread < $1.thread }, "the session has no thread named \(name)")
        return try await withCheckedThrowingContinuation { stopped in
            Thread.detachNewThread {
                let deadline = monotonicNS() + 10_000_000_000
                var result: Int32 = 0
                while result == 0, monotonicNS() < deadline {
                    result = nucleus_hold_idle_thread(process, thread)
                    if result == 0 { usleep(200) }
                }
                guard result == 1 else {
                    stopped.resume(
                        throwing: TestSessionFailure(
                            result == 0
                                ? "\(name) never slept" : "stopping \(name): errno \(-result)"))
                    return
                }
                let hold = ThreadHold(startNs: monotonicNS())
                stopped.resume(returning: hold)
                hold.end.wait()
                nucleus_release_thread(thread)
            }
        }
    }
}

/// A client with a small panel on each of two outputs, the first holding the
/// keyboard. Each panel commits its next frame as soon as its last one
/// presents.
@MainActor
private final class DrawingClient {
    static let panelIndices = 0..<2

    /// What came in answer to an exchange.
    struct Answers {
        var key = false
        var reply = false
        /// The panel of each flip since the exchange's start.
        var flips: [Int] = []
    }

    /// One output's panel. Its buffers hold different pixels and alternate.
    private struct Panel {
        /// New IDs leave no gap, so these follow the order `init` makes them
        /// in: both surfaces and roles, both pools and buffers, the feedback.
        let surface, role, pool, feedback: UInt32
        func buffer(_ index: Int) -> UInt32 { pool + 1 + UInt32(index) }

        init(_ index: UInt32) {
            surface = 12 + 2 * index
            role = surface + 1
            pool = 16 + 3 * index
            feedback = 22 + index
        }

        var next = 0
        var configured = false
        /// The buffers the compositor still reads.
        var lent: Set<UInt32> = []
        /// Until the feedback resolves and its ID comes back.
        var awaitsFlip = false
        var awaitsID = true
    }

    private static let side = 64
    /// Linux evdev's code for the A key.
    private static let key: UInt16 = 30

    private let peer: WaylandSocketPeer
    private var panels = [Panel(0), Panel(1)]
    private var memory: [OwnedTestFD] = []
    private var globals: [(name: UInt32, interface: String, version: UInt32)] = []
    private var answers = Answers()
    /// Flips the kernel timed earlier than this are not counted.
    private var startNs: UInt64 = 0
    private var focused = false
    private let registry: UInt32 = 2
    private let sync: UInt32 = 3
    private var syncReturned = true
    private let compositor: UInt32 = 4
    private let shm: UInt32 = 5
    private let layerShell: UInt32 = 6
    private let presentation: UInt32 = 7
    private let seat: UInt32 = 8
    private let outputs: [UInt32] = [9, 10]
    private let keyboard: UInt32 = 11

    init(_ session: TestSession) throws {
        peer = try WaylandSocketPeer(path: session.runtimeDirectory + "/wayland-0")
        var start = WireBuilder()
        start.message(object: 1, opcode: 1) { $0.newId(registry) }
        try send(start)
        try requestReply()
        try draw(for: 10_000_000_000, until: { syncReturned })
        try #require(syncReturned, "the session answered no request")

        var setup = WireBuilder()
        func bind(_ interface: String, _ index: Int = 0, version: UInt32, as id: UInt32) throws {
            let found = globals.filter { $0.interface == interface }
            try #require(found.count > index, "the session offers no \(interface) \(index)")
            setup.message(object: registry, opcode: 0) {
                $0.uint(found[index].name)
                $0.string(interface)
                $0.uint(min(found[index].version, version))
                $0.newId(id)
            }
        }
        try bind("wl_compositor", version: 4, as: compositor)
        try bind("wl_shm", version: 1, as: shm)
        try bind("zwlr_layer_shell_v1", version: 4, as: layerShell)
        try bind("wp_presentation", version: 1, as: presentation)
        try bind("wl_seat", version: 5, as: seat)
        for (index, output) in outputs.enumerated() {
            try bind("wl_output", index, version: 1, as: output)
        }
        setup.message(object: seat, opcode: 1) { $0.newId(keyboard) }
        for (index, panel) in panels.enumerated() {
            setup.message(object: compositor, opcode: 0) { $0.newId(panel.surface) }
            setup.message(object: layerShell, opcode: 0) {
                $0.newId(panel.role)
                $0.object(panel.surface)
                $0.object(outputs[index])
                $0.uint(3)  // the overlay layer
                $0.string("renderer-stall")
            }
            setup.message(object: panel.role, opcode: 0) {
                $0.uint(UInt32(Self.side))
                $0.uint(UInt32(Self.side))
            }
            // The first panel takes the keyboard exclusively.
            setup.message(object: panel.role, opcode: 4) { $0.uint(index == 0 ? 1 : 0) }
            setup.message(object: panel.surface, opcode: 6) { _ in }
        }
        try send(setup)
        for panel in panels { try share(panel) }
        // Either panel may draw first, so both feedback IDs are taken in
        // order now. Each comes back with its answer.
        var reserve = WireBuilder()
        for panel in panels {
            reserve.message(object: 1, opcode: 0) { $0.newId(panel.feedback) }
        }
        try send(reserve)
        try draw(for: 20_000_000_000, until: { focused })
        try #require(focused, "the panel never took the keyboard")
        try drawOnEachPanel()
    }

    /// Make `panel`'s two buffers, each of one gray.
    private func share(_ panel: Panel) throws {
        let stride = Self.side * 4
        let bytes = stride * Self.side
        let file = unsafe nucleus_ipc_memfd("nucleus-renderer-stall")
        guard file >= 0 else { throw WaylandWireError.systemCall("memfd_create", errno) }
        let storage = OwnedTestFD(file)
        let pixels =
            [UInt32](repeating: 0xff_40_40_40, count: bytes / 4)
            + [UInt32](repeating: 0xff_48_48_48, count: bytes / 4)
        let written = pixels.withUnsafeBytes {
            unsafe pwrite(storage.rawValue, $0.baseAddress, $0.count, 0)
        }
        try #require(written == 2 * bytes)
        var create = WireBuilder()
        create.message(object: shm, opcode: 0) {
            $0.newId(panel.pool)
            $0.int(Int32(2 * bytes))
        }
        for index in 0..<2 {
            create.message(object: panel.pool, opcode: 0) {
                $0.newId(panel.buffer(index))
                $0.int(Int32(index * bytes))
                $0.int(Int32(Self.side))
                $0.int(Int32(Self.side))
                $0.int(Int32(stride))
                $0.uint(1)  // XRGB8888
            }
        }
        try peer.send(create, fds: storage)
        memory.append(storage)
    }

    /// Strike a key and ask the server to answer, and go on drawing until both
    /// arrived, then for several refreshes more. Reports the flips after
    /// `startNs`.
    func exchange(with session: TestSession, since startNs: UInt64) throws -> Answers {
        answers = Answers()
        self.startNs = startNs
        session.keyboard.strike(Self.key)
        try requestReply()
        try draw(for: 10_000_000_000, until: { answers.key && answers.reply })
        try draw(for: 100_000_000)
        return answers
    }

    /// Go on drawing until each panel showed a frame it has yet to commit: the
    /// second to flip from now.
    func drawOnEachPanel() throws {
        answers = Answers()
        startNs = monotonicNS()
        let shown = {
            self.panels.indices.allSatisfy { panel in
                self.answers.flips.count { $0 == panel } >= 2
            }
        }
        try draw(for: 10_000_000_000, until: { shown() && syncReturned })
        try #require(shown(), "the panels do not draw")
        try #require(syncReturned)
    }

    private func requestReply() throws {
        var request = WireBuilder()
        request.message(object: 1, opcode: 0) { $0.newId(sync) }
        syncReturned = false
        try send(request)
    }

    /// Handle events and commit every panel that is free to draw, until
    /// `done` or for `limitNs`.
    func draw(for limitNs: UInt64, until done: () -> Bool = { false }) throws {
        let end = monotonicNS() + limitNs
        while !done() {
            let now = monotonicNS()
            guard now < end else { return }
            do {
                try peer.waitReadable(
                    milliseconds: Int32(clamping: (end - now + 999_999) / 1_000_000))
            } catch WaylandWireError.systemCall("poll", ETIMEDOUT) {
                continue
            }
            for message in try peer.readAvailable().messages { try handle(message) }
            for index in panels.indices { try commit(index) }
        }
    }

    private func handle(_ message: WireMessage) throws {
        switch (message.objectId, message.opcode) {
        case (1, 0):
            throw TestSessionFailure(
                "Wayland error \(message.u32(0)).\(message.u32(4)) \(message.string(8) ?? "")")
        case (1, 1):
            let id = message.u32(0)
            if id == sync { syncReturned = true }
            for index in panels.indices where panels[index].feedback == id {
                panels[index].awaitsID = false
            }
        case (registry, 0):
            if let global = message.registryGlobal() { globals.append(global) }
        case (sync, 0):
            answers.reply = true
        case (keyboard, 1):
            focused = focused || message.u32(4) == panels[0].surface
        case (keyboard, 3) where message.u32(8) == UInt32(Self.key) && message.u32(12) == 1:
            answers.key = true
        default:
            for index in panels.indices { try handle(message, for: index) }
        }
    }

    private func handle(_ message: WireMessage, for index: Int) throws {
        let panel = panels[index]
        switch (message.objectId, message.opcode) {
        case (panel.role, 0):
            var acknowledge = WireBuilder()
            acknowledge.message(object: panel.role, opcode: 6) { $0.uint(message.u32(0)) }
            try send(acknowledge)
            panels[index].configured = true
        case (panel.role, 1):
            throw TestSessionFailure("the session closed panel \(index)")
        case (panel.buffer(0), 0), (panel.buffer(1), 0):
            panels[index].lent.remove(message.objectId)
        case (panel.feedback, 1):
            panels[index].awaitsFlip = false
            let seconds = UInt64(message.u32(0)) << 32 | UInt64(message.u32(4))
            let presentedNs = seconds * 1_000_000_000 + UInt64(message.u32(8))
            if presentedNs >= startNs { answers.flips.append(index) }
        case (panel.feedback, 2):
            panels[index].awaitsFlip = false
        default: break
        }
    }

    private func commit(_ index: Int) throws {
        let panel = panels[index]
        let buffer = panel.buffer(panel.next)
        guard panel.configured, !panel.awaitsFlip, !panel.awaitsID, !panel.lent.contains(buffer)
        else { return }
        var frame = WireBuilder()
        frame.message(object: panel.surface, opcode: 1) {
            $0.object(buffer)
            $0.int(0)
            $0.int(0)
        }
        frame.message(object: panel.surface, opcode: 2) {
            $0.int(0)
            $0.int(0)
            $0.int(Int32(Self.side))
            $0.int(Int32(Self.side))
        }
        frame.message(object: presentation, opcode: 1) {
            $0.object(panel.surface)
            $0.newId(panel.feedback)
        }
        frame.message(object: panel.surface, opcode: 6) { _ in }
        panels[index].lent.insert(buffer)
        panels[index].awaitsFlip = true
        panels[index].awaitsID = true
        panels[index].next = 1 - panel.next
        try send(frame)
    }

    private func send(_ requests: WireBuilder) throws {
        guard peer.send(requests) else { throw TestSessionFailure("Wayland peer send failed") }
    }
}
