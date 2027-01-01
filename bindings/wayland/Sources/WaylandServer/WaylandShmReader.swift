import Glibc
import BitmeadowSynchronization
import Tracy
import WaylandSocketC

/// The reader alone copies and stops. Mapping retirement may race stop.
/// Serialize only the nonblocking drop packet with invalidation, never
/// the copy, process wait or close. A stale mapping retains no open fd.
private final class ShmChannel: Sendable {
    private let descriptor: Lock<Int32?>

    init(_ fd: Int32) { descriptor = Lock(fd) }

    var readerFD: Int32? { descriptor.withLock { $0 } }

    func drop(_ token: UInt64) {
        descriptor.withLock { fd in
            if let fd { wayland_shm_drop(fd, token) }
        }
    }

    func invalidate() {
        if let fd = descriptor.withLock({ $0.take() }) { _ = close(fd) }
    }
}

/// Source access is serialized per connection and destinations have one
/// exclusive writer. Retain the channel identity across reader replacement.
final class ShmMapping: @unchecked Sendable {
    private var channel: ShmChannel?
    private var token: UInt64 = 0

    fileprivate func bind(to next: ShmChannel, sequence: inout UInt64) -> UInt64 {
        if channel !== next {
            retire()
            sequence += 1
            token = sequence
            channel = next
        }
        return token
    }

    private func retire() {
        channel?.drop(token)
    }

    deinit { retire() }
}

/// One reader per storage thread. No process creation, waits or retries
/// on the display actor. Only the copier can map the untrusted file.
final class ShmReader {
    private let track: String

    init(workerIndex: Int = 0) {
        track = "Wayland SHM worker \(workerIndex)"
    }

    private var channel: ShmChannel?
    private var pidfd: Int32 = -1
    private var sequence: UInt64 = 0

    private func stop() {
        if pidfd >= 0 { wayland_shm_stop(pidfd) }
        channel?.invalidate()
        channel = nil
        pidfd = -1
    }

    deinit { stop() }

    func copy(
        _ layout: ShmLayout, rows: [Range<Int>]?,
        from input: Int32, source: ShmMapping, to output: Int32, destination: ShmMapping
    ) throws(ShmFailure) {
        var bands: [WaylandShmBand] = []
        if let rows {
            guard !rows.isEmpty, rows.count <= 32 else { throw .geometry }
            for row in rows {
                guard row.lowerBound >= 0, row.upperBound <= layout.metadata.height,
                    !row.isEmpty
                else { throw .geometry }
                bands.append(
                    WaylandShmBand(first: UInt32(row.lowerBound), end: UInt32(row.upperBound)))
            }
        }
        let measure = Trace.enabled
        let first = channel == nil
        var launchStart: UInt64 = 0
        var launchEnd: UInt64 = 0
        if first {
            if measure { launchStart = wayland_shm_now_ns() }
            let socket = unsafe wayland_shm_start(&pidfd)
            if measure { launchEnd = wayland_shm_now_ns() }
            guard socket >= 0 else { throw .interruptedTransfer }
            channel = ShmChannel(socket)
        }
        guard let channel, let fd = channel.readerFD else { throw .interruptedTransfer }
        var job = WaylandShmRequest()
        job.source = source.bind(to: channel, sequence: &sequence)
        job.destination = destination.bind(to: channel, sequence: &sequence)
        job.offset = UInt32(layout.offset)
        job.stride = UInt32(layout.metadata.stride)
        job.destination_stride = UInt32(layout.stored.stride)
        job.row_bytes = UInt32(layout.rowBytes)
        job.height = UInt32(layout.metadata.height)
        job.count = UInt32(bands.count)
        var reply = WaylandShmReply()
        job.measure = measure ? 1 : 0
        let start = measure ? wayland_shm_now_ns() : 0
        guard unsafe wayland_shm_copy(fd, &job, bands, input, output, &reply) != 0 else {
            // Do not recycle any part of the image while a writer may live.
            stop()
            throw .interruptedTransfer
        }
        if measure {
            let end = wayland_shm_now_ns()
            // Emit only after the reply so tracing cannot extend startup.
            if launchStart > 0 {
                Trace.interval(track: track, "SHM launch", start: launchStart, end: launchEnd)
            }
            // Invalid diagnostic times must never invalidate completed pixels.
            guard start > 0, start <= reply.received_ns, reply.received_ns <= reply.finished_ns,
                reply.finished_ns <= end
            else { return }
            Trace.interval(
                track: track, first ? "SHM first request" : "SHM request",
                start: start, end: reply.received_ns)
            Trace.interval(
                track: track, first ? "SHM first copy" : "SHM copy",
                start: reply.received_ns, end: reply.finished_ns)
            Trace.interval(track: track, "SHM reply", start: reply.finished_ns, end: end)
        }
    }
}
