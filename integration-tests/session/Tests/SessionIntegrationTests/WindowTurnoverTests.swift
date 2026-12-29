import ControlProtocol
import Foundation
import SessionTestSupport
import Testing

/// Use the same idle interval, input lead and independent output watch
/// for each physical window workload.
@MainActor
struct WindowTransition {
    let step: Int
    let advance: Bool
    let before: ControlOutputFrames
    let path: ControlDisplayPath?
    let trigger: UInt64
    let start: UInt64

    init(
        _ step: Int, total: Int, advance: Bool, session: TestSession,
        background: DeliveryClient, window: ControlWindow, drag: Bool = false,
        checkPixels: Bool = false
    ) async throws {
        self.step = step
        self.advance = advance
        let output = try #require(window.output)
        if !checkPixels {
            _ = try background.present(
                rows: 1400..<1424, progress: (step + 1, total))
            try await Task.sleep(for: .seconds(8))
        }
        path = drag ? try #require(try session.outputs().first { $0.id == output }?.path) : nil
        before = try #require(try session.frames().first { $0.output == output })
        trigger = monotonicNS()
        if advance {
            session.keyboard.strike(42)
            try await Task.sleep(for: .milliseconds(250))
        }
        start = monotonicNS()
    }

    func report(
        _ action: String, commit: UInt64, session: TestSession, recorder: TestEventRecorder
    ) async throws -> [ControlPresentation] {
        let output = before.output
        // Keep queries out of the animation. Bound the observation
        // with the output's counters and check the event stream.
        try await Task.sleep(for: .seconds(1))
        let after = try #require(try session.frames().first { $0.output == output })
        let latest = try #require(after.latest)
        let last = latest.presentationNanoseconds
        try #require(last >= start)
        TestSession.report(
            "Transition \(step) \(action) advance=\(advance) trigger=\(trigger) start=\(start) commit=\(commit) last=\(last) refresh=\(after.refreshNanoseconds) variable=\(after.variableRefresh)"
        )
        _ = try await recorder.awaitEvent {
            $0.kind == .framePresented && $0.output == output && $0.presentation == latest
        }
        let events = recorder.events.compactMap { event -> ControlPresentation? in
            guard event.kind == .framePresented, event.output == output,
                let frame = event.presentation,
                (start...last).contains(frame.presentationNanoseconds)
            else { return nil }
            return frame
        }
        let frames = events.filter { $0.composition != nil }
        try #require(events.last == latest)
        try #require(after.presentedFrames >= before.presentedFrames)
        try #require(UInt64(events.count) == after.presentedFrames - before.presentedFrames)
        try #require(!frames.isEmpty)
        if let path {
            let end = try #require(try session.outputs().first { $0.id == output }?.path)
            try #require(end.generation == path.generation)
            #expect(end.presentedDirect == path.presentedDirect)
            #expect(end.presented - path.presented == UInt64(frames.count))
            #expect(
                end.cursorPresented - path.cursorPresented == UInt64(events.count - frames.count))
        } else {
            #expect(frames.count == events.count)
        }
        if TestSession.measures {
            let records = frames.compactMap(\.composition)
            try #require(Set(records.map(\.generation)).count == 1)
            try #require(Set(records.map(\.submission)).count == records.count)
            try #require(!records.contains { $0.outcome == .virtual })
            let missed = records.count { $0.outcome == .missed }
            let scored = missed + records.count { $0.outcome == .onTime }
            let receipts = records.count { $0.outcome == .receipt }
            try #require(after.missedDeadlines >= before.missedDeadlines)
            #expect(after.missedDeadlines - before.missedDeadlines == UInt64(missed))
            TestSession.report(
                "Transition events \(events.count) primary=\(frames.count) missed=\(missed)/\(scored) receipts=\(receipts) unscored=\(frames.count - scored - receipts)"
            )
            // Encode only after the observation window. Keep missing times
            // absent and use the same primary identity as the frame inspector.
            let encoder = JSONEncoder()
            for frame in frames {
                let row = try encoder.encode(frame)
                TestSession.report(
                    "Transition frame \(step) \(String(decoding: row, as: UTF8.self))")
            }
        }
        return frames
    }
}

