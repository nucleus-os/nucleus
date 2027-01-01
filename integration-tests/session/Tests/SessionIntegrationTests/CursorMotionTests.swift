import ControlProtocol
import Foundation
import GPUCore
import GPUVulkan
import Glibc
import SessionTestSupport
import Testing

extension SessionTests {
    /// Pointer motion, from the kernel's input device to the flip that shows
    /// it. A mouse sweeps the screen, each of its reports at a place of its
    /// own, and each flip says where the cursor plane shows the cursor, so a
    /// flip answers exactly the reports it shows. On the machine's own display
    /// this measures how long motion takes to show; on virtual displays it
    /// checks that every place shown was reported, in order, up to the last.
    ///
    /// Everything drawn is one dark gray, so only the pointer moves.
    @MainActor
    @Suite
    struct CursorMotionTests {
        /// What the output shows while the pointer moves.
        enum Content: String, CaseIterable {
            /// Nothing new.
            case idle
            /// A window that draws every refresh, which the output composes.
            case composing
            /// The same window, with another client keeping the GPU busy.
            case contended
            /// The same window, while the output is recorded.
            case recording
        }

        /// How a fullscreen game draws at variable refresh.
        enum Game: String, CaseIterable {
            /// Every 14 ms, slower than the display's fastest refresh.
            case steady
            /// At intervals between 9 and 18 ms.
            case irregular
            /// Every 14 ms for half a second, then not at all for as long.
            case paused

            /// The time from each frame to the next, repeated.
            var intervalsMs: [UInt64] {
                switch self {
                case .steady: [14]
                case .irregular: [9, 16, 11, 18, 12, 15, 10, 17]
                case .paused: Array(repeating: 14, count: 35) + [500]
                }
            }
        }

        private static let gray: UInt32 = 0xff_30_30_30

        /// One output pixel for each count the mouse reports.
        private static var configuration: String {
            let outputs = SeatTests.connectedConnectors()
                .map { #"{"name": "\#($0)", "scale": 1}"# }.joined(separator: ", ")
            return """
                {"config_version": 1, "outputs": [\(outputs)],
                 "input": {"mouse": {"accel_profile": "flat", "accel_speed": 0}}}
                """
        }

        @Test(arguments: Content.allCases)
        func motionShowsInOrderWhileTheOutputShows(_ content: Content) async throws {
            if content == .contended, !TestSession.measures {
                try Test.cancel("the GPU's load matters to a measurement alone")
            }
            try await TestSession.run(configuration: Self.configuration) { session in
                let output = try #require(try session.outputs().first(where: \.enabled))
                var window: DeliveryClient?
                if content != .idle {
                    window = try DeliveryClient(
                        session, width: 480, height: 300, verifyPixels: false, fill: Self.gray)
                }
                let load = content == .contended ? GPULoad() : nil
                defer { load?.finish() }
                load?.start()
                var recorder: TestRecorder?
                if content == .recording {
                    recorder = TestRecorder(session.client, output: output.id, width: 320)
                    try await recorder?.awaitRecording()
                }
                try await Self.measure("content=\(content.rawValue)", on: output, in: session) {
                    motion in
                    while !motion.isFinished {
                        if let window {
                            _ = try window.present(fill: Self.gray)
                        } else {
                            try await Task.sleep(for: .milliseconds(5))
                        }
                    }
                }
                if let load {
                    TestSession.report("Cursor motion GPU batches us=\(load.stop())")
                }
                if let recorder { #expect(try !recorder.stop().isEmpty) }
            }
        }

        /// A game sets the refresh of the display, and the pointer moves over
        /// it. Reports when motion shows beside how evenly the game does.
        @Test(.seatTier, arguments: Game.allCases)
        func motionOverAGameAtVariableRefresh(_ game: Game) async throws {
            try await TestSession.run(configuration: Self.configuration) { session in
                let output = try #require(
                    try session.outputs().first { $0.enabled && $0.adaptiveSyncCapable },
                    "no connected output can vary its refresh rate")
                let client = try DeliveryClient(
                    session, width: Int(output.mode.width), height: Int(output.mode.height),
                    verifyPixels: false, fill: Self.gray, gpu: true)
                _ = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.focused && !$0.animating
                }
                try client.enterFullscreen()
                _ = try client.present(fill: Self.gray)
                _ = try await session.awaitWindow {
                    $0.title == DeliveryClient.title && $0.fullscreen && !$0.animating
                }
                for _ in 0..<30 { _ = try client.present(fill: Self.gray) }
                try #require(
                    try session.frames().first { $0.output == output.id }?.variableRefresh == true,
                    "the game does not set the display's refresh")
                var shown: [(dueNs: UInt64, commitNs: UInt64, flipNs: UInt64)] = []
                try await Self.measure("game=\(game.rawValue)", on: output, in: session) { motion in
                    var dueNs = monotonicNS()
                    var step = 0
                    while !motion.isFinished {
                        let now = monotonicNS()
                        if dueNs > now { usleep(UInt32((dueNs - now) / 1_000)) }
                        _ = try client.present(fill: Self.gray)
                        shown.append((dueNs, client.lastCommitStart, client.lastPresentation))
                        dueNs += game.intervalsMs[step % game.intervalsMs.count] * 1_000_000
                        step += 1
                    }
                }
                // How far each interval on the screen strays from the one the
                // game drew at.
                let strays = zip(shown.dropFirst(), shown).map { next, last in
                    let drawn = Int64(next.commitNs) - Int64(last.commitNs)
                    return UInt64(abs(Int64(next.flipNs - last.flipNs) - drawn))
                }
                let delays = shown.map { $0.flipNs - $0.commitNs }
                TestSession.report(
                    "Cursor motion game=\(game.rawValue) frames=\(shown.count) commit_to_flip_us=\(Spread(delays)) interval_error_us=\(Spread(strays))"
                )
            }
        }

