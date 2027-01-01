import Foundation
import Glibc
import BitmeadowSynchronization
import ShmProbeC
@testable import WaylandServer

private let size = 3840 * 2160 * 4
private let samples = 64

private enum Mode: String, CaseIterable {
    case overlap, touch, early, pair, resident, access
}

private enum Access: String, CaseIterable {
    case positional, mapped, rows
}

/// Only the probe owns this seeded file. It never resizes or modifies
/// the source during the trial. A client-supplied file lacks that guarantee.
@safe private final class SourceMapping: @unchecked Sendable {
    @unsafe private let address: UnsafeMutableRawPointer

    init(_ fd: Int32) throws {
        guard let base = unsafe mmap(nil, size, PROT_READ, MAP_SHARED, fd, 0),
            unsafe base != MAP_FAILED
        else { throw ShmFailure.backing }
        unsafe address = base
    }

    deinit { _ = unsafe munmap(address, size) }

    func copy(to destination: UnsafeMutablePointer<UInt8>, chunk: Int) {
        precondition(chunk > 0 && size.isMultiple(of: chunk))
        for offset in stride(from: 0, to: size, by: chunk) {
            unsafe memcpy(destination.advanced(by: offset), address.advanced(by: offset), chunk)
        }
    }
}

private struct Stamp: Sendable {
    let ns: Int64
    let cpu: Int64
    let faults: Int64
    let core: Int32

    init() {
        let s = shm_now()
        ns = s.elapsed_ns
        cpu = s.cpu_ns
        faults = s.faults
        core = s.cpu
    }

    func delta(_ earlier: Self) -> String {
        "\(ns - earlier.ns),\(cpu - earlier.cpu),\(faults - earlier.faults)"
    }
}

private struct Read: Sendable {
    let start, validated, allocated, touched, copied: Stamp
    let id, capacity, bytes: Int
    let arena, mapped: Int64
}

/// Only the worker writes these destinations. In pair mode the actor
/// relinquishes a slot before the worker sees it again. A CoW copy
/// would change its identity and invalidate the trial.
private struct Reader: Sendable {
    var prior: [UInt8] = []
    var slots = [[UInt8]](repeating: [], count: 2)
    var ids: [UInt: Int] = [:]
    var reads: [Read] = []

    mutating func read(
        _ file: ShmFile, _ fd: Int32, _ layout: ShmLayout, slot: Int?, touch: Bool = false,
        access: Access = .positional, mapping: SourceMapping? = nil
    ) throws(ShmFailure) -> [UInt8] {
        let start = Stamp()
        try file.validate(extent: layout.end, writing: false)
        let validated = Stamp()
        var allocated = validated
        var touched = validated
        var address: UInt = 0
        var count = 0
        func fill(_ buffer: UnsafeMutableBufferPointer<UInt8>) {
            // A tight layout fills the whole allocation. Never serialize
            // the address, only the index of its first appearance.
            let base = buffer.baseAddress!
            address = UInt(bitPattern: base)
            allocated = Stamp()
            if touch {
                // Move demand faults ahead of pread without changing the
                // read size or replacing the destination with a copy.
                for offset in stride(from: 0, to: size, by: Int(getpagesize())) {
                    unsafe base.advanced(by: offset).initialize(to: 0)
                }
                touched = Stamp()
            } else {
                touched = allocated
            }
            switch access {
            case .positional:
                _ = layout.transfer(sourceStride: layout.metadata.stride) {
                    index, length, position in
                    let n = unsafe pread(fd, base.advanced(by: index), length, position)
                    if n > 0 { count += n }
                    return n
                }
            case .mapped, .rows:
                unsafe mapping!.copy(to: base, chunk: access == .mapped ? size : layout.rowBytes)
                count = size
            }
        }
        let pixels: [UInt8]
        if let slot, !slots[slot].isEmpty {
            slots[slot].withUnsafeMutableBufferPointer { unsafe fill($0) }
            pixels = slots[slot]
        } else {
            pixels = unsafe [UInt8](unsafeUninitializedCapacity: size) { buffer, initialized in
                unsafe fill(buffer)
                initialized = count
            }
            if let slot { slots[slot] = pixels }
        }
        let copied = Stamp()
        guard count == size else { throw .interruptedTransfer }
        let id = ids[address] ?? ids.count
        ids[address] = id
        reads.append(
            Read(
                start: start, validated: validated, allocated: allocated, touched: touched,
                copied: copied,
                id: id, capacity: pixels.capacity, bytes: count,
                arena: shm_arena_bytes(), mapped: shm_mapped_bytes()))
        return pixels
    }
}

/// A transfer and the release of its image can be a generation apart.
/// Capture both ends before formatting any of the samples.
private struct Handoff {
    let admission, wake, delivery: Stamp
    let arena, mapped: Int64
}