extension SessionTests {
    @MainActor @Suite
    struct WindowTurnoverTests {
        /// The first two replacements isolate resizing from a change of
        /// surface. The final sweep follows the same path in both directions.
        private static let sizes = [960, 480, 600, 720, 840, 960, 840, 720, 600, 480]

        /// Only the virtual output uses contrasting generation markers.
        private static let colors: [UInt32] = [0xff_24_58_94, 0xff_98_48_28]

        /// Remove only the fixture's virtual devices. A small gray marker
        /// moves along a dark band while the client waits for each feedback.
        @Test(.seatTier)
        func inputRemovalDuringPresentation() async throws {
            try await TestSession.run { session in
                let client = try DeliveryClient(
                    session, width: 960, height: 600, verifyPixels: false)
                let window = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                try await session.awaitQuiet(output)
                let refresh = try #require(
                    try session.frames().first { $0.output == output }?.refreshNanoseconds)
                var step = 0
                @MainActor func advance() throws -> UInt64 {
                    var strip = [UInt32](repeating: DeliveryClient.oddColor, count: 240)
                    strip[step % strip.count] = 0xff_60_60_60
                    step += 1
                    _ = try client.present(rows: 296..<304, chart: [strip])
                    return client.lastPresentation
                }
                for device in [session.keyboard, session.pointer] {
                    for _ in 0..<60 { _ = try advance() }
                    let before = client.lastPresentation
                    let removal = device.removeDuringPresentation(
                        after: .nanoseconds(Int64(refresh / 2)), now: monotonicNS)
                    var samples: [[UInt64]] = []
                    do {
                        for _ in 0..<60 {
                            let shown = try advance()
                            samples.append([client.lastCommitStart, shown, monotonicNS()])
                        }
                    } catch {
                        _ = await removal.value
                        throw error
                    }
                    let result = await removal.value
                    try #require(result.destroyed)
                    print(
                        "Removal \(device.name) start=\(result.start) end=\(result.end) "
                            + "before=\(before) refresh=\(refresh)")
                    for sample in samples.prefix(6) {
                        print("Removal commit-shown-received=\(sample)")
                    }
                    #expect(result.start >= before)
                    #expect(result.end < client.lastPresentation)
                    #expect(session.isRunning)
                }
            }
        }

        @Test(.seatTier)
        func residentDragAfterIdle() async throws {
            try await Self.residentDrag(checkPixels: false)
        }

        @Test(.kmsTier)
        func residentDragPreservesContent() async throws {
            try await Self.residentDrag(checkPixels: true)
        }

