#if os(Linux)
import Glibc
import NucleusCompositorWaylandRuntime
import NucleusRenderServerTestSupport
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
        guard let variable = unsafe getenv("NUCLEUS_TEST_DRM_RENDER_NODE"),
            case let node = unsafe String(cString: variable), !node.isEmpty
        else {
            try Test.cancel(
                "NUCLEUS_TEST_DRM_RENDER_NODE is not provisioned; the DRM lane runs only under Collider on a machine with a render node"
            )
        }
        let service = try #require(
            RenderNodeRenderService(renderNode: node), "cannot open the render node \(node)")
        let fixture = try #require(WaylandRouterTestFixture(renderService: service))
        let runtime = fixture.runtime
        // One 1920x1080 logical output at 1.5x, so the window renders at a
        // fractional scale.
        try fixture.addOutput(
            id: 7, pixelWidth: 2880, pixelHeight: 1620, refreshMhz: 60_000,
            fractionalScale: 1.5, physicalWidthMM: 600, physicalHeightMM: 340)

        var sockets: [Int32] = [-1, -1]
        try #require(
            unsafe socketpair(
                AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0,
                &sockets) == 0)
        try #require(runtime.attachClient(fileDescriptor: sockets[0]))
        var output: [Int32] = [-1, -1]
        try #require(unsafe pipe2(&output, O_CLOEXEC | O_NONBLOCK) == 0)

        let child = try spawnFixture(waylandSocket: sockets[1], standardOutput: output[1])
        close(sockets[1])
        close(output[1])
        defer { close(output[0]) }

        var transcript = ""
        var exitStatus: Int32?
        var terminated = false
        let deadline = monotonicNanoseconds() + 60_000_000_000
        while exitStatus == nil, monotonicNanoseconds() < deadline {
            runtime.dispatchClientsNonBlocking()
            // The output presents every client buffer each pass, as a
            // compositor at the output's refresh would, entering the window on
            // the output and completing its frame callbacks.
            fixture.presentFrame(
                outputID: 7, sampling: service.importedIOSurfaceIDs.map(UInt64.init),
                atNanoseconds: monotonicNanoseconds())
            transcript += readAvailable(output[0])
            // Terminate once the window has rendered at the output's scale,
            // which arrives with its first presentation on the output.
            if !terminated, frameLines(transcript).last?.scale == 1.5 {
                kill(child, SIGTERM)
                terminated = true
            }
            var status: Int32 = 0
            if unsafe waitpid(child, &status, WNOHANG) == child {
                exitStatus = status
            } else {
                usleep(2_000)
            }
        }
        if exitStatus == nil {
            kill(child, SIGKILL)
            var status: Int32 = 0
            _ = unsafe waitpid(child, &status, 0)
        }
        transcript += readAvailable(output[0])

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
        let status = try #require(exitStatus, "the application did not exit:\n\(transcript)")
        // WIFEXITED with status 0: the host shut down through its own loop.
        #expect(status & 0x7f == 0 && (status >> 8) & 0xff == 0, "exit status \(status)")
    }

    private struct FrameLine {
        var width: Int
        var height: Int
        var scale: Float
        var isOnMainThread: Bool
    }

    /// Parse `frame N size WxH scale S thread main|worker` lines.
    private func frameLines(_ transcript: String) -> [FrameLine] {
        transcript.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ")
            guard words.count == 8, words[0] == "frame", words[2] == "size",
                words[4] == "scale", words[6] == "thread"
            else { return nil }
            let extent = words[3].split(separator: "x")
            guard extent.count == 2, let width = Int(extent[0]), let height = Int(extent[1]),
                let scale = Float(words[5])
            else { return nil }
            return FrameLine(
                width: width, height: height, scale: scale,
                isOnMainThread: words[7] == "main")
        }
    }

    /// Start the fixture with the Wayland connection as descriptor 3, named
    /// by `WAYLAND_SOCKET` the way a compositor hands a client its socket.
    private func spawnFixture(
        waylandSocket: Int32,
        standardOutput: Int32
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
