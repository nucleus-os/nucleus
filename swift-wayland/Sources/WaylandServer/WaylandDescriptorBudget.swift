import Glibc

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

    init(reserve: Int = 256, sample: @escaping () -> Sample? = current) {
        self.reserve = reserve
        self.sample = sample
    }

    private nonisolated static func current() -> Sample? {
        var limit = rlimit()
        var metadata = stat()
        guard unsafe getrlimit(Int32(RLIMIT_NOFILE.rawValue), &limit) == 0,
            unsafe fstatat(AT_FDCWD, "/proc/self/fd", &metadata, 0) == 0, metadata.st_size > 0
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