        /// Move the same mapped buffer in both directions. Keep capture,
        /// contrasting colors and geometry queries out of the timed motion.
        private static func residentDrag(checkPixels: Bool) async throws {
            let configuration = """
                {"config_version": 1, "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}}}
                """
            try await TestSession.run(configuration: configuration) { session in
                let background = try DeliveryClient(
                    session, width: 3840, height: 2160, verifyPixels: false)
                let base = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let output = try #require(base.output)
                let mode = try #require(try session.outputs().first { $0.id == output }?.mode)
                TestSession.report("Transition output=\(output.rawValue) mode=\(mode)")
                try await session.awaitQuiet(output)
                let reference = checkPixels ? try session.capture(output, source: .composited) : nil
                let ink: UInt32 = checkPixels ? Self.colors[0] : 0xff_34_34_34
                let client = try DeliveryClient(
                    session, width: 480, height: 300, verifyPixels: false, fill: ink)
                defer { withExtendedLifetime((client, background)) {} }
                var window = try await session.awaitWindow {
                    $0.id != base.id && $0.title == DeliveryClient.title && $0.focused
                        && !$0.animating
                }
                // The control service rate-limits all flips together. A
                // cursor-only flip can precede a scene flip by less than 1 ms.
                let recorder = TestEventRecorder(session.client, framesPerSecond: 1_000_000_000)
                try await recorder.awaitWatching()
                defer { _ = recorder.stop() }
                session.pointer.move(dx: -10_000, dy: -10_000)
                session.pointer.move(
                    dx: Int32((window.frame.x + window.frame.width / 2).rounded()),
                    dy: Int32((window.frame.y + 14).rounded()))
                for (step, dx) in [Int32(4), -4].enumerated() {
                    try await session.awaitQuiet(output)
                    let transition = try await WindowTransition(
                        step, total: 2, advance: step == 1, session: session,
                        background: background, window: base, drag: true, checkPixels: checkPixels)
                    var moves: [UInt64] = []
                    moves.reserveCapacity(30)
                    session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
                    do {
                        defer { session.pointer.release(TestSeatInputDevice.Code.buttonLeft) }
                        for _ in 0..<30 {
                            moves.append(monotonicNS())
                            session.pointer.move(dx: dx, dy: 0)
                            try await Task.sleep(for: .milliseconds(16))
                        }
                    }
                    TestSession.report("Resident drag \(step) dx=\(dx) moves=\(moves)")
                    let frames = try await transition.report(
                        "drag", commit: 0, session: session, recorder: recorder)
                    #expect(frames.count >= 2)
                    let previous = window
                    window = try await session.awaitWindow {
                        $0.id == previous.id && $0.output == output && $0.focused && !$0.animating
                            && abs($0.frame.x - previous.frame.x - Double(dx * 30)) <= 1
                    }
                    #expect(window.frame.y == previous.frame.y)
                    #expect(window.frame.width == previous.frame.width)
                    #expect(window.frame.height == previous.frame.height)
                    if let reference {
                        try await session.awaitQuiet(output)
                        let image = try session.capture(output, source: .composited)
                        try Self.check(image, window: window, width: 480, ink: ink)
                        let x = Int(previous.frame.x + (dx > 0 ? 48 : previous.frame.width - 48))
                        let y = Int(previous.frame.y + 160)
                        try #require(x >= 0 && x < image.width && y >= 0 && y < image.height)
                        #expect(image.color(x: x, y: y) == reference.color(x: x, y: y))
                    }
                }
            }
        }

        /// Drag a translucent window over a translucent panel that never
        /// changes: a small one, whose repairs are cheaper drawn whole, then
        /// one large enough to have the renderer keep an image of what lies
        /// beneath it. Everything shown is dark gray.
        @Test(.seatTier)
        func residentDragOverPanel() async throws {
            let configuration = """
                {"config_version": 1, "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}}}
                """
            try await TestSession.run(configuration: configuration) { session in
                let panel = try LayerPanel(
                    session, color: 0x40_0a_0a_0a, size: (3600, 1960), layer: .bottom)
                for (width, height) in [(480, 300), (1600, 1000)] {
                    let client = try DeliveryClient(
                        session, width: width, height: height, verifyPixels: false, control: .alpha,
                        fill: 0xff_34_34_34)
                    let window = try await session.awaitWindow {
                        $0.title == DeliveryClient.title && $0.focused && !$0.animating
                            && $0.frame.width == Double(width)
                    }
                    _ = try await client.opacityFrame(
                        window.frame, fresh: false, captureFrame: false, high: true)
                    try await Self.dragThereAndBack(window, in: session, over: "panel")
                    withExtendedLifetime(client) {}
                }
                withExtendedLifetime(panel) {}
            }
        }

