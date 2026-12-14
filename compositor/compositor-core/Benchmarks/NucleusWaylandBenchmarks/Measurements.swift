import Foundation
import Glibc
import NucleusBenchmarkSupport
import WaylandServer
import WaylandTestSupport

@testable import NucleusCompositorWaylandRuntime

func now(_ clock: clockid_t = CLOCK_MONOTONIC) -> UInt64 {
    var time = timespec()
    precondition(unsafe clock_gettime(clock, &time) == 0)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
}

// Disjoint wall-clock intervals for one series. Keep collection outside
// the exchange timestamps and the trial JSON used by existing comparisons.
struct SeriesTiming: Encodable {
    var warmupNS: UInt64 = 0
    var exchangesNS: UInt64 = 0
    var validationNS: UInt64 = 0
    var distributionNS: UInt64 = 0
    var serializationNS: UInt64 = 0
    var writeNS: UInt64 = 0
    var otherNS: UInt64 = 0
    var totalNS: UInt64 = 0
    var samples = 0

    mutating func finish(since start: UInt64) {
        totalNS = now() - start
        otherNS =
            totalNS - warmupNS - exchangesNS - validationNS - distributionNS - serializationNS
            - writeNS
    }
}

struct Sample: Codable {
    let roundTripNS: UInt64
    let dispatchAndFlushNS: UInt64
    let replyBytes: Int
}

struct Trial: Codable {
    let workload: Workload
    let pair: Int
    let second: Bool
    let requestBytes: Int
    let cpuNS: UInt64
    let helperCPUNS: UInt64
    let helperPeakRSSBytes: UInt64
    let peakRSSBytes: UInt64
    let samples: [Sample]
}

extension Server {
    private func drainScheduledWork() throws -> UInt64 {
        guard router.display.hasPendingStorage || router.display.hasRunnableWork else { return 0 }
        let deadline = now() + 5_000_000_000
        var service: UInt64 = 0
        while router.display.hasPendingStorage || router.display.hasRunnableWork {
            guard now() < deadline else {
                throw BenchmarkFailure.semantic("scheduler did not drain")
            }
            // Include worker sleep in round-trip latency, never in actor occupancy.
            if !router.display.hasRunnableWork {
                var event = pollfd(
                    fd: router.display.eventLoopFd, events: Int16(POLLIN), revents: 0)
                let result = unsafe poll(&event, 1, 5000)
                if result < 0 && errno == EINTR { continue }
                guard result == 1 else { throw BenchmarkFailure.semantic("SHM wakeup") }
            }
            let resume = now()
            router.display.dispatch()
            service += now() - resume
        }
        return service
    }

    private func step(
        _ workload: Workload, request: WireBuilder, connection: WaylandTestClient?,
        focus: WlSurface?, tick: UInt32, validation: inout UInt64
    ) throws -> Sample {
        // Registries have no destructor. Use a fresh connection for each burst.
        let peer = try connection ?? connect()
        defer { if connection == nil { peer.destroy() } }
        let start = now()
        if workload == .descriptors {
            try peer.send(request, fds: memory)
        } else if !peer.send(request) {
            throw BenchmarkFailure.semantic("failed to send \(workload)")
        }
        let dispatch = now()
        router.display.dispatch()
        if workload == .input, let focus, let key = focus.protocolResource?.clientID {
            seat.pointerMotionRaw(
                focus, clientKey: key, timeMsec: tick, surfaceX: Double(tick % 200),
                surfaceY: 2, dx: 1, dy: 0, dxUnaccel: 1, dyUnaccel: 0)
            seat.pointerFrame(clientKey: key)
        }
        var service = now() - dispatch
        service += try drainScheduledWork()
        let flush = now()
        router.display.flushClients()
        service += now() - flush
        let reply = try peer.readAvailable()
        var events = reply.messages
        if workload == .screencopy {
            // Destroying a frame before ready cancels its pending storage write.
            guard WireMessage.first(events, object: 12, opcode: 2) != nil else {
                throw BenchmarkFailure.semantic(
                    "capture did not complete at \(transfer.width)x\(transfer.height) tick \(tick), events \(events.map { [$0.objectId, UInt32($0.opcode)] })"
                )
            }
            var destroy = WireBuilder()
            destroy.message(object: 12, opcode: 1) { _ in }
            guard peer.send(destroy) else { throw BenchmarkFailure.semantic("destroy frame") }
            let resume = now()
            router.display.dispatch()
            service += now() - resume
            service += try drainScheduledWork()
            let deleted = try peer.readAvailable()
            guard deleted.rights.isEmpty else { throw BenchmarkFailure.semantic("destroy rights") }
            events += deleted.messages
        }
        let end = now()
        let valid: Bool
        switch workload {
        case .sync:
            valid = events.map(\.objectId) == [11, 1] && events.last?.u32(0) == 11
        case .churn:
            valid =
                events.count == 34 && events[32].objectId == 43 && events[33].u32(0) == 43
                && events.prefix(32).enumerated().allSatisfy { index, event in
                    event.objectId == 1 && event.opcode == 1 && event.u32(0) == UInt32(11 + index)
                }
        case .input:
            valid =
                WireMessage.first(events, object: 9, opcode: 2)?.u32(0) == tick
                && events.last?.opcode == 5
        case .descriptors:
            valid =
                events.map(\.objectId) == [1, 12, 1] && events[0].u32(0) == 11
                && events[2].u32(0) == 12
        case .registries:
            let groups = Dictionary(grouping: events, by: \.objectId)
            valid =
                groups.count == 16
                && groups.values.allSatisfy { group in
                    group.contains { $0.registryGlobal()?.interface == "wl_compositor" }
                }
        case .shmImport:
            valid = WireMessage.first(events, object: 11, opcode: 0) != nil
        case .screencopy:
            valid =
                WireMessage.first(events, object: 12, opcode: 2) != nil
                && WireMessage.first(events, object: 1, opcode: 1)?.u32(0) == 12
        }
        guard valid, reply.rights.isEmpty, WireMessage.first(events, object: 1, opcode: 0) == nil
        else {
            throw BenchmarkFailure.semantic(
                "unexpected \(workload) events \(events.map { [$0.objectId, UInt32($0.opcode)] })")
        }
        validation += now() - end
        return Sample(
            roundTripNS: end - start, dispatchAndFlushNS: service,
            replyBytes: events.reduce(0) { $0 + 8 + $1.body.count })
    }

