#if os(Linux)
import Glibc
import NucleusCompositorRenderRuntime
import NucleusCompositorServer
import NucleusCompositorWaylandRuntime
import NucleusConfig
import NucleusRenderServerTestSupport
import NucleusRenderer
import Testing

/// Launches a real `@main` application through `App.main()` against the
/// compositor's Wayland runtime and holds it to the Linux host contract: its
/// scene becomes an xdg-shell toplevel, the compositor's configure and
/// fractional scale reach its window, frames run, and SIGTERM ends it
/// cleanly. The application is a separate process because Wayland's
/// connection setup and Vulkan's swapchain creation block on the compositor,
/// which this process serves.
@MainActor
@Suite(.serialized)
struct LinuxHostPresentationTests {
    /// The window client presents only through a GPU whose DRM node the
    /// compositor names as its dma-buf main device, so this runs on the
    /// provisioned render node.
    @Test func gpuDRM_anAppPresentsAScaledToplevelAndExitsOnTermination() throws {
        let app = try LaunchedApp(test: self)
        var terminated = false
        app.run(until: { app.exitStatus != nil }) {
            // The output presents every client buffer each pass, as a
            // compositor at the output's refresh would, entering the window
            // on the output and completing its frame callbacks.
            app.presentFrame()
            // Terminate once the window has rendered at the output's scale,
            // which arrives with its first presentation on the output.
            if !terminated, frameLines(app.transcript).last?.scale == 1.5 {
                app.terminate()
                terminated = true
            }
        }
        let transcript = app.finish()

        let frames = frameLines(transcript)
        let last = try #require(frames.last, "\(transcript)")
        #expect(last.width > 0 && last.height > 0, "\(transcript)")
        #expect(
            last.scale == 1.5,
            "the window did not render at the output's scale:\n\(transcript)")
        // Frames run on the main actor, between the host loop's reactor
        // waits; the main run loop keeps every one on the main thread, as
        // AppKit's does on macOS.
        let framesOffMainThread = frames.filter { !$0.isOnMainThread }.count
        #expect(
            framesOffMainThread == 0,
            "main-actor work ran off the main thread:\n\(transcript)")
        #expect(terminated, "\(transcript)")
        try expectCleanExit(app, transcript)
    }

    /// A compositor that stops showing the window stops its frames, and the
    /// application keeps serving its loop: SIGTERM arrives through the same
    /// reactor wait as its Wayland events and ends it cleanly.
    @Test func gpuDRM_withheldFrameCallbacksStopFramesWithoutBlockingTheApp() throws {
        let app = try LaunchedApp(test: self)
        app.run(until: { frameLines(app.transcript).last?.scale == 1.5 }) {
            app.presentFrame()
        }
        let shownFrames = frameLines(app.transcript).count
        try #require(shownFrames > 0, "\(app.transcript)")

        // Withhold every frame callback for half a second.
        let withheldUntil = monotonicNanoseconds() + 500_000_000
        app.run(until: { monotonicNanoseconds() >= withheldUntil }) {}
        let withheldFrames = frameLines(app.transcript).count - shownFrames
        // The callback a last presentation completed may still render one
        // frame; nothing completes the request that frame carries.
        #expect(
            withheldFrames <= 1,
            "the app rendered \(withheldFrames) frames with no frame callbacks:\n\(app.transcript)")

        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        try expectCleanExit(app, app.finish())
    }

    /// An animating application renders once per presentation of its
    /// window, at the rate the compositor presents it.
    @Test func gpuDRM_anAnimatingAppRendersOncePerPresentation() throws {
        let app = try LaunchedApp(test: self)
        app.run(until: { frameLines(app.transcript).last?.scale == 1.5 }) {
            app.presentFrame()
        }
        let firstFrames = frameLines(app.transcript).count

        var presentations = 0
        var nextPresentation = monotonicNanoseconds()
        let measuredUntil = nextPresentation + 1_000_000_000
        app.run(until: { monotonicNanoseconds() >= measuredUntil }) {
            guard monotonicNanoseconds() >= nextPresentation else { return }
            app.presentFrame()
            presentations += 1
            nextPresentation += 16_666_666
        }
        let frames = frameLines(app.transcript).count - firstFrames
        #expect(
            frames <= presentations + 1,
            "\(frames) frames for \(presentations) presentations:\n\(app.transcript)")
        #expect(
            frames >= presentations / 2,
            "\(frames) frames for \(presentations) presentations:\n\(app.transcript)")

        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        try expectCleanExit(app, app.finish())
    }

    /// Every frame samples its animations at a presentation on the grid the
    /// compositor's feedback reports.
    @Test func gpuDRM_framesSampleAtPresentationsOnTheFeedbackGrid() throws {
        let app = try LaunchedApp(test: self)
        app.run(until: { frameLines(app.transcript).last?.scale == 1.5 }) {
            app.presentFrame()
        }
        // Each presentation reports the output's refresh interval.
        let refresh = try #require(app.fixture.desktop.outputs.states.first?.refreshIntervalNs)
        let base = monotonicNanoseconds()
        let firstOnGrid = frameLines(app.transcript).count
        var presentations: UInt64 = 0
        let measuredUntil = base + 500_000_000
        app.run(until: { monotonicNanoseconds() >= measuredUntil }) {
            let next = base + presentations * refresh
            guard monotonicNanoseconds() >= next else { return }
            app.presentFrame(at: next)
            presentations += 1
        }
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        let transcript = app.finish()

        // The first frame after the grid starts may still aim at the old
        // feedback; every later one samples a presentation on the grid.
        let samples = frameLines(transcript).dropFirst(firstOnGrid + 1).map(\.time)
        #expect(samples.count >= 10, "\(transcript)")
        let offGrid = samples.filter { $0 < base || ($0 - base) % refresh != 0 }
        #expect(offGrid.isEmpty, "samples off the grid \(offGrid):\n\(transcript)")
        let late = samples.filter { $0 > base + (presentations + 1) * refresh }
        #expect(late.isEmpty, "samples past the last presentation \(late):\n\(transcript)")
        try expectCleanExit(app, transcript)
    }

    /// The application's window reaches its output's pixels at scale 1.5:
    /// its background fills the middle of its content, and the marker it
    /// draws 64 points square at (16 + frames % 32, 16) covers the logical
    /// point (60, 48) of its content in every frame.
    @Test func gpuDRM_anAppWindowsPixelsReadBackFromItsOutput() throws {
        let app = try LaunchedApp(test: self)
        app.run(until: { frameLines(app.transcript).last?.scale == 1.5 }) {
            app.presentFrame()
        }
        // Frames drawn at the new scale, presented over a second so the
        // window has opened and settled.
        let base = monotonicNanoseconds()
        var presentations: UInt64 = 0
        app.run(until: { presentations >= 60 }) {
            app.presentFrame(at: base + presentations * 16_666_667)
            presentations += 1
        }
        let window = try #require(
            app.fixture.desktop.server.windows.windows.first {
                $0.title == "Linux host fixture"
            })
        // Where the compositor shows the window, without its titlebar.
        let shown = window.targetRenderRect()
        let content = window.contentRect(
            forFrameRect: WindowRect(
                x: shown.x, y: shown.y, width: UInt32(shown.w), height: UInt32(shown.h)))
        let capture = try #require(app.fixture.capture(outputID: 7))
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        let transcript = app.finish()

        func pixel(atLogical x: Double, _ y: Double) -> [Int] {
            let column = Int(((content.x + x) * 1.5).rounded())
            let row = Int(((content.y + y) * 1.5).rounded())
            let offset = (row * capture.width + column) * 4
            return capture.pixels[offset..<(offset + 4)].map(Int.init)
        }
        func matches(_ actual: [Int], _ rgb: (Double, Double, Double)) -> Bool {
            let expected = [rgb.2, rgb.1, rgb.0].map { Int(($0 * 255).rounded()) }
            return zip(actual.prefix(3), expected).allSatisfy { abs($0 - $1) <= 3 }
        }
        let background = pixel(
            atLogical: Double(content.width) / 2, Double(content.height) * 3 / 4)
        #expect(matches(background, (0.1, 0.2, 0.3)), "background \(background)")
        let marker = pixel(atLogical: 60, 48)
        #expect(matches(marker, (0.9, 0.5, 0.1)), "marker \(marker)")
        try expectCleanExit(app, transcript)
    }

    /// A window samples the presentations of the output it is on. Its
    /// neighbor presents half a refresh out of phase, and no frame lands on
    /// the neighbor's grid.
    @Test func gpuDRM_aWindowFollowsTheOutputItIsOnAndNotItsNeighbor() throws {
        let app = try LaunchedApp(
            test: self,
            neighbor: VirtualOutputBackend.Output(
                id: 8, name: "HDMI-A-1", pixelWidth: 1920, pixelHeight: 1080))
        app.run(until: { frameLines(app.transcript).last?.scale == 1.5 }) {
            app.presentFrame()
        }
        let refresh = try #require(
            app.fixture.desktop.outputs.states.first { $0.id == 7 }?.refreshIntervalNs)
        let base = monotonicNanoseconds()
        let firstOnGrid = frameLines(app.transcript).count
        var presentations: UInt64 = 0
        let measuredUntil = base + 500_000_000
        app.run(until: { monotonicNanoseconds() >= measuredUntil }) {
            let next = base + presentations * refresh
            guard monotonicNanoseconds() >= next + refresh / 2 else { return }
            app.presentFrame(at: next, on: [7])
            app.presentFrame(at: next + refresh / 2, on: [8])
            presentations += 1
        }
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        let transcript = app.finish()

        let samples = frameLines(transcript).dropFirst(firstOnGrid + 1).map(\.time)
        #expect(samples.count >= 10, "\(transcript)")
        let offGrid = samples.filter { $0 < base || ($0 - base) % refresh != 0 }
        #expect(offGrid.isEmpty, "samples off the window's output grid \(offGrid):\n\(transcript)")
        try expectCleanExit(app, transcript)
    }

    /// A scale change applied through the output topology owner reaches the
    /// window as its new preferred scale, and the output keeps its mode.
    @Test func gpuDRM_aScaleChangeReachesTheWindowWithoutAModeset() throws {
        let app = try LaunchedApp(test: self)
        app.run(until: { frameLines(app.transcript).last?.scale == 1.5 }) {
            app.presentFrame()
        }
        let modesets = app.fixture.backend.modesets[7]
        #expect(
            app.fixture.desktop.outputs.apply([
                OutputConfigurationRequest(outputID: 7, enabled: true, scale: 2)
            ]))
        app.run(until: { frameLines(app.transcript).last?.scale == 2 }) {
            app.presentFrame()
        }
        #expect(frameLines(app.transcript).last?.scale == 2, "\(app.transcript)")
        #expect(app.fixture.backend.modesets[7] == modesets)
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        try expectCleanExit(app, app.finish())
    }

    /// A window the compositor stops showing stops rendering while the
    /// application keeps presenting its other window.
    @Test func gpuDRM_aHiddenWindowStopsWhileItsSiblingKeepsPresenting() throws {
        let app = try LaunchedApp(
            test: self, environment: ["NUCLEUS_FIXTURE_SECOND_WINDOW=1"])
        app.run(until: {
            frameLines(app.transcript, window: "first").last?.scale == 1.5
                && frameLines(app.transcript, window: "second").last?.scale == 1.5
        }) {
            app.presentFrame()
        }
        try #require(
            app.fixture.setMinimized(true, windowTitled: "Linux host fixture second"),
            "\(app.transcript)")
        // One presentation applies the minimize; the second window's last
        // shown frame may still render once.
        app.presentFrame()
        let firstBefore = frameLines(app.transcript, window: "first").count
        let secondBefore = frameLines(app.transcript, window: "second").count

        var presentations = 0
        var nextPresentation = monotonicNanoseconds()
        let measuredUntil = nextPresentation + 500_000_000
        app.run(until: { monotonicNanoseconds() >= measuredUntil }) {
            guard monotonicNanoseconds() >= nextPresentation else { return }
            app.presentFrame()
            presentations += 1
            nextPresentation += 16_666_666
        }
        let firstFrames = frameLines(app.transcript, window: "first").count - firstBefore
        let secondFrames = frameLines(app.transcript, window: "second").count - secondBefore
        #expect(
            secondFrames <= 1,
            "the hidden window rendered \(secondFrames) frames:\n\(app.transcript)")
        #expect(
            firstFrames >= presentations / 2,
            "the shown window rendered \(firstFrames) frames for \(presentations) presentations:\n\(app.transcript)"
        )

        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        try expectCleanExit(app, app.finish())
    }

    private func expectCleanExit(_ app: LaunchedApp, _ transcript: String) throws {
        let status = try #require(
            app.exitStatus, "the application did not exit:\n\(transcript)")
        // WIFEXITED with status 0: the host shut down through its own loop.
        #expect(
            status & 0x7f == 0 && (status >> 8) & 0xff == 0,
            "exit status \(status):\n\(transcript)")
    }

    /// The fixture application connected to a compositor runtime with one
    /// 1920x1080 logical output at 1.5x, so the window renders at a
    /// fractional scale.
    @MainActor
    private final class LaunchedApp {
        let fixture: WaylandRouterTestFixture
        let child: pid_t
        private let outputDescriptor: Int32
        private(set) var transcript = ""
        private(set) var exitStatus: Int32?
        private var finished = false

        init(
            test: LinuxHostPresentationTests, environment: [String] = [],
            neighbor: VirtualOutputBackend.Output? = nil
        ) throws {
            guard let variable = unsafe getenv("NUCLEUS_TEST_DRM_RENDER_NODE"),
                case let node = unsafe String(cString: variable), !node.isEmpty
            else {
                try Test.cancel(
                    "NUCLEUS_TEST_DRM_RENDER_NODE is not provisioned; the DRM lane runs only under Collider on a machine with a render node"
                )
            }
            fixture = try #require(
                WaylandRouterTestFixture(
                    renderNode: node,
                    outputs: [
                        VirtualOutputBackend.Output(
                            id: 7, name: "DP-1", pixelWidth: 2880, pixelHeight: 1620)
                    ] + (neighbor.map { [$0] } ?? []),
                    configuredOutputs: [OutputConfig(name: "DP-1", scale: 1.5)]))

            var sockets: [Int32] = [-1, -1]
            try #require(
                unsafe socketpair(
                    AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0,
                    &sockets) == 0)
            try #require(fixture.runtime.attachClient(fileDescriptor: sockets[0]))
            var output: [Int32] = [-1, -1]
            try #require(unsafe pipe2(&output, O_CLOEXEC | O_NONBLOCK) == 0)
            child = try test.spawnFixture(
                waylandSocket: sockets[1], standardOutput: output[1], environment: environment)
            close(sockets[1])
            close(output[1])
            outputDescriptor = output[0]
        }

        isolated deinit {
            if !finished { _ = finish() }
        }

        /// Render and present one frame on `outputIDs` (nil: every output)
        /// at `time` or now.
        func presentFrame(at time: UInt64? = nil, on outputIDs: Set<UInt64>? = nil) {
            fixture.presentFrame(at: time ?? monotonicNanoseconds(), on: outputIDs)
        }

        func terminate() {
            kill(child, SIGTERM)
        }

        /// Serve the client and run `pass` until `done` holds, the
        /// application exits, or a minute passes.
        func run(until done: () -> Bool, _ pass: () -> Void) {
            let deadline = monotonicNanoseconds() + 60_000_000_000
            while !done(), exitStatus == nil, monotonicNanoseconds() < deadline {
                fixture.runtime.dispatchClientsNonBlocking()
                pass()
                transcript += readAvailable(outputDescriptor)
                var status: Int32 = 0
                if unsafe waitpid(child, &status, WNOHANG) == child {
                    exitStatus = status
                } else {
                    usleep(2_000)
                }
            }
        }

        /// Reap the application, killing it if it has not exited, and
        /// return everything it wrote.
        func finish() -> String {
            guard !finished else { return transcript }
            finished = true
            if exitStatus == nil {
                kill(child, SIGKILL)
                var status: Int32 = 0
                _ = unsafe waitpid(child, &status, 0)
            }
            transcript += readAvailable(outputDescriptor)
            close(outputDescriptor)
            return transcript
        }
    }

    private struct FrameLine {
        var width: Int
        var height: Int
        var scale: Float
        var isOnMainThread: Bool
        var window: String
        var time: UInt64
    }

    /// Parse `frame N size WxH scale S thread main|worker window NAME time T`
    /// lines, of every window or only `window`'s.
    private func frameLines(_ transcript: String, window: String? = nil) -> [FrameLine] {
        transcript.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ")
            guard words.count == 12, words[0] == "frame", words[2] == "size",
                words[4] == "scale", words[6] == "thread", words[8] == "window",
                words[10] == "time", window.map({ words[9] == $0 }) ?? true
            else { return nil }
            let extent = words[3].split(separator: "x")
            guard extent.count == 2, let width = Int(extent[0]), let height = Int(extent[1]),
                let scale = Float(words[5]), let time = UInt64(words[11])
            else { return nil }
            return FrameLine(
                width: width, height: height, scale: scale,
                isOnMainThread: words[7] == "main", window: String(words[9]), time: time)
        }
    }

    /// Start the fixture with the Wayland connection as descriptor 3, named
    /// by `WAYLAND_SOCKET` the way a compositor hands a client its socket.
    fileprivate func spawnFixture(
        waylandSocket: Int32,
        standardOutput: Int32,
        environment extra: [String]
    ) throws -> pid_t {
        var actions = unsafe posix_spawn_file_actions_t()
        unsafe posix_spawn_file_actions_init(&actions)
        defer { unsafe posix_spawn_file_actions_destroy(&actions) }
        unsafe posix_spawn_file_actions_adddup2(&actions, waylandSocket, 3)
        unsafe posix_spawn_file_actions_adddup2(&actions, standardOutput, STDOUT_FILENO)

        let path = fixturePath()
        var environment = ProcessEnvironment.current.filter {
            !$0.hasPrefix("WAYLAND_DISPLAY=") && !$0.hasPrefix("WAYLAND_SOCKET=")
        }
        environment.append("WAYLAND_SOCKET=3")
        environment += extra
        let argv = unsafe [strdup(path)] + [nil]
        let envp = unsafe environment.map { unsafe strdup($0) } + [nil]
        defer {
            for unsafe pointer in unsafe argv { unsafe free(pointer) }
            for unsafe pointer in unsafe envp { unsafe free(pointer) }
        }
        var pid: pid_t = 0
        let result = unsafe posix_spawn(&pid, path, &actions, nil, argv, envp)
        try #require(result == 0, "posix_spawn \(path) failed: \(result)")
        return pid
    }

    private func fixturePath() -> String {
        let executable = CommandLine.arguments[0]
        let directory = String(executable[..<executable.lastIndex(of: "/")!])
        let candidates = [
            "\(directory)/NucleusLinuxHostFixtureApp",
            "\(directory)/../NucleusLinuxHostFixtureApp",
        ]
        return candidates.first { unsafe access($0, X_OK) == 0 } ?? candidates[0]
    }

}

private func readAvailable(_ descriptor: Int32) -> String {
    var collected: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = buffer.withUnsafeMutableBytes {
            unsafe read(descriptor, $0.baseAddress, $0.count)
        }
        guard count > 0 else { break }
        collected += buffer[0..<count]
    }
    return String(decoding: collected, as: UTF8.self)
}

private func monotonicNanoseconds() -> UInt64 {
    var value = timespec(tv_sec: 0, tv_nsec: 0)
    unsafe clock_gettime(CLOCK_MONOTONIC, &value)
    return UInt64(value.tv_sec) * 1_000_000_000 + UInt64(value.tv_nsec)
}

/// The test process's environment as `NAME=value` strings.
private enum ProcessEnvironment {
    static var current: [String] {
        var entries: [String] = []
        var cursor = unsafe environ
        while let entry = unsafe cursor.pointee {
            entries.append(unsafe String(cString: entry))
            unsafe cursor += 1
        }
        return entries
    }
}
#endif
