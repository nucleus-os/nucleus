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
        ///
        /// The session's shell draws nothing: the native bar redraws as its
        /// clock's minute changes and can share one more image then, which
        /// the compositor's open files would count.
        @Test func windowsKeepTheirContentWhenTheRenderDeviceIsLost() async throws {
            let fixture = URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent().appendingPathComponent("SessionFixture")
            try await TestSession.run(shell: fixture.path, deviceLoss: true) { session in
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
                let compositor = try #require(session.processID(of: "BitmeadowCompositor"))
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
                /// What the compositor's open files are, each counted: the lost
                /// devices' render nodes, memory and sync files close with
                /// them.
                func openFiles() throws -> [String: Int] {
                    let directory = "/proc/\(compositor)/fd"
                    var files: [String: Int] = [:]
                    for descriptor in try FileManager.default.contentsOfDirectory(atPath: directory)
                    {
                        let target =
                            (try? FileManager.default.destinationOfSymbolicLink(
                                atPath: "\(directory)/\(descriptor)")) ?? "<closed>"
                        // An anonymous file's name carries its inode, which
                        // changes when it is opened again. A DMA-BUF is told
                        // by who exported it and its size.
                        var kind = target.replacing(/:\[\d+\]$/, with: "")
                        if kind == "/dmabuf:",
                            let info = try? String(
                                contentsOfFile: "/proc/\(compositor)/fdinfo/\(descriptor)",
                                encoding: .utf8)
                        {
                            let fields = info.split(separator: "\n").filter {
                                $0.hasPrefix("exp_name") || $0.hasPrefix("size")
                            }
                            kind +=
                                " "
                                + fields.map {
                                    $0.split(whereSeparator: \.isWhitespace).joined(separator: "=")
                                }
                                .joined(separator: " ")
                        }
                        files[kind, default: 0] += 1
                    }
                    return files
                }
                /// What `after` holds more or fewer of than `before`.
                func change(from before: [String: Int], to after: [String: Int]) -> [String: Int] {
                    Set(before.keys).union(after.keys).reduce(into: [:]) { change, kind in
                        let difference = after[kind, default: 0] - before[kind, default: 0]
                        if difference != 0 { change[kind] = difference }
                    }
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
                    try await session.losingRenderDevice {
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
                        session.processID(of: "BitmeadowCompositor") == compositor,
                        "loss \(cycle): the compositor process did not survive")
                    let files = try openFiles()
                    #expect(
                        files.values.reduce(0, +) == filesBefore.values.reduce(0, +),
                        """
                        loss \(cycle): the compositor's open files changed by \
                        \(change(from: filesBefore, to: files))
                        """)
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

                let lost = try await session.losingRenderDevice {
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

        /// A display unplugged just before the frame that loses the device
        /// goes while the device is replaced, and the other display keeps
        /// every window: the idle ones as their clients sent them and the
        /// animated one's new image. The held image is not released, and the
        /// display that went shows again once plugged in.
        @Test func aDisplayUnpluggedAsTheDeviceIsLostGoesAndTheOtherKeepsItsWindows()
            async throws
        {
            try await TestSession.run(connectors: 2, deviceLoss: true) { session in
                let idle = try DeliveryClient(
                    session, width: 560, height: 400, verifyPixels: false, fill: Self.idleColor)
                let held = try DeliveryClient(
                    session, width: 400, height: 280, verifyPixels: false, fill: Self.heldColor,
                    gpu: true)
                let animated = try DeliveryClient(
                    session, width: 240, height: 160, verifyPixels: false,
                    fill: Self.animatedColor(0))
                let compositor = try #require(session.processID(of: "BitmeadowCompositor"))
                let outputs = try session.outputs().filter(\.enabled)
                try #require(outputs.count == 2, "the session shows \(outputs.count) displays")
                for output in outputs { try await session.awaitQuiet(output.id) }
                // The windows open on one display, and the other goes.
                let captures = try outputs.map { try session.capture($0.id) }
                let showing = try #require(
                    captures.firstIndex { Self.region(of: Self.idleColor, in: $0) != nil },
                    "no display shows the windows")
                let kept = outputs[showing].id
                let gone = outputs[1 - showing]
                let expected = [
                    Self.region(of: Self.idleColor, in: captures[showing]),
                    Self.region(of: Self.heldColor, in: captures[showing]),
                    Self.region(of: Self.animatedColor(0), in: captures[showing]),
                ]
                try #require(
                    !expected.contains(nil),
                    """
                    the windows are not all shown: \
                    \(captures[showing].keep(named: "device-loss-unplug-first"))
                    """)
                let connector = try #require(
                    session.connectorNames.firstIndex(of: gone.name),
                    "\(gone.name) names no connector of the session's")
                let heldBuffer = held.attachedBuffer
                _ = try idle.pendingEvents()
                _ = try held.pendingEvents()

                try await session.losingRenderDevice {
                    try await session.unplug(connector: connector)
                    _ = try animated.present(fill: Self.animatedColor(1))
                }
                let deadline = ContinuousClock.now.advanced(by: .seconds(10))
                while try session.outputs().contains(where: { $0.id == gone.id }),
                    ContinuousClock.now < deadline
                {
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(try session.outputs().map(\.id) == [kept])
                try await session.awaitQuiet(kept)
                let capture = try session.capture(kept)
                let shown = [
                    Self.region(of: Self.idleColor, in: capture),
                    Self.region(of: Self.heldColor, in: capture),
                    Self.region(of: Self.animatedColor(1), in: capture),
                ]
                #expect(
                    shown == expected,
                    """
                    the windows showed \(shown), not \(expected): \
                    \(capture.keep(named: "device-loss-unplug"))
                    """)
                let released = try held.pendingEvents().filter {
                    $0.objectId == heldBuffer && $0.opcode == 0
                }
                #expect(released.isEmpty, "the held image was released while shown")
                #expect(
                    session.processID(of: "BitmeadowCompositor") == compositor,
                    "the compositor process did not survive")
                let replaced =
                    session.log.components(separatedBy: "render device replaced").count - 1
                #expect(replaced == 1, "the compositor replaced its device \(replaced) times")

                try await session.plug(connector: connector)
                let returning = ContinuousClock.now.advanced(by: .seconds(10))
                let returned = {
                    try session.outputs().first { $0.name == gone.name && $0.enabled }
                }
                while try returned() == nil, ContinuousClock.now < returning {
                    try await Task.sleep(for: .milliseconds(50))
                }
                let back = try #require(try returned(), "\(gone.name) did not return")
                try await session.awaitQuiet(back.id)
                _ = try session.capture(back.id)
            }
        }

        /// A held image the replacement device cannot import leaves the
        /// screen, its client gets the image back once and the idle client
        /// hears nothing. The other windows keep their content, and the
        /// client's next image shows where the held one did.
        @Test func aHeldImageTheNewDeviceCannotImportLeavesUntilItsClientCommits()
            async throws
        {
            try await TestSession.run(deviceLoss: true) { session in
                let output = try #require(try session.outputs().first(where: \.enabled)?.id)
                let idle = try DeliveryClient(
                    session, width: 560, height: 400, verifyPixels: false, fill: Self.idleColor)
                let held = try DeliveryClient(
                    session, width: 400, height: 280, verifyPixels: false, fill: Self.heldColor,
                    gpu: true)
                let animated = try DeliveryClient(
                    session, width: 240, height: 160, verifyPixels: false,
                    fill: Self.animatedColor(0))
                let compositor = try #require(session.processID(of: "BitmeadowCompositor"))
                try await session.awaitQuiet(output)
                let first = try session.capture(output)
                let regions = [
                    Self.region(of: Self.idleColor, in: first),
                    Self.region(of: Self.heldColor, in: first),
                    Self.region(of: Self.animatedColor(0), in: first),
                ]
                guard case let .some(idleRegion) = regions[0],
                    case let .some(heldRegion) = regions[1],
                    case let .some(animatedRegion) = regions[2]
                else {
                    Issue.record(
                        """
                        the windows are not all shown: \
                        \(first.keep(named: "device-loss-refused-first"))
                        """)
                    return
                }
                let heldBuffer = held.attachedBuffer
                _ = try idle.pendingEvents()
                _ = try held.pendingEvents()

                try await session.refusingImports(width: 400, height: 280) {
                    try await session.losingRenderDevice {
                        _ = try animated.present(fill: Self.animatedColor(1))
                    }
                    try await session.awaitQuiet(output)
                }
                var capture = try session.capture(output)
                let leaving = ContinuousClock.now.advanced(by: .seconds(5))
                while Self.region(of: Self.heldColor, in: capture) != nil,
                    ContinuousClock.now < leaving
                {
                    try await Task.sleep(for: .milliseconds(50))
                    try await session.awaitQuiet(output)
                    capture = try session.capture(output)
                }
                #expect(
                    Self.region(of: Self.heldColor, in: capture) == nil,
                    """
                    the image the device could not import still shows: \
                    \(capture.keep(named: "device-loss-refused"))
                    """)
                let idleShown = Self.region(of: Self.idleColor, in: capture)
                #expect(
                    idleShown.map { [$0.minX, $0.minY, $0.maxX, $0.maxY] }
                        == [idleRegion.minX, idleRegion.minY, idleRegion.maxX, idleRegion.maxY],
                    "the idle window showed \(String(describing: idleShown)), not \(idleRegion)")
                let animatedShown = Self.region(of: Self.animatedColor(1), in: capture)
                #expect(
                    animatedShown == animatedRegion,
                    "the animated window showed \(String(describing: animatedShown))")
                let released = try held.pendingEvents().filter {
                    $0.objectId == heldBuffer && $0.opcode == 0
                }
                #expect(released.count == 1, "the held image was released \(released.count) times")
                let idleEvents = try idle.pendingEvents()
                #expect(idleEvents.isEmpty, "the idle client heard \(idleEvents.count) events")
                #expect(
                    session.processID(of: "BitmeadowCompositor") == compositor,
                    "the compositor process did not survive")
                let replaced =
                    session.log.components(separatedBy: "render device replaced").count - 1
                #expect(replaced == 1, "the compositor replaced its device \(replaced) times")

                // The client's next image imports and shows where the held
                // one did.
                _ = try held.present(fill: Self.heldColor)
                try await session.awaitQuiet(output)
                let fresh = try session.capture(output)
                #expect(
                    Self.region(of: Self.heldColor, in: fresh) == heldRegion,
                    """
                    the client's next image showed \
                    \(String(describing: Self.region(of: Self.heldColor, in: fresh))), \
                    not \(heldRegion): \(fresh.keep(named: "device-loss-refused-fresh"))
                    """)
            }
        }

        /// Whether `capture` shows the idle window or the held one.
        static func showsWindows(_ capture: TestCapture) -> Bool {
            region(of: idleColor, in: capture) != nil || region(of: heldColor, in: capture) != nil
        }

        /// Enable the short timeout only once the test can observe the
        /// unlocked session. Startup itself can take more than four seconds.
        static func startIdleLock(in session: TestSession) throws {
            session.keyboard.strike(42)  // Shift
            try session.configure(
                #"{"config_version": 1, "shell": {"idle_timeout_seconds": 4}}"#)
            // The first write can create the directory before the session
            // has a watch on it. A watch that already delivered the change
            // makes this reload a validation of the same configuration.
            let response = try session.client.send(.reloadConfiguration)
            try #require(response == .completed || response == .validation([]), "\(response)")
        }

        static func openWindow(in session: TestSession, fill: UInt32 = idleColor) throws
            -> DeliveryClient
        {
            try DeliveryClient(
                session, width: 560, height: 400, verifyPixels: false, fill: fill)
        }

        /// A locked session stays locked when the device is lost: the
        /// display shows the lock screen again once the device is replaced,
        /// and never a window, and no client draws anything new.
        @Test func aLockedSessionStaysLockedWhenTheDeviceIsLost() async throws {
            try await TestSession.run(deviceLoss: true) { session in
                let output = try #require(try session.outputs().first(where: \.enabled)?.id)
                let idle = try Self.openWindow(in: session)
                let held = try DeliveryClient(
                    session, width: 400, height: 280, verifyPixels: false, fill: Self.heldColor,
                    gpu: true)
                let compositor = try #require(session.processID(of: "BitmeadowCompositor"))
                try await session.awaitQuiet(output)
                let open = try session.capture(output)
                try #require(
                    Self.region(of: Self.idleColor, in: open) != nil
                        && Self.region(of: Self.heldColor, in: open) != nil,
                    "the windows are not shown: \(open.keep(named: "device-loss-lock-open"))")
                // Without input the session locks, and the lock screen
                // covers the windows.
                try Self.startIdleLock(in: session)
                let locking = ContinuousClock.now.advanced(by: .seconds(20))
                var locked = open
                while Self.showsWindows(locked), ContinuousClock.now < locking {
                    try await Task.sleep(for: .milliseconds(250))
                    try await session.awaitQuiet(output)
                    locked = try session.capture(output)
                }
                try #require(
                    !Self.showsWindows(locked),
                    "the session did not lock: \(locked.keep(named: "device-loss-lock-locked"))")
                _ = try idle.pendingEvents()
                _ = try held.pendingEvents()

                // A copy of the output makes the compositor draw the frame
                // that loses the device.
                let lost = try await session.losingRenderDevice {
                    Result { try session.capture(output, source: .composited) }
                }
                guard case .failure = lost else {
                    Issue.record("the copy of the frame that lost the device succeeded")
                    return
                }
                try await session.awaitQuiet(output)
                let recovered = try session.capture(output)
                #expect(
                    !Self.showsWindows(recovered),
                    """
                    a window showed through the lock: \
                    \(recovered.keep(named: "device-loss-lock"))
                    """)
                #expect(
                    recovered.color(x: 0, y: 0) == locked.color(x: 0, y: 0),
                    """
                    the lock screen did not show again: its corner was \
                    \(locked.color(x: 0, y: 0)) and is \(recovered.color(x: 0, y: 0)): \
                    \(recovered.keep(named: "device-loss-lock"))
                    """)
                let events = try idle.pendingEvents() + held.pendingEvents()
                #expect(events.isEmpty, "the windows' clients heard \(events.count) events")
                #expect(
                    session.processID(of: "BitmeadowCompositor") == compositor,
                    "the compositor process did not survive")
                let replaced =
                    session.log.components(separatedBy: "render device replaced").count - 1
                #expect(replaced == 1, "the compositor replaced its device \(replaced) times")
            }
        }
    }
}
