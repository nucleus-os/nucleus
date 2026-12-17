import Foundation

/// The session starts inside its final cgroup. Read the effective CPU set
/// and all visible parent quotas once, before opening the reactor loop.
struct DesktopScheduling {
    let cpus: Int

    static func detect(
        read: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) }
    ) -> Self {
        let allowed = read("/proc/thread-self/status")?.split(separator: "\n")
            .first { $0.hasPrefix("Cpus_allowed_list:") }
        var count = 0
        if let allowed {
            for range in allowed.dropFirst("Cpus_allowed_list:".count)
                .split(whereSeparator: { $0 == "," || $0.isWhitespace })
            {
                let ends = range.split(separator: "-")
                guard let first = ends.first.flatMap({ UInt32($0) }),
                    let last = ends.last.flatMap({ UInt32($0) }), last >= first
                else { continue }
                count += Int(last) - Int(first) + 1
            }
        }
        if let unified = read("/proc/self/cgroup")?.split(separator: "\n")
            .first(where: { $0.hasPrefix("0::/") })
        {
            var path = "/sys/fs/cgroup"
            for component in [""] + unified.dropFirst(4).split(separator: "/").map(String.init) {
                guard component != ".." && component != "." else { break }
                if !component.isEmpty { path += "/" + component }
                guard let limit = read(path + "/cpu.max") else { continue }
                let fields = limit.split(whereSeparator: \.isWhitespace)
                if fields.count == 2, let quota = Int(fields[0]),
                    let period = Int(fields[1]), period > 0, quota > 0
                {
                    count = min(count, quota / period)
                }
            }
        }
        return Self(cpus: max(1, count))
    }

    // Keep one copier available behind a stalled pool. Additional copiers
    // share the CPU allowance with the actor, foreground app, renderer,
    // decode, warmup, file readers and the X server connection.
    var copyWorkers: Int {
        let interactive = 3  // actor, foreground app and GPU driver
        let independent = 3  // XCB, image decode and startup compilation
        let blockingReaders = 4
        return min(4, max(2, cpus - interactive - independent - blockingReaders))
    }

    /// One eighth of the shortest refresh, half that on constrained
    /// machines. Hold 100 µs for the measured executor resume tail.
    func interactionNs(refresh: UInt64, remaining: UInt64?) -> UInt64 {
        let slice = min(2_000_000, refresh / (cpus < 4 ? 16 : 8))
        guard let remaining else { return slice }
        return min(slice, remaining - min(remaining, 100_000))
    }
}
