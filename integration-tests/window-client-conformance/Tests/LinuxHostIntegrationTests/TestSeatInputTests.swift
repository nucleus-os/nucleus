#if os(Linux)
import Foundation
import Glibc
import CompositorInput
import CompositorRenderRuntime
import CompositorServer
import BitmeadowConfig
import BitmeadowInput
import RenderServerTestSupport
import SessionTestSupport
import BitmeadowApplicationEvents
import BitmeadowWindowClientWayland
import Testing

/// Input on the test seat reaches the compositor as a physical keyboard's
/// does, through the kernel, udev, libseat, and libinput on that seat, and
/// stays off the desktop on `seat0`.
@MainActor
@Suite(.serialized)
struct TestSeatInputTests {
    private static let keyA: UInt16 = 30

    @MainActor
    private final class Keys: BitmeadowDesktopSeatDelegate {
        var pressed: [PhysicalKey] = []
        func seat(_ seat: BitmeadowDesktopSeat, didProduce event: ApplicationInputEvent) {
            if event.kind == .keyDown { pressed.append(event.key) }
        }
    }

    @Test func gpuDRM_aKeyStruckOnTheTestSeatReachesTheFocusedClientAndNotTheDesktop() throws {
        guard let seatName = ProcessInfo.processInfo.environment["BITMEADOW_TEST_SEAT"],
            let displayNode = ProcessInfo.processInfo.environment["BITMEADOW_TEST_DRM_DISPLAY_NODE"]
        else {
            try Test.cancel("the lane provisions no test seat")
        }
        let fixture = try #require(
            WaylandRouterTestFixture(
                outputs: [
                    VirtualOutputBackend.Output(
                        id: 1, name: "Virtual-1", pixelWidth: 1024, pixelHeight: 768)
                ]))
        let client = try ShmClient(fixture: fixture, title: "test-seat-input")
        defer { client.close(fixture: fixture) }
        var configured = false
        client.window.onEvent = { event in
            if case .configured = event { configured = true }
        }
        client.pump(fixture, until: { configured })
        try client.present(
            width: 200, height: 100, logicalWidth: 200, logicalHeight: 100,
            color: [0x30, 0x90, 0xE0, 0xFF])
        let keys = Keys()
        let seat = try #require(BitmeadowDesktopSeat(client: client.connection))
        seat.delegate = keys
        for _ in 0..<8 {
            client.pump(fixture)
            _ = fixture.presentFrame()
        }

