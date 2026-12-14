import Glibc
import NucleusBenchmarkSupport
@testable import WaylandServer

/// Isolate storage admission, worker I/O and scheduler delivery. The
/// protocol trials separately include socket transport and handler work.
@MainActor
final class StorageMeasurement: MeasurementEndpoint {
    static let label = "storage"
    var drained: Bool {
        accounts.used[.snapshots] == workers.snapshots.idleBytes(for: accounts)
            && accounts.used[.operations] == 0
    }

    let scheduler: WaylandScheduler
    let workers: ShmWorkers
    let accounts = WaylandAccounts(parent: WaylandAccounts())
    let buffer: ShmBuffer
    let fd: Int32
    let pattern: [UInt8]
    var image: WaylandShmSnapshot?
    var completed = false
    var succeeded = false

    init(width: Int, height: Int) throws {
        guard let scheduler = WaylandScheduler(), let workers = scheduler.shmWorkers() else {
            throw BenchmarkFailure.semantic("SHM scheduler")
        }
        self.scheduler = scheduler
        self.workers = workers
        let size = width * height * 4
        pattern = (0..<size).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 12)) }
        let descriptor = unsafe memfd_create("wayland-storage", UInt32(MFD_CLOEXEC))
        guard descriptor >= 0 else { throw BenchmarkFailure.semantic("SHM file") }
        fd = descriptor
        let pool = try ShmPool(
            accounts: accounts, descriptor: WaylandOwnedFileDescriptor(descriptor),
            size: Int32(size))
        guard ftruncate(descriptor, size) == 0 else { throw BenchmarkFailure.semantic("SHM size") }
        buffer = try ShmBuffer(
            pool: pool, format: 1, offset: 0, width: Int32(width), height: Int32(height),
            stride: Int32(width * 4))
    }

    func exchange(_ workload: Workload, validation: inout UInt64) throws -> Sample {
        completed = false
        succeeded = false
        let start = now()
        let ticket: ShmWorkers.Ticket?
        if workload == .shmImport {
            ticket = buffer.snapshot(on: workers) { result in
                self.image = try? result.get()
                self.succeeded = self.image != nil
                self.completed = true
            }
        } else {
            ticket = buffer.capture(on: workers, pixels: pattern) { result in
                if case .success = result { self.succeeded = true }
                self.completed = true
            }
        }
        guard ticket != nil else {
            throw BenchmarkFailure.semantic(
                "SHM admission for \(workload) size=\(pattern.count) operations=\(accounts.used[.operations]) snapshots=\(accounts.used[.snapshots])"
            )
        }
        var service = now() - start
        // This isolated harness has no other sources. Exclude its idle
        // wait from actor service and include it in total latency.
        while !completed {
            var event = pollfd(fd: scheduler.descriptor, events: Int16(POLLIN), revents: 0)
            let result = unsafe poll(&event, 1, 5000)
            if result < 0 && errno == EINTR { continue }
            guard result == 1 else { throw BenchmarkFailure.semantic("SHM wakeup") }
            let dispatch = now()
            try scheduler.dispatch()
            service += now() - dispatch
        }
        let end = now()
        let latency = end - start
        guard succeeded else { throw BenchmarkFailure.semantic("SHM transfer") }
        validation += now() - end
        return Sample(roundTripNS: latency, dispatchAndFlushNS: service, replyBytes: 0)
    }

    func run(
        _ workload: Workload, pair: Int, second: Bool, warmup: Int, count: Int,
        timing: inout SeriesTiming
    ) throws -> Trial {
        image = nil
        let source = workload == .shmImport ? pattern : [UInt8](repeating: 0, count: pattern.count)
        let written = source.withUnsafeBytes { unsafe pwrite(fd, $0.baseAddress, $0.count, 0) }
        guard written == source.count else { throw BenchmarkFailure.semantic("SHM seed") }
        var samples: [Sample] = []
        samples.reserveCapacity(count)
        var warmupChecks: UInt64 = 0
        let warming = now()
        for _ in 0..<warmup { _ = try exchange(workload, validation: &warmupChecks) }
        timing.warmupNS += now() - warming
        let helperStart = try CopierUsage(workload)
        let start = now(CLOCK_PROCESS_CPUTIME_ID)
        for _ in 0..<count {
            samples.append(try exchange(workload, validation: &timing.validationNS))
        }
        let cpu = now(CLOCK_PROCESS_CPUTIME_ID) - start
        let helper = try CopierUsage(workload)
        let helperCPU = try helper.elapsed(since: helperStart)
        let checking = now()
        if workload == .shmImport && helperCPU == 0 {
            throw BenchmarkFailure.semantic("missing SHM copier")
        }
        if workload == .shmImport {
            guard
                image?.withPixels({ bytes in
                    bytes.count == pattern.count
                        && pattern.indices.allSatisfy { bytes[$0] == pattern[$0] }
                }) == true
            else {
                throw BenchmarkFailure.semantic("SHM snapshot pixels")
            }
            image = nil
        } else {
            var pixels = [UInt8](repeating: 0, count: pattern.count)
            let read = pixels.withUnsafeMutableBytes {
                unsafe pread(fd, $0.baseAddress, $0.count, 0)
            }
            guard read == pattern.count, pixels == pattern else {
                throw BenchmarkFailure.semantic("SHM capture pixels")
            }
        }
        timing.validationNS += now() - checking
        return Trial(
            workload: workload, pair: pair, second: second, requestBytes: 0,
            cpuNS: cpu + helperCPU, helperCPUNS: helperCPU, helperPeakRSSBytes: helper.peakBytes,
            peakRSSBytes: try BenchmarkResourceSnapshot.capture().maximumResidentBytes,
            samples: samples)
    }
}
