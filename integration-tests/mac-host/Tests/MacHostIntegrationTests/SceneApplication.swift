import Darwin
import Foundation
import NucleusSynchronization

/// `MacHostFixtureApp` while it shows a scene, and what it says it does.
final class SceneApplication: Sendable {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// What a process has cost the CPU since it began.
    struct Usage {
        var nanoseconds: UInt64
        var instructions: UInt64
        var cycles: UInt64
        var performanceCycles: UInt64
        var performanceInstructions: UInt64
        var energyNJ: UInt64
        var qos: [UInt64]
        /// The part of `nanoseconds` that the thread which renders took.
        var rendererNanoseconds: UInt64

        /// What the kernel has counted for `process`; nil once it is gone, and
        /// before it renders.
        init?(of process: Int32) {
            var info = rusage_info_v6()
            let result = withUnsafeMutablePointer(to: &info) { info in
                unsafe info.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    unsafe proc_pid_rusage(process, RUSAGE_INFO_V6, $0)
                }
            }
            guard result == 0 else { return nil }
            // It counts in ticks of the host's clock.
            var timebase = mach_timebase_info()
            guard unsafe mach_timebase_info(&timebase) == KERN_SUCCESS else { return nil }
            nanoseconds =
                (info.ri_user_time + info.ri_system_time) * UInt64(timebase.numer)
                / UInt64(timebase.denom)
            instructions = info.ri_instructions
            cycles = info.ri_cycles
            performanceCycles = info.ri_pcycles
            performanceInstructions = info.ri_pinstructions
            energyNJ = info.ri_energy_nj
            qos = [
                info.ri_cpu_time_qos_user_interactive, info.ri_cpu_time_qos_user_initiated,
                info.ri_cpu_time_qos_default, info.ri_cpu_time_qos_utility,
                info.ri_cpu_time_qos_background, info.ri_cpu_time_qos_maintenance,
                info.ri_cpu_time_qos_legacy,
            ]
            guard let renderer = Self.nanoseconds(of: "Nucleus Metal", in: process) else {
                return nil
            }
            rendererNanoseconds = renderer
        }

        /// How long the thread of that name ran.
        private static func nanoseconds(of name: String, in process: Int32) -> UInt64? {
            var threads = [UInt64](repeating: 0, count: 256)
            let bytes = unsafe proc_pidinfo(
                process, PROC_PIDLISTTHREADS, 0, &threads,
                Int32(threads.count * MemoryLayout<UInt64>.stride))
            for thread in threads.prefix(max(0, Int(bytes)) / MemoryLayout<UInt64>.stride) {
                var info = proc_threadinfo()
                let size = Int32(MemoryLayout<proc_threadinfo>.size)
                guard
                    unsafe proc_pidinfo(process, PROC_PIDTHREADINFO, thread, &info, size) == size
                else { continue }
                let named = withUnsafeBytes(of: info.pth_name) {
                    unsafe String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
                }
                if named == name { return info.pth_user_time + info.pth_system_time }
            }
            return nil
        }

        static func - (end: Usage, start: Usage) -> Usage {
            var spent = end
            spent.nanoseconds -= start.nanoseconds
            spent.instructions -= start.instructions
            spent.cycles -= start.cycles
            spent.performanceCycles -= start.performanceCycles
            spent.performanceInstructions -= start.performanceInstructions
            spent.energyNJ -= start.energyNJ
            spent.qos = zip(end.qos, start.qos).map { $0 - $1 }
            spent.rendererNanoseconds -= start.rendererNanoseconds
            return spent
        }
    }

    /// Something the scene says it does, at which of its steps, when, and what
    /// the application had cost until this heard of it.
    struct Event {
        let name: String
        let step: Int
        let time: UInt64
        let usage: Usage
    }

    fileprivate struct State {
        var log = ""
        /// What came after the last whole line.
        var rest = ""
        var events: [Event] = []
    }

    private let process = Process()
    private let state = Lock(State())

    var processID: Int32 { process.processIdentifier }
    var log: String { state.withLock { $0.log } }

    /// Launch the fixture beside this test to show `part`.
    init(part: String, timing: Bool = false) throws {
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent().appendingPathComponent("MacHostFixtureApp")
        process.arguments = ["--scene", part] + (timing ? ["--frame-timing"] : [])
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        output.fileHandleForReading.readabilityHandler = { [state, process] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            // Before anything else, so that it counts what the event ends.
            let usage = Usage(of: process.processIdentifier)
            state.withLock { $0.take(String(decoding: data, as: UTF8.self), usage) }
        }
        try process.run()
    }

    func measurement(_ prefix: String) async throws -> String {
        try await wait("missing \(prefix)") {
            self.log.split(separator: "\n").first { $0.hasPrefix(prefix) }.map(String.init)
        }
    }

    /// Have the scene go on from where it rests.
    func resume() { kill(processID, SIGUSR1) }

    func stop() { if process.isRunning { process.terminate() } }

    func awaitEnd() async throws {
        try await wait("it does not end") { self.process.isRunning ? nil : () }
    }

    /// The first event of that name past `step`.
    func event(_ name: String, after step: Int = 0) async throws -> Event {
        try await wait("the scene says no \"\(name)\"") {
            let found = self.state.withLock { state in
                state.events.first { $0.name == name && $0.step > step }
            }
            guard found != nil || self.process.isRunning else {
                throw Failure(description: "the application ended: \(self.log)")
            }
            return found
        }
    }

    private func wait<Result>(
        _ failure: String, until ready: () throws -> Result?
    ) async throws -> Result {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if let result = try ready() { return result }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(description: "\(failure): \(log)")
    }
}

extension SceneApplication.State {
    fileprivate mutating func take(_ text: String, _ usage: SceneApplication.Usage?) {
        log += text
        var lines = (rest + text).split(separator: "\n", omittingEmptySubsequences: false)
        rest = String(lines.removeLast())
        for line in lines {
            let words = line.split(separator: " ")
            guard let usage, words.count == 4, words[0] == "scene", let step = Int(words[2]),
                let time = UInt64(words[3])
            else { continue }
            events.append(
                SceneApplication.Event(
                    name: String(words[1]), step: step, time: time, usage: usage))
        }
    }
}
