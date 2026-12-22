import Foundation
import Nucleus
import NucleusSynchronization
import WinSDK
import WindowsPresentation

/// What the application's frames cost on each graphics path, measured on the
/// display the GPU drives. No lane runs it.
///
/// `--frame-timing` launches the application four times in one prefix: each
/// path with no compiled pipelines, then each again with the last run's. The
/// window shows rows of dim text that scroll a pixel a frame, so nothing
/// flashes.
enum FrameTiming {
    static let measures = CommandLine.arguments.contains("--frame-timing-run")

    /// Frames before the measured ones, while the window reaches its size.
    private static let settling = 120
    private static let measured = 600
    private static let size: (width: Int32, height: Int32) = (2560, 1440)
    private static let rows = 100
    private static let rowHeight = 36.0

    // MARK: The launches

    static func launchEach() -> Never {
        // A prefix may be older than this run; its first launches are cold.
        if let local = ProcessInfo.processInfo.environment["LOCALAPPDATA"] {
            try? FileManager.default.removeItem(atPath: local + "/nucleus/pipelines")
        }
        let paths = [("vulkan", []), ("direct3d12", ["--direct3d12"])]
        let order = CommandLine.arguments.contains("--direct3d12") ? paths.reversed() : paths
        for cache in ["cold", "warm"] {
            for (name, arguments) in order {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
                process.arguments = ["--frame-timing-run", "\(name) \(cache)"] + arguments
                do { try process.run() } catch {
                    report("cannot launch \(name): \(error)")
                    exit(1)
                }
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { exit(1) }
            }
        }
        exit(0)
    }

    // MARK: The interface

    @MainActor static func fill(_ content: View) {
        content.frame = Rect(x: 0, y: 0, width: 2400, height: Double(rows) * rowHeight)
        for row in 0..<rows {
            let y = Double(row) * rowHeight
            let card = View()
            card.backgroundColor = Color(0.18, 0.2, 0.26, 1)
            card.cornerRadius = 6
            card.frame = Rect(x: 8, y: y + 2, width: 1500, height: rowHeight - 4)
            content.addSubview(card)
            let name = Label("Row \(row + 1)")
            name.textColor = Color(0.36, 0.38, 0.44, 1)
            name.frame = Rect(x: 20, y: y + 8, width: 120, height: 20)
            content.addSubview(name)
            let detail = Label("Item \(row * 7919 % 1000) moved with the rows around it")
            detail.textColor = Color(0.3, 0.32, 0.38, 1)
            detail.frame = Rect(x: 160, y: y + 8, width: 600, height: 20)
            content.addSubview(detail)
        }
    }

    @MainActor static func frameArrived(_ scrollView: ScrollView, frame: Int) {
        if frame == 1 {
            unsafe SetWindowPos(
                SelfCheck.window, nil, 0, 0, size.width, size.height,
                UINT(SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE))
        }
        // Back and forth a pixel a frame, so the rows never jump.
        let phase = frame % 1024
        scrollView.contentOffset = Point(x: 0, y: Double(phase < 512 ? phase : 1024 - phase))
    }

    // MARK: The measurement

    private struct Frame: Sendable {
        var started: UInt64
        var accepted: UInt64
    }

    private struct State: Sendable {
        var started: UInt64 = 0
        var frames: [Frame] = []
        var firstShown = 0.0
        /// CPU time used when the measured frames began and ended.
        var cpu: [(thread: Double, process: Double)] = []
        var gpu: [UInt64] = []
    }
    private static let state = Lock(State())

