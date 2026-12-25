import Foundation
import ControlProtocol
import NucleusPresentation
import SessionTestSupport
import Testing

extension SessionTests {
    /// Two vkms connectors side by side at different refresh rates and
    /// scales: each output paces to its own refresh, a window takes the scale
    /// and the frame callbacks of the output it moves to, and a connector
    /// that goes away hands its windows to the one that stays. A session on
    /// two vkms devices drives both from one GPU, and neither device's
    /// display waits for the other's.
    @MainActor
    @Suite(.kmsTier)
    struct OutputsTests {
        /// The first connector at its listed 60 Hz and scale 1; the second
        /// beside it at a generated 75 Hz and scale 2. The pointer moves one
        /// logical pixel per device unit.
        private static let configuration = """
            {"config_version": 1,
             "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}},
             "outputs": [
                {"name": "@CONNECTOR-1@", "position": {"x": 0, "y": 0}},
                {"name": "@CONNECTOR-2@", "position": {"x": 1024, "y": 0}, "scale": 2,
                 "mode": {"width": 1024, "height": 768, "refresh": 75, "custom": true}}
             ]}
            """

        /// kitty, redrawing all the time: its shell prints in the body color,
        /// so the window changes at every frame callback it is given and
        /// looks the same.
        private static let busyShell = ["sh", "-c", "while :; do printf .; sleep 0.002; done"]

        /// kitty drawing at every frame callback, without its own repaint
        /// and input delays.
        private static let everyFrame = ["repaint_delay=0", "input_delay=0", "sync_to_monitor=yes"]

        @Test func eachOutputRunsItsModeAndPacesToItsRefresh() async throws {
            try await TestSession.run(connectors: 2, configuration: Self.configuration) { session in
                let (slow, fast) = try Self.outputs(of: session)
                #expect(!slow.customMode)
                #expect(abs(Int(slow.mode.refreshMillihertz) - 60_000) <= 100)
                #expect(fast.customMode, "\(fast.name) runs \(fast.mode), not a custom mode")
                #expect(fast.mode.width == 1024 && fast.mode.height == 768)
                #expect(fast.mode.refreshMillihertz == 74_900)
                #expect(fast.modeError == nil, "\(fast.modeError ?? "")")
                #expect(fast.scale == 2 && fast.x == 1024)

                // A kitty on each output, redrawing.
                _ = try Kitty.launch(
                    in: session, title: "outputs-slow", command: Self.busyShell,
                    options: Self.everyFrame)
                _ = try await session.awaitWindow {
                    $0.title == "outputs-slow" && $0.output == slow.id && !$0.animating
                }
                _ = try Kitty.launch(
                    in: session, title: "outputs-fast", command: Self.busyShell,
                    options: Self.everyFrame)
                let right = try await session.awaitWindow {
                    $0.title == "outputs-fast" && !$0.animating
                }
                try await Self.drag(right, onto: fast, in: session)
                _ = try await session.awaitWindow {
                    $0.id == right.id && $0.output == fast.id && !$0.animating
                }

                let presented = try await Self.presentations(in: session, seconds: 1.5)
                for output in [slow, fast] {
                    let refresh = 1e12 / Double(output.mode.refreshMillihertz)
                    Self.expectOwnRefresh(
                        presented[output.id] ?? [], refreshNs: refresh, name: output.name)
                }
            }
        }

        @Test func aWindowMovingBetweenOutputsTakesTheirScaleAndFrameCallbacks() async throws {
            try await TestSession.run(connectors: 2, configuration: Self.configuration) { session in
                let (slow, fast) = try Self.outputs(of: session)
                _ = try Kitty.launch(
                    in: session, title: "outputs-move", command: Self.busyShell,
                    options: Self.everyFrame)
                let window = try await session.awaitWindow {
                    $0.title == "outputs-move" && !$0.animating
                }
                #expect(window.output == slow.id)
                let onSlow = try await Self.awaitDrawn(window, at: 1, in: session)
                #expect(onSlow.preferredScale == 1)
                let before = try await Self.presentations(in: session, seconds: 1)
                // Callbacks at 60 Hz: the fast output, showing nothing new,
                // stays still.
                #expect((before[fast.id] ?? []).count <= 3)
                Self.expectOwnRefresh(
                    before[slow.id] ?? [],
                    refreshNs: 1e12 / Double(slow.mode.refreshMillihertz), name: slow.name)

                try await Self.drag(window, onto: fast, in: session)
                let moved = try await session.awaitWindow {
                    $0.id == window.id && $0.output == fast.id && !$0.animating
                }
                #expect(
                    moved.frame.x >= Double(fast.x),
                    "the window rests at \(moved.frame), not inside \(fast.name)")
                #expect(moved.preferredScale == 2)
                _ = try await Self.awaitDrawn(window, at: 2, in: session)

                // Now its callbacks come at 75 Hz: frames closer together than
                // the slow output could pace it to, which stays still.
                let after = try await Self.presentations(in: session, seconds: 1)
                Self.expectOwnRefresh(
                    after[fast.id] ?? [], refreshNs: 1e12 / 74_900, name: fast.name)
                #expect((after[slow.id] ?? []).count <= 3)
            }
        }

