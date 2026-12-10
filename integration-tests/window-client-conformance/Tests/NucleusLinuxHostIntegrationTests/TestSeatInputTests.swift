#if os(Linux)
import Foundation
import Glibc
import NucleusCompositorRenderRuntime
import NucleusRenderServerTestSupport
import NucleusSessionTestSupport
import NucleusTypes
import NucleusWindowClientWayland
import Testing

/// Input on the test seat reaches the compositor as a physical keyboard's
/// does, through the kernel, udev, libseat, and libinput on that seat, and
/// stays off the desktop on `seat0`.
@MainActor
@Suite(.serialized)
struct TestSeatInputTests {
    private static let keyA: UInt16 = 30

    @MainActor
    private final class Keys: NucleusDesktopSeatDelegate {
        var pressed: [PhysicalKey] = []
        func seat(_ seat: NucleusDesktopSeat, didProduce event: ApplicationInputEvent) {
            if event.kind == .keyDown { pressed.append(event.key) }
        }
    }

    @Test func gpuDRM_aKeyStruckOnTheTestSeatReachesTheFocusedClientAndNotTheDesktop() throws {
        guard let seatName = ProcessInfo.processInfo.environment["NUCLEUS_TEST_SEAT"],
            let displayNode = ProcessInfo.processInfo.environment["NUCLEUS_TEST_DRM_DISPLAY_NODE"]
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
        let seat = try #require(NucleusDesktopSeat(client: client.connection))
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
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while keys.pressed.isEmpty, ContinuousClock.now < deadline {
            fixture.desktop.wayland.drainLibinput()
            keyboard.strike(Self.keyA)
            for _ in 0..<10 {
                usleep(5_000)
                fixture.desktop.wayland.drainLibinput()
                client.pump(fixture)
            }
        }
        #expect(keys.pressed.first == PhysicalKey(linuxEvdevCode: UInt32(Self.keyA)))
    }
}
#endif