        /// Drag a large translucent window over two larger ones that stand
        /// still, each with the glass of its title bar. Everything shown is
        /// dark gray.
        @Test(.seatTier)
        func residentDragOverWindows() async throws {
            let configuration = """
                {"config_version": 1, "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}}}
                """
            try await TestSession.run(configuration: configuration) { session in
                var clients: [DeliveryClient] = []
                var top: ControlWindow?
                for (width, height) in [(2600, 1500), (2400, 1400), (1600, 1000)] {
                    let client = try DeliveryClient(
                        session, width: width, height: height, verifyPixels: false, control: .alpha,
                        fill: 0xff_34_34_34)
                    let window = try await session.awaitWindow {
                        $0.title == DeliveryClient.title && $0.focused && !$0.animating
                            && $0.frame.width == Double(width)
                    }
                    _ = try await client.opacityFrame(
                        window.frame, fresh: false, captureFrame: false, high: true)
                    clients.append(client)
                    top = window
                }
                try await Self.dragThereAndBack(
                    try #require(top), in: session, over: "windows")
                withExtendedLifetime(clients) {}
            }
        }

        /// Drag opaque windows whose title bar covers half of one that stands
        /// still, and so takes the place of what that had filtered. Everything
        /// shown is dark gray.
        @Test(.seatTier)
        func residentDragAlongTitleBar() async throws {
            let configuration = """
                {"config_version": 1, "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}}}
                """
            try await TestSession.run(configuration: configuration) { session in
                var clients: [DeliveryClient] = []
                var still: ControlWindow?
                for (width, height) in [(2600, 1500), (2400, 1400), (480, 300), (960, 600)] {
                    clients.append(
                        try DeliveryClient(
                            session, width: width, height: height, verifyPixels: false,
                            fill: 0xff_34_34_34))
                    let window = try await session.awaitWindow {
                        $0.title == DeliveryClient.title && $0.focused && !$0.animating
                            && $0.frame.width == Double(width)
                    }
                    guard width < 2400, let y = still?.frame.y else {
                        still = window
                        continue
                    }
                    session.pointer.move(dx: -10_000, dy: -10_000)
                    session.pointer.move(
                        dx: Int32((window.frame.x + window.frame.width / 2).rounded()),
                        dy: Int32((window.frame.y + 14).rounded()))
                    session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
                    session.pointer.move(dx: 0, dy: Int32((y + 14 - window.frame.y).rounded()))
                    session.pointer.release(TestSeatInputDevice.Code.buttonLeft)
                    let placed = try await session.awaitWindow {
                        $0.id == window.id && !$0.animating && abs($0.frame.y - y - 14) <= 1
                    }
                    try await Self.dragThereAndBack(placed, in: session, over: "a title bar")
                }
                withExtendedLifetime(clients) {}
            }
        }

        /// Drag `window` by its title bar, two units every 16 ms. The way back
        /// covers only pixels that the way there drew.
        private static func dragThereAndBack(
            _ window: ControlWindow, in session: TestSession, over beneath: String
        ) async throws {
            let output = try #require(window.output)
            session.pointer.move(dx: -10_000, dy: -10_000)
            session.pointer.move(
                dx: Int32((window.frame.x + window.frame.width / 2).rounded()),
                dy: Int32((window.frame.y + 14).rounded()))
            for dx in [Int32(2), -2] {
                try await session.awaitQuiet(output)
                let start = monotonicNS()
                session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
                do {
                    defer { session.pointer.release(TestSeatInputDevice.Code.buttonLeft) }
                    for _ in 0..<60 {
                        session.pointer.move(dx: dx, dy: 0)
                        try await Task.sleep(for: .milliseconds(16))
                    }
                }
                TestSession.report(
                    """
                    Drag over \(beneath) width=\(Int(window.frame.width)) dx=\(dx) \
                    start=\(start) end=\(monotonicNS())
                    """)
                let x = window.frame.x + (dx > 0 ? 120 : 0)
                _ = try await session.awaitWindow {
                    $0.id == window.id && !$0.animating && abs($0.frame.x - x) <= 1
                }
            }
        }

        /// Drag a window a short way after the display has shown nothing new for
        /// a while. The first frame of each drag is the one to look at. The
        /// longer spells tell how long the display's refreshes stay where the
        /// last one put them. Everything shown is dark gray.
        @Test(.seatTier)
        func dragsAfterIdle() async throws {
            // A wall-clock tick on the panel can restart vblank callbacks
            // during the long pause. Keep the primary still between drags.
            let shell = URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent().appendingPathComponent("SessionFixture")
            let configuration = """
                {"config_version": 1, "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}}}
                """
            try await TestSession.run(configuration: configuration, shell: shell.path) { session in
                let client = try DeliveryClient(
                    session, width: 480, height: 300, verifyPixels: false, fill: 0xff_34_34_34)
                let window = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let output = try #require(window.output)
                session.pointer.move(dx: -10_000, dy: -10_000)
                session.pointer.move(
                    dx: Int32((window.frame.x + window.frame.width / 2).rounded()),
                    dy: Int32((window.frame.y + 14).rounded()))
                var dx: Int32 = 2
                // The longest pause can expire the clock fit. Return after
                // its two-second acquisition interval, before callbacks stop.
                for idle in [1500, 1500, 1500, 1500, 1500, 1500, 5000, 12000, 30000, 3000] {
                    try await session.awaitQuiet(output)
                    try await Task.sleep(for: .milliseconds(idle))
                    let start = monotonicNS()
                    session.pointer.press(TestSeatInputDevice.Code.buttonLeft)
                    for _ in 0..<20 {
                        session.pointer.move(dx: dx, dy: 0)
                        try await Task.sleep(for: .milliseconds(16))
                    }
                    session.pointer.release(TestSeatInputDevice.Code.buttonLeft)
                    TestSession.report("Drag after \(idle) ms start=\(start) end=\(monotonicNS())")
                    let x = window.frame.x + (dx > 0 ? 40 : 0)
                    _ = try await session.awaitWindow {
                        $0.id == window.id && !$0.animating && abs($0.frame.x - x) <= 1
                    }
                    dx = -dx
                }
                withExtendedLifetime(client) {}
            }
        }

        /// Exercise a new allocation on a stable surface separately from
        /// replacing the entire client at the same size. All content stays
        /// dark gray. Only size, lifetime and the progress strip change.
        @Test(.seatTier)
        func resizeAndTurnoverAfterIdle() async throws {
            try await TestSession.run { session in
                let background = try DeliveryClient(
                    session, width: 3840, height: 2160, verifyPixels: false)
                let base = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let output = try #require(base.output)
                let mode = try #require(try session.outputs().first { $0.id == output }?.mode)
                print("Transition output=\(output.rawValue) mode=\(mode)")
                let gray: UInt32 = 0xff_34_34_34
                var client = try DeliveryClient(
                    session, width: 480, height: 300, verifyPixels: false, fill: gray)
                let initial = try await session.awaitWindow {
                    $0.id != base.id && $0.title == DeliveryClient.title && $0.focused
                        && !$0.animating
                }
                try await session.awaitQuiet(output)
                let recorder = TestEventRecorder(session.client)
                try await recorder.awaitWatching()
                defer { _ = recorder.stop() }
                let actions: [(String, [Int])] = [
                    ("grow", [Self.sizes[0]]), ("shrink", [Self.sizes[1]]),
                    ("sweep", Array(Self.sizes.dropFirst(2))), ("replace", []),
                ]
                var id = initial.id
                for step in 0..<(actions.count * 2) {
                    let (action, widths) = actions[step % actions.count]
                    let transition = try await WindowTransition(
                        step, total: actions.count * 2, advance: step >= actions.count,
                        session: session, background: background, window: base)
                    var samples: [[UInt64]] = []
                    if widths.isEmpty {
                        client = try withExtendedLifetime(client) {
                            try DeliveryClient(
                                session, width: 480, height: 300, verifyPixels: false, fill: gray)
                        }
                        samples.append([
                            480, transition.start, client.lastCommitStart, client.lastPresentation,
                        ])
                    } else {
                        for width in widths {
                            let request = monotonicNS()
                            try client.replaceImage(width: width, height: width * 5 / 8, fill: gray)
                            samples.append([
                                UInt64(width), request, client.lastCommitStart,
                                client.lastPresentation,
                            ])
                        }
                    }
                    let frames = try await transition.report(
                        action, commit: samples[0][2], session: session, recorder: recorder)
                    for sample in samples {
                        print("Window change \(step) width-request-commit-flip=\(sample)")
                        #expect(frames.contains { $0.presentationNanoseconds == sample[3] })
                    }
                    let windows = try session.windows().filter {
                        $0.id != base.id && $0.title == DeliveryClient.title
                    }
                    try #require(windows.count == 1)
                    let window = windows[0]
                    #expect((window.id != id) == widths.isEmpty)
                    id = window.id
                    let width = widths.last ?? 480
                    #expect(window.frame.width - initial.frame.width == Double(width - 480))
                    #expect(
                        window.frame.height - initial.frame.height == Double(width * 5 / 8 - 300))
                }
                try reportCompositorUsage(session)
                withExtendedLifetime((background, client)) {}
            }
        }

