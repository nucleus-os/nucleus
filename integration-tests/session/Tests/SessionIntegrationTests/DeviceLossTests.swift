import Foundation
import SessionTestSupport
import Testing
import WaylandTestSupport

extension SessionTests {
    /// The compositor keeps its windows when its render device is lost. The
    /// device-loss layer fails the compositor's queue submission as a driver
    /// that lost the device does, and the compositor replaces the device in
    /// the same process: every window shows what its client last sent, and
    /// no client commits again or reconnects.
    @MainActor
    @Suite(.kmsTier)
    struct DeviceLossTests {
        /// The colors of the idle window in shared memory and of the window
        /// whose client holds its GPU image.
        static let idleColor: UInt32 = 0xff_20_60_a0
        static let heldColor: UInt32 = 0xff_a0_40_20

        /// The animated window's color at each step, which changes little.
        static func animatedColor(_ step: Int) -> UInt32 { 0xff_30_70_30 + UInt32(step) << 12 }

        /// Where `color` shows in a capture: the smallest rectangle holding
        /// every pixel of it, and how many there are.
        struct Region: Equatable, CustomStringConvertible {
            let minX: Int
            let minY: Int
            let maxX: Int
            let maxY: Int
            let count: Int

            var description: String { "\(count) pixels in (\(minX), \(minY))–(\(maxX), \(maxY))" }
        }

        static func region(of color: UInt32, in capture: TestCapture) -> Region? {
            let wanted = TestColor(
                red: UInt8(color >> 16 & 255), green: UInt8(color >> 8 & 255),
                blue: UInt8(color & 255))
            return capture.bounds(of: wanted).map {
                Region(minX: $0.minX, minY: $0.minY, maxX: $0.maxX, maxY: $0.maxY, count: $0.count)
            }
        }

        /// An idle window in shared memory, an idle window whose client
        /// holds its GPU image and an animated window. Each of the three
        /// losses the compositor replaces within a minute happens in the
        /// frame that carries the animated window's next image. Afterward
        /// every pixel of the idle windows shows what it showed, the animated
        /// window shows its new image where the old one was, the held image
        /// is not released and keyboard input still reaches the focused
        /// window. The held image is released once, when its client
        /// attaches the next.
        @Test func windowsKeepTheirContentWhenTheRenderDeviceIsLost() async throws {
            try await TestSession.run(deviceLoss: true) { session in
                let output = try #require(try session.outputs().first(where: \.enabled)?.id)
                // The session centers each new window, so each is smaller
                // than the one before and leaves a band of it in view.
                let idle = try DeliveryClient(
                    session, width: 560, height: 400, verifyPixels: false, fill: Self.idleColor)
                let held = try DeliveryClient(
                    session, width: 400, height: 280, verifyPixels: false, fill: Self.heldColor,
                    gpu: true)
                let animated = try DeliveryClient(
                    session, width: 240, height: 160, verifyPixels: false,
                    fill: Self.animatedColor(0))
                let compositor = try #require(session.processID(of: "NucleusCompositor"))
                try await session.awaitQuiet(output)
                let first = try session.capture(output)
                let idleRegion = try #require(
                    Self.region(of: Self.idleColor, in: first),
                    "the idle window is not shown: \(first.keep(named: "device-loss-first"))")
                let heldRegion = try #require(
                    Self.region(of: Self.heldColor, in: first),
                    "the held window is not shown: \(first.keep(named: "device-loss-first"))")
                let animatedRegion = try #require(
                    Self.region(of: Self.animatedColor(0), in: first),
                    "the animated window is not shown: \(first.keep(named: "device-loss-first"))")
                /// The compositor's open files: the lost devices' render
                /// nodes, memory and sync files close with them.
                func openFiles() throws -> Int {
                    try FileManager.default.contentsOfDirectory(atPath: "/proc/\(compositor)/fd")
                        .count
                }
                // A window that commits while its last image is shown takes a
                // second snapshot of shared memory, which stays for the next.
                _ = try animated.present(fill: Self.animatedColor(0))
                try await session.awaitQuiet(output)
                let filesBefore = try openFiles()
                let expected: [Region?] = [idleRegion, heldRegion, animatedRegion]
                let heldBuffer = held.attachedBuffer
                _ = try idle.pendingEvents()
                _ = try held.pendingEvents()

