import Foundation
import Glibc
import NucleusBenchmarkSupport

/// Sample outside the timed loop. A spawned process can inherit the
/// launcher's ru_maxrss. VmHWM measures the current executable's mappings.
struct CopierUsage {
    private var processes: Set<pid_t> = []
    private var cpuNS: UInt64 = 0
    private(set) var peakBytes: UInt64 = 0

    init(_ workload: Workload) throws {
        guard workload == .shmImport else { return }
        let files = FileManager.default
        for task in try files.contentsOfDirectory(atPath: "/proc/self/task") {
            let path = "/proc/self/task/\(task)/children"
            // Unrelated threads can retire while enumerating. The thread
            // owning a copier stays alive for the entire measurement.
            guard let children = try? String(contentsOfFile: path, encoding: .utf8) else {
                continue
            }
            for child in children.split(separator: " ") {
                guard let pid = pid_t(child),
                    let exe = try? files.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe"),
                    exe.hasSuffix("/WaylandShmWorker"), processes.insert(pid).inserted
                else { continue }
                var clock = clockid_t()
                let status = try String(contentsOfFile: "/proc/\(pid)/status", encoding: .utf8)
                let lines = status.split(separator: "\n")
                guard unsafe clock_getcpuclockid(pid, &clock) == 0,
                    let line = lines.first(where: { $0.hasPrefix("VmHWM:") }),
                    let value = line.split(whereSeparator: \.isWhitespace).dropFirst().first,
                    let kib = UInt64(value)
                else { throw BenchmarkFailure.semantic("copier resource sample") }
                cpuNS += now(clock)
                peakBytes = max(peakBytes, kib * 1024)
            }
        }
    }

    func elapsed(since start: Self) throws -> UInt64 {
        guard processes == start.processes, cpuNS >= start.cpuNS else {
            throw BenchmarkFailure.semantic("copier changed during trial")
        }
        return cpuNS - start.cpuNS
    }
}