        /// Disconnect a dark window as large as the output, so each frame of
        /// its departure draws nearly every pixel. Alternate steps strike a
        /// key first, as the other physical transitions do.
        @Test(.seatTier)
        func fullOutputDepartureAfterIdle() async throws {
            try await TestSession.run { session in
                let recorder = TestEventRecorder(session.client)
                try await recorder.awaitWatching()
                defer { _ = recorder.stop() }
                let steps = 6
                for step in 0..<steps {
                    var client: DeliveryClient? = try DeliveryClient(
                        session, width: 3840, height: 2160, verifyPixels: false)
                    let window = try await session.awaitWindow {
                        $0.title == DeliveryClient.title && $0.focused && !$0.animating
                    }
                    let output = try #require(window.output)
                    if step == 0 {
                        let mode = try #require(
                            try session.outputs().first { $0.id == output }?.mode)
                        TestSession.report("Transition output=\(output.rawValue) mode=\(mode)")
                    }
                    try await session.awaitQuiet(output)
                    let transition = try await WindowTransition(
                        step, total: steps, advance: step % 2 == 1, session: session,
                        background: try #require(client), window: window)
                    client = nil
                    let frames = try await transition.report(
                        "depart", commit: 0, session: session, recorder: recorder)
                    #expect(frames.count >= 2)
                    try await session.awaitQuiet(output)
                    #expect(try session.windows().allSatisfy { $0.id != window.id })
                }
                try reportCompositorUsage(session)
            }
        }