        /// Sweep the pointer over `output` while `draw` draws, and check and
        /// report when the motion showed.
        private static func measure(
            _ label: String, on output: ControlOutput, in session: TestSession,
            while draw: (PointerSweep) async throws -> Void
        ) async throws {
            let width = Int32(output.mode.width)
            session.pointer.move(dx: -10_000, dy: -10_000)
            // Below the window, whose edges would change the cursor's image.
            session.pointer.move(dx: width / 8, dy: Int32(output.mode.height) * 3 / 4)
            try await Task.sleep(for: .milliseconds(200))
            let before = try #require(try session.frames().first { $0.output == output.id })
            let origin = try #require(
                before.latest?.cursor, "the cursor is not on its plane before the motion")
            let pathBefore = try #require(
                try session.outputs().first { $0.id == output.id }?.path)
            // Every flip counts, also one less than a millisecond after
            // another.
            let recorder = TestEventRecorder(session.client, framesPerSecond: 1_000_000_000)
            try await recorder.awaitWatching()
            defer { _ = recorder.stop() }

            let sweep = PointerSweep(
                session.pointer, columns: width * 3 / 4 / PointerSweep.step,
                count: TestSession.measures ? 5_000 : 300)
            sweep.start()
            try await draw(sweep)
            let reports = sweep.reports
            let last = try #require(reports.last)
            let place = ControlCursorPlace(x: origin.x + last.dx, y: origin.y + last.dy)
            let settled = ContinuousClock.now.advanced(by: .seconds(2))
            var after = before
            while after.latest?.cursor != place, ContinuousClock.now < settled {
                try await Task.sleep(for: .milliseconds(20))
                after = try #require(try session.frames().first { $0.output == output.id })
            }
            #expect(
                after.latest?.cursor == place,
                "\(label): the pointer rests at \(String(describing: after.latest?.cursor)), not \(place), \(reports.count) reports after \(origin)"
            )
            // The event of the last flip follows its answer to the query.
            let lastNs = try #require(after.latest?.presentationNanoseconds)
            _ = try await recorder.awaitEvent {
                $0.output == output.id && $0.presentation?.presentationNanoseconds == lastNs
            }
            let pathAfter = try #require(try session.outputs().first { $0.id == output.id }?.path)

            let flips = recorder.events.compactMap { event -> ControlPresentation? in
                guard event.kind == .framePresented, event.output == output.id,
                    let shown = event.presentation,
                    shown.presentationNanoseconds >= reports[0].sentNs
                else { return nil }
                return shown
            }.sorted { $0.sequence < $1.sequence }
            var indices: [SIMD2<Int32>: Int] = [:]
            for (index, report) in reports.enumerated() {
                indices[SIMD2(origin.x + report.dx, origin.y + report.dy)] = index
            }
            // The first flip that shows each report, or a later one, answers
            // it.
            var latencies: [UInt64] = []
            var newest: [UInt64] = []
            var gaps: [UInt64] = []
            var answered = 0
            var lastMoveNs: UInt64?
            var withoutCursor = 0
            for flip in flips {
                guard let cursor = flip.cursor else {
                    withoutCursor += 1
                    continue
                }
                let time = flip.presentationNanoseconds
                guard let index = indices[SIMD2(cursor.x, cursor.y)] else {
                    #expect(
                        cursor == origin && answered == 0,
                        "\(label): the display showed \(cursor), which no report asked for")
                    continue
                }
                #expect(index >= answered - 1, "\(label): the cursor went back to \(cursor)")
                guard index >= answered else { continue }
                try #require(time >= reports[index].sentNs, "a flip came before its report")
                for report in reports[answered...index] { latencies.append(time - report.sentNs) }
                newest.append(time - reports[index].sentNs)
                if let lastMoveNs { gaps.append(time - min(time, lastMoveNs)) }
                lastMoveNs = time
                answered = index + 1
            }
            #expect(answered == reports.count, "\(label): \(answered) of \(reports.count) showed")
            #expect(withoutCursor == 0, "\(label): \(withoutCursor) flips showed no cursor plane")
            TestSession.report(
                """
                Cursor motion \(label) mode=\(output.mode) refresh_ns=\(after.refreshNanoseconds) \
                variable=\(after.variableRefresh) reports=\(reports.count) moves=\(newest.count) \
                input_to_flip_us=\(Spread(latencies)) newest_us=\(Spread(newest)) \
                move_gap_us=\(Spread(gaps)) alone=\(pathAfter.cursorPresented - pathBefore.cursorPresented) \
                frames=\(pathAfter.presented - pathBefore.presented) \
                direct=\(pathAfter.presentedDirect - pathBefore.presentedDirect) \
                missed=\(after.missedDeadlines - before.missedDeadlines)
                """)
        }
    }
}