private struct Release {
    let begin, end: Stamp
}

@MainActor
private final class Trial {
    let scheduler: WaylandScheduler
    let workers: ShmWorkers
    let display = WaylandAccounts()
    let accounts: WaylandAccounts
    let pool: ShmPool
    let layout: ShmLayout
    let fd: Int32
    let reader = Lock(Reader())
    var image: ShmWorkers.Image?
    var wake = Stamp()
    var handoffs: [Handoff] = []
    var releases: [Release] = []

    init(pattern: [UInt8]) throws {
        scheduler = WaylandScheduler()!
        workers = scheduler.shmWorkers()!
        accounts = WaylandAccounts(parent: display)
        fd = unsafe memfd_create("shm-probe", UInt32(MFD_CLOEXEC))
        guard fd >= 0 else { throw ShmFailure.backing }
        let owned = WaylandOwnedFileDescriptor(fd)
        guard ftruncate(fd, size) == 0 else { throw ShmFailure.backing }
        pool = try ShmPool(accounts: accounts, descriptor: owned, size: Int32(size))
        layout = try ShmLayout(
            format: 1, offset: 0, width: 3840, height: 2160, stride: 15360, extent: Int32(size))
        try pool.file.capture(layout, pixels: pattern)
    }

    private func releaseImage() {
        let before = Stamp()
        image = nil
        releases.append(Release(begin: before, end: Stamp()))
    }

    func run(_ mode: Mode, worker: Int32?, pattern: [UInt8], iteration: Int, prior: Int) throws
        -> String
    {
        reader.withLock {
            $0.reads.removeAll(keepingCapacity: true)
            $0.reads.reserveCapacity(samples)
        }
        handoffs.removeAll(keepingCapacity: true)
        releases.removeAll(keepingCapacity: true)
        handoffs.reserveCapacity(samples)
        releases.reserveCapacity(samples)
        let mapping = mode == .access ? try SourceMapping(fd) : nil
        let methods = Access.allCases
        let count = mode == .access ? samples * methods.count : samples
        func method(_ generation: Int) -> Access {
            mode == .access ? methods[(generation + iteration) % methods.count] : .positional
        }
        for generation in 0..<(mode == .resident ? 1 : count) {
            let slot = mode == .pair || mode == .access ? generation % 2 : nil
            let access = method(generation)
            let admission = Stamp()
            let ticket = workers.submit(
                accounts: accounts, bytes: size, pool: pool,
                work: { [file = pool.file, fd, layout, reader] _ in
                    if let worker, generation == 0, shm_pin(worker) != 0 {
                        fatalError("Cannot pin SHM worker to CPU \(worker)")
                    }
                    return reader.withLock { state in
                        if state.prior.isEmpty && prior > 0 {
                            state.prior = [UInt8](repeating: 1, count: prior)
                        }
                        do throws(ShmFailure) {
                            if mode == .resident {
                                for _ in 1..<samples {
                                    _ = try state.read(file, fd, layout, slot: 0)
                                }
                            }
                            return .success(
                                try state.read(
                                    file, fd, layout, slot: mode == .resident ? 0 : slot,
                                    touch: mode == .touch, access: access, mapping: mapping))
                        } catch { return .failure(error) }
                    }
                },
                finish: { value in
                    let delivered = Stamp()
                    let expected = self.image == nil ? size : 2 * size
                    precondition(self.accounts.used[.snapshots] == expected)
                    precondition(self.display.used[.snapshots] == expected)
                    if self.image != nil { self.releaseImage() }
                    self.image = try! value.get()
                    self.handoffs.append(
                        Handoff(
                            admission: admission, wake: self.wake, delivery: delivered,
                            arena: shm_arena_bytes(), mapped: shm_mapped_bytes()))
                })
            precondition(ticket != nil)
            while handoffs.count == generation {
                var event = pollfd(fd: scheduler.descriptor, events: Int16(POLLIN), revents: 0)
                let n = unsafe poll(&event, 1, 5000)
                if n < 0 && errno == EINTR { continue }
                precondition(n == 1)
                wake = Stamp()
                try scheduler.dispatch()
            }
            precondition(accounts.used[.operations] == 0 && accounts.used[.snapshots] == size)
            if mode == .access && generation < 2 * methods.count {
                precondition(image!.pixels == pattern)
            }
            if mode == .early && generation + 1 < samples { releaseImage() }
        }
        precondition(image!.pixels == pattern)
        releaseImage()
        let reads = reader.withLock { state in
            for slot in state.slots where !slot.isEmpty { precondition(slot == pattern) }
            state.slots = [[], []]
            return state.reads
        }
        for ledger in [accounts, display] {
            precondition(ledger.used[.pools] == size && ledger.used[.rights] == 1)
            precondition(ledger.used[.snapshots] == 0)
            precondition(ledger.used[.operations] == 0)
        }
        precondition(reads.count == count && releases.count == handoffs.count)
        var result = ""
        var peak = 0
        for (i, read) in reads.enumerated() {
            if let worker { precondition(read.start.core == worker && read.copied.core == worker) }
            if mode == .pair || mode == .access { precondition(read.id == reads[i % 2].id) }
            if mode == .resident { precondition(read.id == reads[0].id) }
            let overlap = i > 0 && mode != .early && mode != .resident
            if overlap { precondition(read.id != reads[i - 1].id) }
            peak = max(peak, read.capacity + (overlap ? reads[i - 1].capacity : 0))
            // Resident reads share one admission and one final delivery.
            let job = mode == .resident ? 0 : i
            let h = handoffs[job]
            let r = releases[job]
            let first = mode != .resident || i == 0
            let last = mode != .resident || i == samples - 1
            let label = mode == .access ? method(i).rawValue : mode.rawValue
            result +=
                "\(iteration),\(label),\(i),\(read.id),\(read.capacity),\(read.bytes),\(peak),"
            result +=
                "\(h.admission.core),\(read.start.core),\(read.copied.core),\(h.delivery.core),"
            result +=
                "\(h.admission.ns),\(read.start.ns),\(first ? read.start.ns - h.admission.ns : 0),"
            result += "\(read.validated.delta(read.start)),\(read.allocated.delta(read.validated)),"
            result += "\(read.touched.delta(read.allocated)),\(read.copied.delta(read.touched)),"
            result +=
                "\(last ? h.wake.ns - read.copied.ns : 0),\(last ? h.delivery.ns - h.wake.ns : 0),"
            result += last ? "\(r.begin.ns),\(r.end.delta(r.begin))," : "0,0,0,0,"
            result += "\(read.arena),\(h.arena),\(read.mapped),\(h.mapped)\n"
        }
        return result
    }
}