                for cycle in 1...3 {
                    try session.losingRenderDevice {
                        _ = try animated.present(fill: Self.animatedColor(cycle))
                    }
                    try await session.awaitQuiet(output)
                    let capture = try session.capture(output)
                    let shown = [
                        Self.region(of: Self.idleColor, in: capture),
                        Self.region(of: Self.heldColor, in: capture),
                        Self.region(of: Self.animatedColor(cycle), in: capture),
                    ]
                    #expect(
                        shown == expected,
                        """
                        loss \(cycle): the windows showed \(shown), not \(expected): \
                        \(capture.keep(named: "device-loss-\(cycle)"))
                        """)
                    let idleEvents = try idle.pendingEvents()
                    let heldEvents = try held.pendingEvents()
                    #expect(
                        idleEvents.isEmpty && heldEvents.isEmpty,
                        """
                        loss \(cycle): the idle clients heard \
                        \(idleEvents.map { [$0.objectId, UInt32($0.opcode)] }) and \
                        \(heldEvents.map { [$0.objectId, UInt32($0.opcode)] })
                        """)
                    #expect(
                        session.processID(of: "NucleusCompositor") == compositor,
                        "loss \(cycle): the compositor process did not survive")
                    let files = try openFiles()
                    #expect(
                        files == filesBefore,
                        "loss \(cycle): the compositor has \(files) files open, not \(filesBefore)")
                    _ = try animated.input(session)
                }
                let replaced =
                    session.log.components(separatedBy: "render device replaced").count - 1
                #expect(replaced == 3, "the compositor replaced its device \(replaced) times")

                // Attaching the second image ends the first one's attachment,
                // which the client hears of once.
                _ = try held.present(fill: Self.heldColor)
                let released = try held.pendingEvents().filter {
                    $0.objectId == heldBuffer && $0.opcode == 0
                }
                #expect(released.isEmpty, "the held image was released again")
            }
        }

        /// A screen copy asked for in the frame that loses the device fails,
        /// as that frame never reached memory, and the copy asked for next
        /// shows each window as its client last sent it.
        @Test func aCopyOfTheLostFrameFailsAndTheNextShowsTheWindows() async throws {
            try await TestSession.run(deviceLoss: true) { session in
                let output = try #require(try session.outputs().first(where: \.enabled)?.id)
                let idle = try DeliveryClient(
                    session, width: 560, height: 400, verifyPixels: false, fill: Self.idleColor)
                let held = try DeliveryClient(
                    session, width: 400, height: 280, verifyPixels: false, fill: Self.heldColor,
                    gpu: true)
                try await session.awaitQuiet(output)
                let first = try session.capture(output, source: .composited)
                let expected = [
                    Self.region(of: Self.idleColor, in: first),
                    Self.region(of: Self.heldColor, in: first),
                ]
                try #require(
                    !expected.contains(nil),
                    "the windows are not shown: \(first.keep(named: "device-loss-copy-first"))")
                _ = try idle.pendingEvents()
                _ = try held.pendingEvents()

                let lost = try session.losingRenderDevice {
                    Result { try session.capture(output, source: .composited) }
                }
                guard case .failure(let failure) = lost else {
                    Issue.record("the copy of the frame that lost the device succeeded")
                    return
                }
                #expect(
                    "\(failure)".contains("the copy of output"),
                    "the copy of the lost frame failed otherwise: \(failure)")

                try await session.awaitQuiet(output)
                let next = try session.capture(output, source: .composited)
                let shown = [
                    Self.region(of: Self.idleColor, in: next),
                    Self.region(of: Self.heldColor, in: next),
                ]
                #expect(
                    shown == expected,
                    """
                    after the loss the windows showed \(shown), not \(expected): \
                    \(next.keep(named: "device-loss-copy-next"))
                    """)
                let events = try idle.pendingEvents() + held.pendingEvents()
                #expect(events.isEmpty, "the idle clients heard \(events.count) events")
            }
        }
    }
}