/// The distribution of intervals in nanoseconds, printed in microseconds.
private struct Spread: CustomStringConvertible {
    let description: String

    init(_ samples: [UInt64]) {
        let sorted = samples.sorted()
        func at(_ quantile: Double) -> UInt64 {
            sorted.isEmpty
                ? 0 : sorted[min(sorted.count - 1, Int(quantile * Double(sorted.count)))] / 1_000
        }
        description = "[p50 \(at(0.5)) p95 \(at(0.95)) p99 \(at(0.99)) max \(at(1))]"
    }
}

/// A mouse that reports a thousand times a second from a thread of its own,
/// whatever the test does meanwhile. It sweeps right and left, a row further
/// down each time, so no two reports share a place.
private final class PointerSweep: @unchecked Sendable {
    struct Report {
        /// How far the pointer is from where the sweep began.
        let dx: Int32
        let dy: Int32
        let sentNs: UInt64
    }

    static let step: Int32 = 2

    private let device: TestSeatInputDevice
    private let columns: Int32
    private let count: Int
    /// Guards `sent` and `finished`.
    private let lock = NSLock()
    private var sent: [Report] = []
    private var finished = false

    init(_ device: TestSeatInputDevice, columns: Int32, count: Int) {
        self.device = device
        self.columns = columns
        self.count = count
    }