        @Test(.kmsTier)
        func replacementKeepsTheNewContentAndRevealsTheBackground() async throws {
            let configuration = """
                {"config_version": 1, "outputs": [{"name": "@CONNECTOR-1@",
                 "scale": 1, "mode": {"width": 1920, "height": 1080, "refresh": 60, "custom": true}}]}
                """
            try await TestSession.run(configuration: configuration) { session in
                let background = try DeliveryClient(
                    session, width: 1920, height: 1080, verifyPixels: false)
                defer { withExtendedLifetime(background) {} }
                let base = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                let output = try #require(base.output)
                try await session.awaitQuiet(output)
                let reference = try session.capture(output, source: .composited)
                var foreground: DeliveryClient? = try DeliveryClient(
                    session, width: 480, height: 300, verifyPixels: false, fill: Self.colors[0])
                let initial = try await session.awaitWindow {
                    $0.id != base.id && $0.title == DeliveryClient.title && $0.focused
                        && !$0.animating
                }
                try await session.awaitQuiet(output)
                let original = try session.capture(output, source: .composited)
                try Self.check(original, window: initial, width: 480, ink: Self.colors[0])
                for (index, width) in Self.sizes.enumerated() {
                    let ink = Self.colors[(index + 1) % 2]
                    let client = try #require(foreground)
                    try client.replaceImage(width: width, height: width * 5 / 8, fill: ink)
                    try await session.awaitQuiet(output, quiet: 0.1)
                    let current = try session.windows().first { $0.id == initial.id }
                    let window = try #require(current)
                    #expect(window.frame.x == initial.frame.x && window.frame.y == initial.frame.y)
                    #expect(window.frame.width - initial.frame.width == Double(width - 480))
                    #expect(
                        window.frame.height - initial.frame.height == Double(width * 5 / 8 - 300))
                    let image = try session.capture(output, source: .composited)
                    try Self.check(image, window: window, width: width, ink: ink)
                    if width == 480 {
                        // The right half of the previous large image must be gone.
                        let x = Int(window.frame.x) + 700
                        let y = Int(window.frame.y) + 230
                        try #require(x < image.width && y < image.height && x >= 0 && y >= 0)
                        #expect(image.color(x: x, y: y) == reference.color(x: x, y: y))
                    }
                }

                // Present the successor before dropping the previous client.
                // Hold one of two slots until both animations have settled.
                // Exhausting the ring must not block presentation.
                let recorder = TestRecorder(
                    session.client, output: output, width: 480, slots: 2, holdFirstFrame: true)
                try await recorder.awaitRecording()
                try await recorder.awaitFrame { _ in true }
                foreground = try withExtendedLifetime(foreground) {
                    try DeliveryClient(
                        session, width: 480, height: 300, verifyPixels: false, fill: Self.colors[1])
                }
                let shown = try #require(foreground?.lastPresentation)
                try await session.awaitQuiet(output)
                recorder.releaseFirstFrame()
                try await recorder.awaitFrame { $0.presentation?.presentationNanoseconds == shown }
                let successor = try await session.awaitWindow {
                    $0.id != initial.id && $0.id != base.id && $0.title == DeliveryClient.title
                        && $0.focused && !$0.animating
                }
                try Self.check(
                    session.capture(output, source: .composited), window: successor,
                    width: 480, ink: Self.colors[1])
                let closed = monotonicNS()
                withExtendedLifetime(foreground) {}
                foreground = nil
                try await session.awaitQuiet(output)
                try await recorder.awaitFrame {
                    ($0.presentation?.presentationNanoseconds ?? 0) > closed
                }
                let recording = try recorder.stop()
                try #require(recording.count > 2)
                let final = try session.capture(output, source: .composited)
                let x = Int(successor.frame.x + successor.frame.width / 2)
                let y = Int(successor.frame.y + successor.frame.height / 2)
                #expect(final.color(x: x, y: y) == reference.color(x: x, y: y))
                #expect(
                    try session.windows().filter { $0.title == DeliveryClient.title }.map(\.id) == [
                        base.id
                    ])
            }
        }

        /// The frame includes chrome. Sample the content near each straight
        /// edge, clear of the corner mask, and at its center.
        private static func check(
            _ image: TestCapture, window: ControlWindow, width: Int, ink: UInt32
        ) throws {
            let height = width * 5 / 8
            let frame = window.frame
            let left = Int(frame.x + (frame.width - Double(width)) / 2)
            let top = Int(frame.y + frame.height) - height
            try #require(
                left >= 0 && top >= 0 && left + width <= image.width && top + height <= image.height
            )
            let expected = TestColor(
                red: UInt8(truncatingIfNeeded: ink >> 16),
                green: UInt8(truncatingIfNeeded: ink >> 8),
                blue: UInt8(truncatingIfNeeded: ink))
            for (dx, dy) in [
                (width / 2, height / 2), (2, height / 2), (width - 3, height / 2),
                (width / 2, 2), (width / 2, height - 3),
            ] {
                let pixel = image.color(x: left + dx, y: top + dy)
                if !pixel.isNear(expected, tolerance: 2) {
                    print(
                        "Turnover bounds \(String(describing: image.bounds(of: expected))) at \(frame) saved \(image.keep(named: "turnover"))"
                    )
                }
                try #require(
                    pixel.isNear(expected, tolerance: 2),
                    "\(pixel) at \(dx),\(dy) in \(frame), expected \(expected)")
            }
        }
    }
}