@main
struct Probe {
    @MainActor static func main() throws {
        let args = CommandLine.arguments
        let output = args[args.firstIndex(of: "--output")! + 1]
        let iterations = Int(args[args.firstIndex(of: "--iterations")! + 1])!
        guard let index = args.firstIndex(of: "--placement") else {
            for placement in ["control", "shared", "split", "normal"] {
                let child = Process()
                child.executableURL = URL(fileURLWithPath: args[0])
                child.arguments = Array(args.dropFirst()) + ["--placement", placement]
                try child.run()
                child.waitUntilExit()
                precondition(child.terminationStatus == 0)
            }
            return
        }
        let placement = args[index + 1]
        let allowed = (0..<Int32(CPU_SETSIZE)).filter { shm_allowed($0) != 0 }
        let actor = allowed.count >= 3 ? allowed[2] : allowed[0]
        func siblings(_ cpu: Int32) throws -> String {
            try String(
                contentsOfFile: "/sys/devices/system/cpu/cpu\(cpu)/topology/core_cpus_list",
                encoding: .utf8)
        }
        let core = try siblings(actor)
        guard let other = try allowed.first(where: { try siblings($0) != core }) else {
            fatalError("SHM placement trials require two physical cores")
        }
        let worker = placement == "normal" ? nil : (placement == "split" ? other : actor)
        if worker != nil && shm_pin(actor) != 0 { fatalError("Cannot pin driver to CPU \(actor)") }
        let pattern = (0..<size).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 12)) }
        // As in the preceding full-image workloads, let the allocator
        // see a full-size array released before the first worker read.
        var warm = pattern
        warm[0] = 1
        precondition(warm != pattern)
        warm = []
        // Two tight destinations leave 736 KiB in a 64 MiB heap.
        // Cross that boundary with one other live worker allocation.
        let prior = placement == "control" ? 0 : 800 * 600 * 4
        var csv =
            "iteration,mode,generation,id,capacity,bytes,peak,actor,worker,endWorker,endActor,admit,start,queue,"
        for stage in ["validate", "allocate", "touch", "read"] {
            csv += "\(stage),\(stage)CPU,\(stage)Faults,"
        }
        csv +=
            "wake,deliver,releaseStart,release,releaseCPU,releaseFaults,arenaBefore,arenaAfter,mapBefore,mapAfter\n"
        for iteration in 0..<iterations {
            let display: WaylandAccounts
            do {
                let trial = try Trial(pattern: pattern)
                display = trial.display
                for mode in Mode.allCases {
                    csv += try trial.run(
                        mode, worker: worker, pattern: pattern, iteration: iteration, prior: prior)
                }
            }
            precondition(display.used.values.allSatisfy { $0 == 0 })
        }
        try csv.write(toFile: "\(output)/\(placement).csv", atomically: true, encoding: .utf8)
    }
}