    var isFinished: Bool { lock.withLock { finished } }
    var reports: [Report] { lock.withLock { sent } }

    /// The test leaves the device alone until the sweep finished.
    func start() {
        Thread { [self] in
            var reports: [Report] = []
            reports.reserveCapacity(count)
            var x: Int32 = 0
            var y: Int32 = 0
            var direction: Int32 = 1
            var dueNs = monotonicNS()
            for _ in 0..<count {
                let now = monotonicNS()
                if dueNs > now { usleep(UInt32((dueNs - now) / 1_000)) }
                dueNs += 1_000_000
                let next = x + direction * Self.step
                let turns = next < 0 || next > columns * Self.step
                let sentNs = monotonicNS()
                if turns {
                    device.move(dx: 0, dy: Self.step)
                    y += Self.step
                    direction = -direction
                } else {
                    device.move(dx: next - x, dy: 0)
                    x = next
                }
                reports.append(Report(dx: x, dy: y, sentNs: sentNs))
            }
            lock.withLock {
                sent = reports
                finished = true
            }
        }.start()
    }
}

/// Another client's work on the session's GPU, from a thread of its own:
/// batches of passes over an image nothing shows.
final class GPULoad: @unchecked Sendable {
    /// The worker owns all Vulkan objects. The condition guards its
    /// lifecycle and measurements across the test and worker threads.
    private let lock = NSCondition()
    private var prepared = false
    private var started = false
    private var stopping = false
    private var finishing = false
    private var finished = false
    private var batches: [UInt64] = []

    init() {
        Thread { [self] in
            do { try run() } catch { Issue.record("the GPU took no load: \(error)") }
            lock.withLock {
                finished = true
                lock.broadcast()
            }
        }.start()
        lock.lock()
        while !prepared && !finished { lock.wait() }
        lock.unlock()
    }

    func start() {
        lock.withLock {
            started = true
            lock.broadcast()
        }
    }

    /// Count only batches completed inside the measurement window.
    func stop() -> String {
        let completed = lock.withLock {
            stopping = true
            lock.broadcast()
            return batches
        }
        #expect(!completed.isEmpty, "No GPU batch completed during the load interval")
        return "\(Spread(completed).description) count=\(completed.count)"
    }

    /// Keep device teardown outside the measurement, including on error.
    func finish() {
        lock.lock()
        stopping = true
        finishing = true
        lock.broadcast()
        while !finished { lock.wait() }
        lock.unlock()
    }

    private func run() throws {
        let path = try #require(
            ProcessInfo.processInfo.environment["BITMEADOW_TEST_DRM_RENDER_NODE"])
        var node = stat()
        try #require(unsafe stat(path, &node) == 0)
        var device = try VulkanDevice(
            renderDevice: UInt64(node.st_rdev), modifiers: [0], shaders: [:],
            uniformBuffers: [:], storageBuffers: [])
        let (width, height) = (3840, 2160)
        let texture = try device.makeTexture(
            TextureDescriptor(
                "load", width: width, height: height, format: .rgba16Float,
                usage: .renderTarget))
        lock.lock()
        prepared = true
        lock.broadcast()
        while !started && !stopping { lock.wait() }
        lock.unlock()
        while !lock.withLock({ stopping }) {
            let start = monotonicNS()
            device.frame { frame in
                for pass in 0..<512 {
                    let shade = Float(pass) / 512
                    frame.render(
                        "load",
                        RenderPassDescriptor(
                            width: width, height: height,
                            colors: [
                                ColorAttachment(
                                    texture.handle, load: .clear(SIMD4(shade, 0, 0, 1)))
                            ])
                    ) { _ in }
                }
            }
            device.waitIdle()
            lock.withLock { batches.append(monotonicNS() - start) }
        }
        // Retain the device while the test samples its remaining markers.
        lock.lock()
        while !finishing { lock.wait() }
        lock.unlock()
        withExtendedLifetime(texture) {}
        withExtendedLifetime(device) {}
    }
}