    func run(
        _ workload: Workload, pair: Int, second: Bool, warmup: Int, count: Int,
        timing: inout SeriesTiming
    ) throws -> Trial {
        let connection = workload == .registries ? nil : try connect()
        let trial = try measure(
            workload, connection: connection, pair: pair, second: second, warmup: warmup,
            count: count, timing: &timing)
        // Retiring a 4K surface may exhaust a turn before its pool and
        // buffer IDs. Finish the scheduled retirement before counting FDs.
        _ = try drainScheduledWork()
        return trial
    }

    private func measure(
        _ workload: Workload, connection: WaylandTestClient?, pair: Int, second: Bool,
        warmup: Int, count: Int, timing: inout SeriesTiming
    ) throws -> Trial {
        defer { connection?.destroy() }
        let focus = try connection.map { try prepare($0, for: workload) }
        let request = workload.requests()
        var samples: [Sample] = []
        samples.reserveCapacity(count)
        try preparePixels(for: workload)
        let before = (transfer.imports, transfer.captures)
        var warmupChecks: UInt64 = 0
        let warming = now()
        for i in 0..<warmup {
            _ = try step(
                workload, request: request, connection: connection, focus: focus, tick: UInt32(i),
                validation: &warmupChecks)
        }
        timing.warmupNS += now() - warming
        let helperStart = try CopierUsage(workload)
        let start = now(CLOCK_PROCESS_CPUTIME_ID)
        for i in 0..<count {
            samples.append(
                try step(
                    workload, request: request, connection: connection,
                    focus: focus, tick: UInt32(warmup + i), validation: &timing.validationNS))
        }
        let cpu = now(CLOCK_PROCESS_CPUTIME_ID) - start
        let helper = try CopierUsage(workload)
        let helperCPU = try helper.elapsed(since: helperStart)
        let checking = now()
        guard transfer.imports - before.0 == (workload == .shmImport ? warmup + count : 0),
            transfer.captures - before.1 == (workload == .screencopy ? warmup + count : 0)
        else { throw BenchmarkFailure.semantic("pixel transfer count") }
        try verifyPixels(for: workload)
        timing.validationNS += now() - checking
        return Trial(
            workload: workload, pair: pair, second: second,
            requestBytes: request.bytes.count + (workload == .screencopy ? 8 : 0),
            cpuNS: cpu + helperCPU, helperCPUNS: helperCPU, helperPeakRSSBytes: helper.peakBytes,
            peakRSSBytes: try BenchmarkResourceSnapshot.capture().maximumResidentBytes,
            samples: samples)
    }
}

@MainActor
protocol MeasurementEndpoint: AnyObject {
    static var label: String { get }
    init(width: Int, height: Int) throws
    var drained: Bool { get }
    func run(
        _ workload: Workload, pair: Int, second: Bool, warmup: Int, count: Int,
        timing: inout SeriesTiming
    ) throws -> Trial
}