    static var probe: WindowsFrameProbe {
        var probe = WindowsFrameProbe()
        probe.beforeRecording = {
            let now = WindowsTime.nanoseconds()
            state.withLock { $0.started = now }
        }
        probe.accepted = { _, _, _ in
            let now = WindowsTime.nanoseconds()
            let count = state.withLock {
                if $0.frames.isEmpty { $0.firstShown = millisecondsSinceLaunch() }
                $0.frames.append(Frame(started: $0.started, accepted: now))
                if $0.frames.count == settling || $0.frames.count == settling + measured {
                    unsafe $0.cpu.append(
                        (
                            cpuTime(GetThreadTimes, GetCurrentThread()),
                            cpuTime(GetProcessTimes, GetCurrentProcess())
                        ))
                }
                return $0.frames.count
            }
            if count == settling + measured { DispatchQueue.main.async { finish() } }
        }
        probe.gpuFinished = { elapsed in state.withLock { $0.gpu.append(elapsed) } }
        return probe
    }

    /// Microseconds of CPU time a thread or process has used.
    private static func cpuTime(
        _ read: (
            HANDLE?, LPFILETIME?, LPFILETIME?, LPFILETIME?, LPFILETIME?
        ) -> Bool, _ handle: HANDLE?
    ) -> Double {
        var created = FILETIME()
        var exited = FILETIME()
        var kernel = FILETIME()
        var user = FILETIME()
        _ = unsafe read(handle, &created, &exited, &kernel, &user)
        return Double(ticks(kernel) + ticks(user)) / 10
    }

    private static func ticks(_ time: FILETIME) -> UInt64 {
        UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)
    }

    private static func millisecondsSinceLaunch() -> Double {
        var created = FILETIME()
        var exited = FILETIME()
        var kernel = FILETIME()
        var user = FILETIME()
        var now = FILETIME()
        _ = unsafe GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel, &user)
        unsafe GetSystemTimePreciseAsFileTime(&now)
        return Double(ticks(now) - ticks(created)) / 10_000
    }

    @MainActor private static func finish() {
        let label =
            CommandLine.arguments.drop { $0 != "--frame-timing-run" }.dropFirst().first ?? ""
        let state = state.withLock { $0 }
        func rounded(_ value: Double) -> String { String(format: "%.1f", value) }
        func line(_ name: String, _ values: [Double]) {
            let values = values.sorted()
            guard !values.isEmpty else { return report("\(label) | \(name) none") }
            func at(_ share: Double) -> String {
                rounded(values[Int(Double(values.count - 1) * share)])
            }
            report("\(label) | \(name) \(at(0.5)) \(at(0.95)) \(at(0.99)) \(at(1))")
        }
        func microseconds(_ from: UInt64, _ to: UInt64) -> Double { Double(to - from) / 1000 }
        let early = state.frames.prefix(settling).map { microseconds($0.started, $0.accepted) }
        let steady = state.frames[settling..<settling + measured]
        let intervals = zip(steady.dropFirst(), steady).map {
            microseconds($1.accepted, $0.accepted)
        }
        report("\(label) | launch-to-first-frame-ms \(rounded(state.firstShown))")
        report("\(label) | first-frame-us \(rounded(early[0]))")
        report("\(label) | slowest-early-frame-us \(rounded(early.max()!))")
        line("record-to-accepted-us", steady.map { microseconds($0.started, $0.accepted) })
        let (from, to) = (state.cpu[0], state.cpu[1])
        report(
            "\(label) | cpu-per-frame-us render-thread "
                + rounded((to.thread - from.thread) / Double(measured)) + " process "
                + rounded((to.process - from.process) / Double(measured)))
        line("interval-us", intervals)
        let late = intervals.sorted()[intervals.count / 2] * 1.5
        report("\(label) | late-frames \(intervals.count { $0 > late }) of \(intervals.count)")
        line("gpu-submission-us", state.gpu.suffix(measured).map { Double($0) / 1000 })
        report("\(label) | submissions \(state.gpu.count) for \(state.frames.count) frames")
        var client = RECT()
        _ = unsafe GetClientRect(SelfCheck.window, &client)
        report("\(label) | client \(client.right)x\(client.bottom)")
        _ = unsafe PostMessageW(SelfCheck.window, UINT(WM_CLOSE), 0, 0)
    }
}
