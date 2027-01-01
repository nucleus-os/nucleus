import ControlProtocol
import Foundation
import Glibc
import IPCTransportC
import SessionTestSupport
import Testing
import WaylandTestSupport

extension SessionTests {
    /// The desktop, the renderer and the display each go on without the
    /// others. The shipped compositor runs with one of their threads stopped
    /// while a client draws on two displays. Every check is about what happens
    /// at all and in which order, so none depends on how fast the GPU is.
    @MainActor
    @Suite(.kmsTier)
    struct OwnerStallTests {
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
                    let hold = try await ThreadHold.idle(.renderer, in: session)
                    defer { hold.release() }
                    let during = try client.exchange(with: session, since: hold.startNs)
                    try #require(during.key, "the key waited for the renderer")
                    try #require(during.reply, "the request waited for the renderer")
                    for panel in DrawingClient.panelIndices {
                        #expect(
                            during.flips.count { $0.panel == panel } <= 1,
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

        @Test func aStoppedDisplayHoldsUpNeitherInputNorRequests() async throws {
            try await TestSession.run(connectors: 2, configuration: Self.configuration) { session in
                let client = try DrawingClient(session)
                let hold = try await ThreadHold.idle(.display(session.displayNodes[0]), in: session)
                defer { hold.release() }
                let during = try client.exchange(with: session, since: hold.startNs)
                #expect(during.key, "the key waited for the display")
                #expect(during.reply, "the request waited for the display")
                #expect(during.flips.isEmpty, "a stopped display reported a flip")
                hold.release()
                try client.drawOnEachPanel()
            }
        }

        /// What the desktop asked for needs it no more: the renderer draws it
        /// and the display shows it while the desktop stands still.
        @Test func aFrameReachesTheScreenWhileTheDesktopIsStopped() async throws {
            try await TestSession.run(connectors: 2, configuration: Self.configuration) { session in
                let client = try DrawingClient(session)
                var shown = false
                var tries: [String] = []
                // Nothing tells a stopped desktop's client that a frame
                // flipped. The kernel's time of the flip does afterwards, so
                // each try lets the desktop stand longer than the one before.
                for attempt in 0..<6 where !shown {
                    let renderer = try await ThreadHold.idle(.renderer, in: session)
                    defer { renderer.release() }
                    // Each panel's next frame now waits for the renderer.
                    try client.draw(for: 200_000_000)
                    let desktop = try await ThreadHold.idle(.desktop, in: session)
                    defer { desktop.release() }
                    renderer.release()
                    usleep(100_000 << attempt)
                    let endNs = monotonicNS()
                    desktop.release()
                    let flips = try client.flipOnEachPanel(since: desktop.startNs)
                    shown = DrawingClient.panelIndices.allSatisfy { panel in
                        flips.first { $0.panel == panel }.map { $0.timeNs < endNs } ?? false
                    }
                    let after = DrawingClient.panelIndices.map { panel in
                        flips.first { $0.panel == panel }.map {
                            "\((Int64($0.timeNs) - Int64(desktop.startNs)) / 1000)"
                        } ?? "none"
                    }
                    tries.append("stopped \((endNs - desktop.startNs) / 1000), flips \(after)")
                    try client.drawOnEachPanel()
                }
                #expect(shown, "the frames waited for the desktop, in µs: \(tries)")
            }
        }

        /// The display moves the cursor on its plane as the desktop decides,
        /// without the renderer: with the renderer stopped and the panels'
        /// next frames waiting for it, every move of the pointer flips the
        /// plane alone.
        @Test func theCursorMovesWhileTheRendererIsStopped() async throws {
            try await TestSession.run(connectors: 2, configuration: Self.configuration) { session in
                let client = try DrawingClient(session)
                // Over the background, clear of the bar and the centered
                // panels, where the desktop's own cursor shows.
                session.pointer.move(dx: -10_000, dy: -10_000)
                session.pointer.move(dx: 200, dy: 200)
                let recorder = TestEventRecorder(session.client, framesPerSecond: 1_000_000_000)
                try await recorder.awaitWatching()
                defer { _ = recorder.stop() }
                // The move there shows well before the renderer stops.
                try client.draw(for: 100_000_000)
                let renderer = try await ThreadHold.idle(.renderer, in: session)
                defer { renderer.release() }
                try client.draw(for: 50_000_000)
                let moves = 5
                for _ in 0..<moves {
                    session.pointer.move(dx: 8, dy: 8)
                    try client.draw(for: 50_000_000)
                }
                let endNs = monotonicNS()
                renderer.release()
                try client.drawOnEachPanel()
                _ = try await recorder.awaitEvent {
                    $0.kind == .framePresented && $0.presentation?.composition != nil
                        && ($0.presentation?.presentationNanoseconds ?? 0) > endNs
                }
                #expect(
                    Self.cursorFlips(heardBy: recorder, within: renderer.startNs...endNs)
                        == moves, "the cursor waited for the renderer")
            }
        }

