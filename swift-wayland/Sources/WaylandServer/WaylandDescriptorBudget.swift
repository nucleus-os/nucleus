import Glibc
import WaylandSocketC

/// Linux proc_fd_getattr reports the live process descriptor count as
/// st_size. This includes graphics, workers and descriptors transferred
/// into protocol resources, independently of wire queue accounting.
@MainActor
final class WaylandDescriptorBudget {
    struct Sample {
        let soft: Int
        let open: Int
    }

    private let sample: () -> Sample?
    private let reserve: Int
    private var remaining = 0
    private(set) var peak = 0

    init(reserve: Int = 256, sample: (() -> Sample?)? = nil) {
        self.reserve = reserve
        if let sample {
            self.sample = sample
        } else {
            // Pin the directory, never its st_size. Sample the live count at
            // the first admission in each round without another path walk.
            let directory = unsafe open("/proc/self/fd", O_DIRECTORY | O_PATH | O_CLOEXEC)
            self.sample = { Self.current(directory) }
            descriptor = WaylandOwnedFileDescriptor(directory)
        }
    }

    private var descriptor: WaylandOwnedFileDescriptor?

    func beginRound() { remaining = 0 }

    private nonisolated static func current(_ directory: Int32) -> Sample? {
        var limit = rlimit()
        var metadata = stat()
        guard unsafe getrlimit(Int32(RLIMIT_NOFILE.rawValue), &limit) == 0,
            unsafe fstat(directory, &metadata) == 0, metadata.st_size > 0
        else { return nil }
        return Sample(soft: Int(clamping: limit.rlim_cur), open: metadata.st_size)
    }

    func refresh() {
        guard let observed = sample(), observed.open >= 0, observed.soft >= observed.open else {
            remaining = 0
            return
        }
        peak = max(peak, observed.open)
        remaining = max(0, observed.soft - observed.open - reserve)
    }

    func credit(upTo count: Int) -> Int {
        if remaining < count { refresh() }
        return min(count, remaining)
    }

    func acquired(_ count: Int) { remaining = max(0, remaining - count) }
}
