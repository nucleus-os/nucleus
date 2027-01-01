import AppKit
import Darwin
import Foundation
import BitmeadowSynchronization

/// `MacHostFixtureApp` while it shows a scene, and what it says it does.
@MainActor
final class SceneApplication {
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
        /// Gauges at the end of the sample, even for a difference.
        var footprint: UInt64
        var peakFootprint: UInt64
        var interruptWakes: UInt64
        var packageWakes: UInt64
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
            footprint = info.ri_phys_footprint
            peakFootprint = info.ri_lifetime_max_phys_footprint
            interruptWakes = info.ri_interrupt_wkups
            packageWakes = info.ri_pkg_idle_wkups
            qos = [
                info.ri_cpu_time_qos_user_interactive, info.ri_cpu_time_qos_user_initiated,
                info.ri_cpu_time_qos_default, info.ri_cpu_time_qos_utility,
                info.ri_cpu_time_qos_background, info.ri_cpu_time_qos_maintenance,
                info.ri_cpu_time_qos_legacy,
            ]
            guard let renderer = Self.nanoseconds(of: "Bitmeadow Metal", in: process) else {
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
            spent.interruptWakes -= start.interruptWakes
            spent.packageWakes -= start.packageWakes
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

    private let app: NSRunningApplication
    private let root: URL
    private let updates: any DispatchSourceFileSystemObject
    private let state = Lock(State())

    let processID: Int32
    var frontmost: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == processID }
    var log: String { state.withLock { $0.log } }
    var events: [Event] { state.withLock { $0.events } }

    enum Presentation: String { case fullscreen, windowed, returned }

    /// Launch the fixture beside this test to show `part`.
    init(part: String, timing: Bool = false, presentation: Presentation = .fullscreen) async throws
    {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent().appendingPathComponent("MacHostFixtureApp")
        var arguments = ["--scene", part] + (timing ? ["--frame-timing"] : [])
        if presentation != .fullscreen { arguments.append("--" + presentation.rawValue) }
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(
            at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let report = root.appendingPathComponent("report")
            try Data().write(to: report)
            let reader = try FileHandle(forReadingFrom: report)
            app = try await Self.open(executable, in: root, arguments: arguments, report: report)
            processID = app.processIdentifier
            guard processID > 1 else { throw Failure(description: "No fixture process") }
            // Sample when the fixture writes a marker, independently of
            // the test's polling interval. Drain earlier writes on registration.
            updates = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: reader.fileDescriptor, eventMask: .write,
                queue: DispatchQueue(label: "Scene report"))
            let take: @Sendable () -> Void = { [state, processID] in
                guard let data = try? reader.readToEnd(), !data.isEmpty else { return }
                let usage = Usage(of: processID)
                state.withLock { $0.take(String(decoding: data, as: UTF8.self), usage) }
            }
            updates.setRegistrationHandler(handler: take)
            updates.setEventHandler(handler: take)
            updates.setCancelHandler { @Sendable in try? reader.close() }
            updates.activate()
        } catch {
            try? fm.removeItem(at: root)
            throw error
        }
    }

    // Launch Services assigns the foreground task role. Leave the executable
    // beside its loader-relative libraries in Collider's tree.
    private static func open(_ executable: URL, in root: URL, arguments: [String], report: URL)
        async throws -> NSRunningApplication
    {
        let app = root.appendingPathComponent("MacHostFixtureApp.app")
        let contents = app.appendingPathComponent("Contents")
        let bin = contents.appendingPathComponent("MacOS")
        let name = executable.lastPathComponent
        let fm = FileManager.default
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: bin.appendingPathComponent(name), withDestinationURL: executable)
        let plist = [
            "CFBundleExecutable": name, "CFBundleName": name,
            "CFBundleIdentifier": "cloud.bitmeadow.tests.mac-host", "CFBundlePackageType": "APPL",
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.allowsRunningApplicationSubstitution = false
        config.promptsUserIfNeeded = false
        config.addsToRecentItems = false
        config.activates = true
        config.arguments = arguments
        config.environment = ["BITMEADOW_SCENE_REPORT": report.path]
        return try await NSWorkspace.shared.openApplication(at: app, configuration: config)
    }

    isolated deinit {
        updates.cancel()
        try? FileManager.default.removeItem(at: root)
    }

    func measurement(_ prefix: String) async throws -> String {
        try await wait("missing \(prefix)") {
            self.log.split(separator: "\n").first { $0.hasPrefix(prefix) }.map(String.init)
        }
    }

    /// Have the scene go on from where it rests.
    func resume() { if !app.isTerminated { kill(processID, SIGUSR1) } }

    func reopen() async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let reopened = try await NSWorkspace.shared.openApplication(
            at: root.appendingPathComponent("MacHostFixtureApp.app"), configuration: configuration)
        guard reopened.processIdentifier == processID else {
            throw Failure(description: "Reopening replaced the fixture process")
        }
    }

    func stop() {
        if !app.isTerminated { app.terminate() }
    }

    func awaitEnd() async throws {
        try await wait("it does not end") { self.app.isTerminated ? () : nil }
    }

    /// The first event of that name past `step`.
    func event(_ name: String, after step: Int = 0) async throws -> Event {
        try await wait("the scene says no \"\(name)\"") {
            self.state.withLock { state in
                state.events.first { $0.name == name && $0.step > step }
            }
        }
    }

    private func wait<Result>(
        _ failure: String, until ready: () throws -> Result?
    ) async throws -> Result {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if let result = try ready() { return result }
            if app.isTerminated { throw Failure(description: "the application ended: \(log)") }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(description: "\(failure): \(log)")
    }
}

extension SceneApplication.State {
    fileprivate mutating func take(_ text: String, _ usage: SceneApplication.Usage?) {
        var lines = (rest + text).split(separator: "\n", omittingEmptySubsequences: false)
        rest = String(lines.removeLast())
        for line in lines {
            log += line + "\n"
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