        /// The display shows what the desktop authorized and nothing it has
        /// yet to decide: with the desktop stopped after a move, the plane
        /// shows at most that move, and the motion during the stop shows once
        /// the desktop goes on, on the plane or in the frame it asks for.
        @Test func theDisplayShowsOnlyMovesTheDesktopAuthorized() async throws {
            try await TestSession.run(connectors: 2, configuration: Self.configuration) { session in
                let client = try DrawingClient(session)
                session.pointer.move(dx: -10_000, dy: -10_000)
                session.pointer.move(dx: 200, dy: 200)
                let recorder = TestEventRecorder(session.client, framesPerSecond: 1_000_000_000)
                try await recorder.awaitWatching()
                defer { _ = recorder.stop() }
                try client.drawOnEachPanel()
                session.pointer.move(dx: 8, dy: 8)
                let desktop = try await ThreadHold.idle(.desktop, in: session)
                defer { desktop.release() }
                for _ in 0..<5 {
                    session.pointer.move(dx: 8, dy: 8)
                    usleep(30_000)
                }
                let endNs = monotonicNS()
                desktop.release()
                _ = try await recorder.awaitEvent {
                    $0.kind == .framePresented
                        && ($0.presentation?.presentationNanoseconds ?? 0) > endNs
                }
                #expect(
                    Self.cursorFlips(heardBy: recorder, within: desktop.startNs...endNs) <= 1,
                    "the display showed motion the desktop had not decided on")
                try client.drawOnEachPanel()
            }
        }

        /// How many flips of a cursor plane alone `recorder` heard of, timed by
        /// the kernel within `window`.
        private static func cursorFlips(
            heardBy recorder: TestEventRecorder, within window: ClosedRange<UInt64>
        ) -> Int {
            recorder.events.count { event in
                guard event.kind == .framePresented, let frame = event.presentation,
                    frame.composition == nil
                else { return false }
                return window.contains(frame.presentationNanoseconds)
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

    struct Flip {
        let panel: Int
        /// The kernel's time of it, on `CLOCK_MONOTONIC`.
        let timeNs: UInt64
    }

    /// What came in answer to an exchange.
    struct Answers {
        var key = false
        var reply = false
        /// The flips since the exchange's start.
        var flips: [Flip] = []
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
        let file = unsafe bitmeadow_ipc_memfd("bitmeadow-renderer-stall")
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
        try flip(2, since: monotonicNS())
        try #require(syncReturned)
    }

    /// Go on drawing until each panel flipped after `startNs`. Reports the
    /// flips since then.
    func flipOnEachPanel(since startNs: UInt64) throws -> [Flip] {
        try flip(1, since: startNs)
        return answers.flips
    }

    /// Go on drawing until each panel flipped `count` times after `startNs`.
    private func flip(_ count: Int, since startNs: UInt64) throws {
        answers = Answers()
        self.startNs = startNs
        let shown = {
            self.panels.indices.allSatisfy { panel in
                self.answers.flips.count { $0.panel == panel } >= count
            }
        }
        try draw(for: 10_000_000_000, until: { shown() && syncReturned })
        try #require(shown(), "the panels do not draw")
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
            if presentedNs >= startNs {
                answers.flips.append(Flip(panel: index, timeNs: presentedNs))
            }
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