        // The keyboard exists before libinput starts: the lane's sandbox has
        // a network namespace of its own, which udev's announcements of
        // devices added later never reach.
        let keyboard = try #require(
            TestSeatInputDevice.keyboard(keys: [Self.keyA]), "uinput made no keyboard")
        try #require(fixture.desktop.wayland.openSeat(seatName), "libseat did not open \(seatName)")
        try #require(
            fixture.desktop.wayland.startLibinput(), "libinput did not start on \(seatName)")

        // The keyboard and the display belong to the test seat, which no
        // session on seat0 reads.
        #expect(udevSeat(ofDeviceNode: keyboard.eventNode) == seatName)
        #expect(udevSeat(ofDeviceNode: displayNode) == seatName)

        // Strike until libinput has added the keyboard and a stroke lands.
        func serveInput() {
            fixture.desktop.wayland.readInput()
            while fixture.desktop.wayland.serveInput() {}
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while keys.pressed.isEmpty, ContinuousClock.now < deadline {
            serveInput()
            keyboard.strike(Self.keyA)
            for _ in 0..<10 {
                usleep(5_000)
                serveInput()
                client.pump(fixture)
            }
        }
        #expect(keys.pressed.first == .letterA)
    }

    @MainActor
    private final class PointerEvents: BitmeadowDesktopSeatDelegate {
        var received: [ApplicationInputEvent] = []
        func seat(_ seat: BitmeadowDesktopSeat, didProduce event: ApplicationInputEvent) {
            switch event.kind {
            case .pointerEnter, .pointerMotion, .pointerButtonDown, .pointerButtonUp:
                received.append(event)
            default: break
            }
        }
    }

    /// A burst of motion with a click inside it, from the test seat's
    /// pointer, reaches the client whole and in order through an input queue
    /// far smaller than the burst: the seat serves a few records a turn and
    /// libinput holds the rest, so none is merged or lost.
    @Test func gpuDRM_aMotionBurstReachesTheClientWholeThroughATinyQueue() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let seatName = environment["BITMEADOW_TEST_SEAT"],
            let renderNode = environment["BITMEADOW_TEST_DRM_RENDER_NODE"], !renderNode.isEmpty
        else {
            try Test.cancel("the lane provisions no test seat or render node")
        }
        // The compositor sizes a window from its imported buffers, which
        // takes a renderer.
        let fixture = try #require(
            WaylandRouterTestFixture(
                renderNode: renderNode,
                outputs: [
                    VirtualOutputBackend.Output(
                        id: 1, name: "Virtual-1", pixelWidth: 1024, pixelHeight: 768)
                ]))
        let title = "test-seat-burst"
        let client = try ShmClient(fixture: fixture, title: title)
        defer { client.close(fixture: fixture) }
        var configured = false
        client.window.onEvent = { event in
            if case .configured = event { configured = true }
        }
        client.pump(fixture, until: { configured })
        try client.present(
            width: 300, height: 100, logicalWidth: 300, logicalHeight: 100,
            color: [0x30, 0x90, 0xE0, 0xFF])
        let events = PointerEvents()
        let seat = try #require(BitmeadowDesktopSeat(client: client.connection))
        seat.delegate = events
        // Run a second of frames, serving the client between them, so the
        // window has opened at its size.
        let opened = fixture.nowNs + 1_000_000_000
        while fixture.nowNs < opened {
            client.pump(fixture)
            if !fixture.presentFrame() {
                fixture.run(untilNanoseconds: min(opened, fixture.nowNs + 16_000_000))
            }
        }
        client.pump(fixture)
        let placed = try #require(
            fixture.desktop.server.windows.windows.first { $0.title == title })

        // The pointer exists before libinput starts, as the keyboard above
        // does. A flat curve moves it one logical pixel per device unit.
        let pointer = try #require(TestSeatInputDevice.pointer(), "uinput made no pointer")
        var configuration = InputConfig.defaults
        configuration.mouse.accelProfile = .flat
        configuration.mouse.accelSpeed = 0
        let limits = InputServiceLimits(queueCapacity: 4, transitionReserve: 2, recordsPerTurn: 2)
        try #require(
            fixture.desktop.wayland.openSeat(
                seatName, configuration: configuration, limits: limits),
            "libseat did not open \(seatName)")
        try #require(
            fixture.desktop.wayland.startLibinput(), "libinput did not start on \(seatName)")

        /// Read what the devices reported, then serve it in turns; returns
        /// how many turns that took.
        func serve() -> Int {
            fixture.desktop.wayland.readInput()
            var turns = 1
            while fixture.desktop.wayland.serveInput() { turns += 1 }
            for _ in 0..<4 { client.pump(fixture) }
            return turns
        }
        _ = serve()

        // Into the content: to the layout's top-left corner first, where the
        // pointer stops, then by the difference.
        pointer.move(dx: -10_000, dy: -10_000)
        pointer.move(
            dx: Int32(placed.frame.x) + 20,
            dy: Int32(placed.frame.y) + Int32(placed.frame.height) - 50)
        _ = serve()
        // The pointer enters the window where that move left it.
        let origin = try #require(
            events.received.last { $0.kind == .pointerEnter || $0.kind == .pointerMotion },
            "the pointer did not reach the window at \(placed.frame)"
        ).location
        events.received.removeAll()

        // libinput reads the burst as it happens, so the kernel's buffer
        // never overflows, and the seat serves none of it until the end.
        let moves = 120
        for step in 0..<moves {
            if step == 40 { pointer.press(TestSeatInputDevice.Code.buttonLeft) }
            if step == 80 { pointer.release(TestSeatInputDevice.Code.buttonLeft) }
            pointer.move(dx: 1, dy: 0)
            fixture.desktop.wayland.readInput()
        }
        let turns = serve()
        // Each turn served its limit, and the last turn the rest.
        let records = moves + 2
        #expect(turns == (records + limits.recordsPerTurn - 1) / limits.recordsPerTurn)

        // Every motion arrives as its own, a pixel along, with the click
        // where the motion before it left the pointer.
        let kinds = events.received.map(\.kind)
        let expected: [InputEventKind] =
            Array(repeating: .pointerMotion, count: 40) + [.pointerButtonDown]
            + Array(repeating: .pointerMotion, count: 40) + [.pointerButtonUp]
            + Array(repeating: .pointerMotion, count: 40)
        #expect(kinds == expected)
        var x = origin.x
        for event in events.received {
            if event.kind == .pointerMotion { x += 1 }
            #expect(event.location.x == x && event.location.y == origin.y)
        }
        #expect(x == origin.x + Double(moves))
    }
}
#endif