        /// Beside a 1024×768 output at 1.5, 682⅔ points wide, the second
        /// output is placed at the whole point 683, as output management
        /// reports it, and a window dragged across the sub-point gap reaches
        /// it.
        @Test func anOutputBesideAFractionalOneSitsAtAWholePoint() async throws {
            let configuration = """
                {"config_version": 1,
                 "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}},
                 "outputs": [
                    {"name": "@CONNECTOR-1@", "position": {"x": 0, "y": 0}, "scale": 1.5},
                    {"name": "@CONNECTOR-2@"}
                 ]}
                """
            try await TestSession.run(connectors: 2, configuration: configuration) { session in
                let (first, second) = try Self.outputs(of: session)
                #expect(first.scale == 1.5)
                #expect(
                    second.x == 683 && second.y == 0,
                    "\(second.name) is at \(second.x), \(second.y)")
                _ = try Kitty.launch(in: session, title: "outputs-cross")
                let window = try await session.awaitWindow {
                    $0.title == "outputs-cross" && !$0.animating
                }
                #expect(window.output == first.id)
                try await Self.drag(window, onto: second, in: session)
            }
        }

        @Test func aConnectorThatGoesAwayHandsItsWindowsToTheOther() async throws {
            try await TestSession.run(connectors: 2, configuration: Self.configuration) { session in
                let (slow, fast) = try Self.outputs(of: session)
                _ = try Kitty.launch(
                    in: session, title: "outputs-unplug", command: Self.busyShell,
                    options: Self.everyFrame)
                let window = try await session.awaitWindow {
                    $0.title == "outputs-unplug" && !$0.animating
                }
                try await Self.drag(window, onto: fast, in: session)
                _ = try await Self.awaitDrawn(window, at: 2, in: session)

                try await session.unplug(connector: Self.connectorIndex(of: fast, in: session))
                let rescued = try await session.awaitWindow(timeoutSeconds: 10) {
                    $0.id == window.id && $0.output == slow.id && !$0.animating
                        && $0.preferredScale == 1
                }
                #expect(try session.outputs().map(\.id) == [slow.id])
                let slowRect = (x: Double(slow.x), width: Double(slow.width))
                #expect(
                    rescued.frame.x >= slowRect.x
                        && rescued.frame.x + rescued.frame.width <= slowRect.x + slowRect.width,
                    "the window rests at \(rescued.frame), outside \(slow.name)")
                _ = try await Self.awaitDrawn(window, at: 1, in: session)

                // It presents there at the slow output's pace.
                let presented = try await Self.presentations(in: session, seconds: 1)
                Self.expectOwnRefresh(
                    presented[slow.id] ?? [],
                    refreshNs: 1e12 / Double(slow.mode.refreshMillihertz), name: slow.name)

                try await session.plug(connector: Self.connectorIndex(of: fast, in: session))
                let deadline = Date().addingTimeInterval(10)
                while try session.outputs().count < 2, Date() < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                let returned = try #require(try session.outputs().first { $0.name == fast.name })
                #expect(returned.customMode && returned.x == 1024 && returned.scale == 2)
            }
        }

        /// A device of one connector, then a device of two, side by side.
        private static let twoDevices = """
            {"config_version": 1,
             "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}},
             "outputs": [
                {"name": "@CONNECTOR-1@", "position": {"x": 0, "y": 0}},
                {"name": "@CONNECTOR-2@", "position": {"x": 1024, "y": 0}},
                {"name": "@CONNECTOR-3@", "position": {"x": 2048, "y": 0}}
             ]}
            """

        /// One GPU renders for two display devices, each with a thread of its
        /// own: while one device's thread stands still, the other's outputs
        /// go on flipping, and a connector of one that goes away hands its
        /// windows on while the rest present.
        @Test func twoDisplayDevicesPresentWithoutWaitingForEachOther() async throws {
            try await TestSession.run(
                connectors: 1, secondDeviceConnectors: 2, configuration: Self.twoDevices
            ) { session in
                let names = session.connectorNames
                try #require(names.count == 3 && session.displayNodes.count == 2)
                let outputs = try session.outputs()
                // Each device numbers its connector objects alike, and the
                // outputs stay apart.
                #expect(outputs.map(\.name).sorted() == names.sorted())
                #expect(Set(outputs.map(\.id)).count == 3, "\(outputs.map(\.id))")
                let lone = try #require(outputs.first { $0.name == names[0] })
                let paired = try #require(outputs.first { $0.name == names[1] })

                // A kitty redrawing on each device's first output.
                _ = try Kitty.launch(
                    in: session, title: "devices-lone", command: Self.busyShell,
                    options: Self.everyFrame)
                _ = try await session.awaitWindow {
                    $0.title == "devices-lone" && $0.output == lone.id && !$0.animating
                }
                _ = try Kitty.launch(
                    in: session, title: "devices-paired", command: Self.busyShell,
                    options: Self.everyFrame)
                let window = try await session.awaitWindow {
                    $0.title == "devices-paired" && !$0.animating
                }
                try await Self.drag(window, onto: paired, in: session)
                let both = try await Self.presentations(in: session, seconds: 1)
                for output in [lone, paired] {
                    #expect(both[output.id]?.isEmpty == false, "\(output.name) presented nothing")
                }

                // The second device's thread stands still: its outputs flip no
                // more, and the first device's go on.
                let hold = try await ThreadHold.idle(
                    .display(session.displayNodes[1]), in: session)
                defer { hold.release() }
                let held = try await Self.presentations(in: session, seconds: 1)
                hold.release()
                #expect(
                    (held[lone.id] ?? []).count >= 2,
                    "\(lone.name) waited for the other device's display")
                #expect(
                    (held[paired.id] ?? []).allSatisfy { $0 < hold.startNs },
                    "a stopped display reported a flip")
                let after = try await Self.presentations(in: session, seconds: 1)
                #expect(
                    after[paired.id]?.isEmpty == false,
                    "\(paired.name) presented nothing once its display went on")

                // Unplugged, the second device's first connector hands its
                // window on, and both devices' remaining outputs present.
                try await session.unplug(connector: 1)
                let rescued = try await session.awaitWindow(timeoutSeconds: 10) {
                    $0.id == window.id && $0.output != nil && $0.output != paired.id
                        && !$0.animating
                }
                let left = try session.outputs().map(\.name).sorted()
                #expect(left == [names[0], names[2]].sorted())
                let remaining = try await Self.presentations(in: session, seconds: 1)
                for output in Set([lone.id, rescued.output!]) {
                    #expect(remaining[output]?.isEmpty == false, "\(output) presented nothing")
                }
            }
        }

        /// A display device the session starts without a display stays
        /// closed. Its first display connecting opens it and lights an
        /// output; its last leaving closes its node, while the other device
        /// goes on presenting; and the next connection opens it again.
        @Test func aDisplayDeviceOpensWithItsFirstDisplayAndClosesWithItsLast() async throws {
            try await TestSession.run(
                connectors: 1, secondDeviceConnectors: 2, configuration: Self.twoDevices,
                unplugged: [1, 2]
            ) { session in
                let names = session.connectorNames
                try #require(names.count == 3 && session.displayNodes.count == 2)
                let node = session.displayNodes[1]
                let compositor = try #require(session.processID(of: "NucleusCompositor"))
                @MainActor func open() -> Bool {
                    TestSession.holders(of: node).contains { $0.hasPrefix("\(compositor) ") }
                }
                #expect(try session.outputs().map(\.name) == [names[0]])
                #expect(!open(), "the session opened a display device with no display")

                for round in 1...2 {
                    try await session.plug(connector: 1)
                    let lit = try await Self.awaitOutputs([names[0], names[1]], in: session)
                    #expect(open(), "round \(round): the device that lit is not open")
                    let added = try #require(lit.first { $0.name == names[1] })
                    try await Self.awaitPresented(added, in: session)

                    try await session.unplug(connector: 1)
                    let left = try await Self.awaitOutputs([names[0]], in: session)
                    let deadline = Date().addingTimeInterval(10)
                    while open(), Date() < deadline {
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    #expect(!open(), "round \(round): the device's last display left it open")
                    // The pointer moving on the first device's output has it
                    // present again.
                    let before = try #require(
                        try session.frames().first { $0.output == left[0].id }
                    ).presentedFrames
                    for _ in 0..<4 {
                        session.pointer.move(dx: 8, dy: 8)
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    try await Self.awaitPresented(left[0], since: before, in: session)
                }
            }
        }

        /// The configuration of `twoDevices`, with the second device's
        /// displays off.
        private static let secondDeviceOff = """
            {"config_version": 1,
             "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}},
             "outputs": [
                {"name": "@CONNECTOR-1@", "position": {"x": 0, "y": 0}},
                {"name": "@CONNECTOR-2@", "enabled": false},
                {"name": "@CONNECTOR-3@", "enabled": false}
             ]}
            """

        /// A display device is open only while it shows a display: one whose
        /// displays are all off closes its node though they stay connected and
        /// listed, and another display connecting to it, also off, is read
        /// and listed but leaves it closed.
        @Test func aDisplayDeviceWhoseDisplaysAreOffClosesItsNode() async throws {
            try await TestSession.run(
                connectors: 1, secondDeviceConnectors: 2, configuration: Self.secondDeviceOff,
                unplugged: [2]
            ) { session in
                let names = session.connectorNames
                try #require(names.count == 3 && session.displayNodes.count == 2)
                let node = session.displayNodes[1]
                let compositor = try #require(session.processID(of: "NucleusCompositor"))
                @MainActor func open() -> Bool {
                    TestSession.holders(of: node).contains { $0.hasPrefix("\(compositor) ") }
                }
                let listed = try await Self.awaitOutputs(Array(names.prefix(2)), in: session)
                let lit = listed.filter(\.enabled)
                try #require(lit.map(\.name) == [names[0]])
                let deadline = Date().addingTimeInterval(10)
                while open(), Date() < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(!open(), "a display device whose displays are off is open")

                let before = try #require(
                    try session.frames().first { $0.output == lit[0].id }
                ).presentedFrames
                try await session.plug(connector: 2)
                // The hotplug is read through a node opened for it alone.
                let replugged = try await Self.awaitOutputs(names, in: session)
                #expect(replugged.filter(\.enabled).map(\.name) == [names[0]])
                let settled = Date().addingTimeInterval(10)
                while open(), Date() < settled {
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(!open(), "a display that connected off opened its device")
                for _ in 0..<4 {
                    session.pointer.move(dx: 8, dy: 8)
                    try await Task.sleep(for: .milliseconds(20))
                }
                try await Self.awaitPresented(lit[0], since: before, in: session)
            }
        }

        /// Its shell redraws all the time, and Enter ends it.
        private static let busyUntilEnter = [
            "sh", "-c", "while :; do printf .; sleep 0.002; done & head -n 1 > /dev/null; kill 0",
        ]
        private static let enter: UInt16 = 28

        /// The only display goes while a window draws at every frame, twice.
        /// The session keeps its windows, sends the keyboard to the focused
        /// one and takes a new one while it has no display. Once the display
        /// is back it shows the idle window as it was, and what opened
        /// meanwhile draws and takes input.
        @Test func theLastDisplayGoesWhileAWindowDrawsAndComesBack() async throws {
            try await TestSession.run { session in
                let color = DeviceLossTests.idleColor
                let idle = try DeliveryClient(
                    session, width: 560, height: 400, verifyPixels: false, fill: color)
                let compositor = try #require(session.processID(of: "NucleusCompositor"))
                let name = try #require(try session.outputs().first?.name)
                var output = try #require(try session.outputs().first?.id)
                try await session.awaitQuiet(output)
                let shown = try #require(
                    DeviceLossTests.region(of: color, in: try session.capture(output)),
                    "the idle window is not shown")

                @MainActor func launch(_ title: String) throws {
                    _ = try Kitty.launch(
                        in: session, title: title, command: Self.busyUntilEnter,
                        options: Self.everyFrame)
                }
                @MainActor func endWithEnter(_ title: String) async throws {
                    session.keyboard.strike(Self.enter)
                    let deadline = Date().addingTimeInterval(10)
                    while try session.windows().contains(where: { $0.title == title }) {
                        guard Date() < deadline else {
                            throw TestSessionFailure(
                                "Enter did not reach \(title); windows: \(try session.windows())")
                        }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                }

                for round in 1...2 {
                    let before = "outputs-before-\(round)"
                    let during = "outputs-during-\(round)"
                    try launch(before)
                    _ = try await session.awaitWindow {
                        $0.title == before && $0.focused && !$0.animating
                    }
                    try await session.unplug(connector: 0)
                    _ = try await Self.awaitOutputs([], in: session)
                    try await endWithEnter(before)
                    try launch(during)
                    _ = try await session.awaitWindow { $0.title == during && $0.focused }

                    try await session.plug(connector: 0)
                    let returned = try await Self.awaitOutputs([name], in: session)[0]
                    output = returned.id
                    let window = try await session.awaitWindow {
                        $0.title == during && $0.output == output && !$0.animating
                    }
                    _ = try await Self.awaitDrawn(window, at: returned.scale, in: session)
                    try await Self.awaitPresented(returned, in: session)
                    try await endWithEnter(during)
                    try await session.awaitQuiet(output)
                    let capture = try session.capture(output)
                    let now = DeviceLossTests.region(of: color, in: capture)
                    #expect(
                        now == shown,
                        """
                        round \(round): the idle window shows \(String(describing: now)), not \
                        \(shown): \(capture.keep(named: "outputs-last-\(round)"))
                        """)
                }
                #expect(session.processID(of: "NucleusCompositor") == compositor)
                withExtendedLifetime(idle) {}
            }
        }

        /// A session without a display still locks once nobody uses it, and
        /// the display that comes back shows no window of it, from its first
        /// frame.
        @Test func aSessionLocksWithoutADisplayAndShowsNoWindowOnTheNext() async throws {
            try await TestSession.run(configuration: DeviceLossTests.locking) { session in
                let color = DeviceLossTests.idleColor
                let idle = try DeliveryClient(
                    session, width: 560, height: 400, verifyPixels: false, fill: color)
                let first = try #require(try session.outputs().first)
                try await session.awaitQuiet(first.id)
                session.keyboard.strike(42)
                try #require(
                    DeviceLossTests.showsWindows(try session.capture(first.id)),
                    "the window is not shown")
                try await session.unplug(connector: 0)
                _ = try await Self.awaitOutputs([], in: session)
                try await Task.sleep(for: .seconds(7))
                try await session.plug(connector: 0)
                let returned = try await Self.awaitOutputs([first.name], in: session)[0]
                for _ in 0..<12 {
                    let capture = try session.capture(returned.id, source: .composited)
                    try #require(
                        !DeviceLossTests.showsWindows(capture),
                        "a window shows: \(capture.keep(named: "outputs-locked"))")
                    try await Task.sleep(for: .milliseconds(100))
                }
                withExtendedLifetime(idle) {}
            }
        }

        // MARK: Helpers

        /// Wait up to 10 s for the session's outputs to be those named.
        private static func awaitOutputs(
            _ names: [String], in session: TestSession
        ) async throws -> [ControlOutput] {
            let deadline = Date().addingTimeInterval(10)
            var outputs = try session.outputs()
            while outputs.map(\.name).sorted() != names.sorted(), Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
                outputs = try session.outputs()
            }
            guard outputs.map(\.name).sorted() == names.sorted() else {
                throw TestSessionFailure(
                    "the session's outputs are \(outputs.map(\.name)), not \(names)")
            }
            return outputs
        }

        /// Wait up to 10 s for `output` to present a frame after its
        /// `since`th.
        private static func awaitPresented(
            _ output: ControlOutput, since: UInt64 = 0, in session: TestSession
        ) async throws {
            let deadline = Date().addingTimeInterval(10)
            func presented() throws -> UInt64 {
                try session.frames().first { $0.output == output.id }?.presentedFrames ?? 0
            }
            while try presented() <= since, Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            guard try presented() > since else {
                throw TestSessionFailure("\(output.name) presented nothing after frame \(since)")
            }
        }

        /// The session's two outputs: its first connector, then its second.
        private static func outputs(
            of session: TestSession
        ) throws -> (slow: ControlOutput, fast: ControlOutput) {
            let outputs = try session.outputs()
            let names = session.connectorNames
            guard names.count == 2,
                let slow = outputs.first(where: { $0.name == names[0] }),
                let fast = outputs.first(where: { $0.name == names[1] })
            else {
                throw TestSessionFailure(
                    "the session's outputs are \(outputs.map(\.name)), not \(names)")
            }
            return (slow, fast)
        }

        /// The vkms connector index showing `output`.
        private static func connectorIndex(
            of output: ControlOutput, in session: TestSession
        ) throws -> Int {
            guard let index = session.connectorNames.firstIndex(of: output.name) else {
                throw TestSessionFailure("\(output.name) names no connector of the session's")
            }
            return index
        }

        /// Drag `window` by its titlebar to the right until it lies wholly on
        /// `output`, and wait for it to rest. The drag watches the window
        /// rather than counting the pointer's motion.
        private static func drag(
            _ window: ControlWindow, onto output: ControlOutput, in session: TestSession
        ) async throws {
            let grab = (x: window.frame.x + window.frame.width / 2, y: window.frame.y + 14)
            session.pointer.move(dx: -10_000, dy: -10_000)
            session.pointer.move(dx: Int32(grab.x.rounded()), dy: Int32(grab.y.rounded()))
            try await Task.sleep(for: .milliseconds(30))
            session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
            let target = Double(output.x) + 40
            var arrived = false
            for step in 0..<400 {
                session.pointer.move(dx: 20, dy: 0)
                try await Task.sleep(for: .milliseconds(8))
                if step % 4 == 3,
                    let current = try session.windows().first(where: { $0.id == window.id }),
                    current.frame.x >= target
                {
                    arrived = true
                    break
                }
            }
            session.pointer.release(TestSeatInputDevice.Code.buttonLeft)
            guard arrived else {
                throw TestSessionFailure("dragging \(window.title) never reached \(output.name)")
            }
            _ = try await session.awaitWindow {
                $0.id == window.id && !$0.animating && $0.output == output.id
            }
        }

        /// Wait for `window`'s client to draw at `scale`.
        private static func awaitDrawn(
            _ window: ControlWindow, at scale: Double, in session: TestSession
        ) async throws -> ControlWindow {
            try await session.awaitWindow(timeoutSeconds: 10) {
                $0.id == window.id && $0.drawnScale.map { abs($0 - scale) < 0.01 } == true
            }
        }

        /// Each output's presentation times over the next `seconds`.
        private static func presentations(
            in session: TestSession, seconds: Double
        ) async throws -> [OutputID: [UInt64]] {
            let recorder = TestEventRecorder(session.client)
            try await recorder.awaitWatching()
            try await Task.sleep(for: .seconds(seconds))
            var times: [OutputID: [UInt64]] = [:]
            for event in recorder.stop() where event.kind == .framePresented {
                guard let output = event.output, let presentation = event.presentation else {
                    continue
                }
                times[output, default: []].append(presentation.presentationNanoseconds)
            }
            return times.mapValues { $0.sorted() }
        }

        /// Expect every interval between `times` to be a whole number of
        /// `refreshNs` periods, and one of them a single period: the output
        /// flipped only on its own vblanks, and can flip on each. How many
        /// it reached is a measurement, which a virtual display cannot give.
        private static func expectOwnRefresh(_ times: [UInt64], refreshNs: Double, name: String) {
            let intervals = zip(times, times.dropFirst()).map { Double($1 - $0) / refreshNs }
            for periods in intervals {
                #expect(
                    periods >= 0.99 && abs(periods - periods.rounded()) < 0.05,
                    "\(name) flipped \(periods) refreshes of \(refreshNs) ns apart")
            }
            #expect(
                intervals.contains { $0.rounded() == 1 },
                "\(name) never flipped on consecutive refreshes over \(times.count) frames")
        }
    }
}