extension Server: MeasurementEndpoint {
    static let label = "shm"
    var drained: Bool {
        compositor.liveSurfaceIDs.isEmpty && !router.display.hasPendingStorage
            && !router.display.hasRunnableWork
    }
}

@main
struct WaylandBenchmarks {
    @MainActor static func main() {
        do { try measure() } catch {
            FileHandle.standardError.write(Data("Wayland benchmark failed: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    @MainActor private static func measure() throws {
        let cpu = try pinBenchmarkThread()
        print("Wayland benchmark CPU \(cpu)")
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--output"), index + 1 < args.count,
            let iterations = args.firstIndex(of: "--iterations"), iterations + 1 < args.count,
            let count = Int(args[iterations + 1]), count > 0
        else { throw BenchmarkFailure.argument("expected --output DIRECTORY --iterations COUNT") }
        let directory = URL(fileURLWithPath: args[index + 1], isDirectory: true)
        try series(
            Server.self, directory: directory, cpu: cpu, iterations: count, width: 640, height: 360,
            workloads: Workload.allCases, prefix: "", warmup: 256, samples: 2048)
        for endpoint: any MeasurementEndpoint.Type in [Server.self, StorageMeasurement.self] {
            for (width, height) in [(800, 600), (3840, 2160)] {
                try series(
                    endpoint, directory: directory, cpu: cpu, iterations: count, width: width,
                    height: height,
                    workloads: [.shmImport, .screencopy],
                    prefix: "\(endpoint.label)-\(width)x\(height)-",
                    warmup: width == 800 ? 256 : 32, samples: width == 800 ? 2048 : 256)
            }
        }

    }

    @MainActor private static func series(
        _ endpoint: any MeasurementEndpoint.Type,
        directory: URL, cpu: Int32, iterations count: Int,
        width: Int, height: Int, workloads: [Workload], prefix: String, warmup: Int, samples: Int
    ) throws {
        let started = now()
        var timing = SeriesTiming()
        let pairCount = 10
        var observations: [Workload: [[Distribution.Observation]]] = [:]
        for workload in workloads {
            observations[workload] = Array(repeating: [], count: pairCount)
        }
        for iteration in 0..<count {
            var trials: [Trial] = []
            let server = try endpoint.init(width: width, height: height)
            // Include the persistent copier and reusable slots in both
            // descriptor samples. Per-trial warmup still runs as usual.
            if workloads.contains(.shmImport) {
                let warming = now()
                var prime = SeriesTiming()
                _ = try server.run(
                    .shmImport, pair: 0, second: false, warmup: 1, count: 2, timing: &prime)
                timing.warmupNS += now() - warming
            }
            for pair in 0..<pairCount {
                for workload in workloads {
                    let sampling = now()
                    let before = try BenchmarkResourceSnapshot.capture()
                    timing.validationNS += now() - sampling
                    for second in [false, true] {
                        trials.append(
                            try server.run(
                                workload, pair: pair, second: second, warmup: warmup,
                                count: samples, timing: &timing
                            ))
                    }
                    let checking = now()
                    let after = try BenchmarkResourceSnapshot.capture()
                    guard before.openFileDescriptors == after.openFileDescriptors,
                        server.drained
                    else {
                        throw BenchmarkFailure.semantic(
                            "resources after \(workload) \(width)x\(height) iteration \(iteration) pair \(pair), drained=\(server.drained), fds=\(before.openFileDescriptors)->\(after.openFileDescriptors)"
                        )
                    }
                    timing.validationNS += now() - checking
                }
            }
            for trial in trials {
                timing.samples += trial.samples.count
                timing.exchangesNS += trial.samples.reduce(0) { $0 + $1.roundTripNS }
            }
            let computing = now()
            for trial in trials {
                observations[trial.workload]?[trial.pair].append(Distribution.Observation(trial))
            }
            timing.distributionNS += now() - computing
            let encoding = now()
            let data = try JSONEncoder().encode(trials)
            timing.serializationNS += now() - encoding
            let writing = now()
            try data.write(
                to: directory.appendingPathComponent(prefix + "wayland-\(iteration).json"))
            timing.writeNS += now() - writing
        }
        let computing = now()
        let summary = Distribution(cpu: cpu, iterations: count, observations: observations)
        timing.distributionNS += now() - computing
        let encoding = now()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(summary)
        timing.serializationNS += now() - encoding
        let writing = now()
        try data.write(to: directory.appendingPathComponent(prefix + "distribution.json"))
        timing.writeNS += now() - writing
        timing.finish(since: started)
        let report = try JSONEncoder().encode(timing)
        try report.write(to: directory.appendingPathComponent(prefix + "timing.json"))
        print(prefix + "timing", String(decoding: report, as: UTF8.self))
    }
}
