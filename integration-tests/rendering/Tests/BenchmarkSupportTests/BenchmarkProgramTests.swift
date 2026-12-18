import BenchmarkSupport
import Foundation
import Testing

/// A workload whose one metric is whatever each run reports, in order.
@MainActor
private final class Scripted {
    private var reports: [UInt64]
    private(set) var runs = 0

    init(_ reports: UInt64...) {
        self.reports = reports
    }

    func workload(budget: MetricBudget) -> BenchmarkWorkload {
        BenchmarkWorkload(
            category: "scripted", name: "counted", inputSize: 1, seed: 1,
            budgets: [budget]
        ) {
            self.runs += 1
            let report = self.reports.count > 1 ? self.reports.removeFirst() : self.reports[0]
            return BenchmarkSample(metrics: ["operations": report], semanticChecksum: report)
        }
    }
}

@MainActor
@Test
func aProgramWithoutArgumentsChecksEachWorkloadTwice() async throws {
    let scripted = Scripted(4)
    try await BenchmarkProgram.run(
        workloads: [scripted.workload(budget: .exact("operations", 4))],
        arguments: [], productName: "Scripted")
    #expect(scripted.runs == 2)
}

@MainActor
@Test
func aCheckFailsACountOutsideItsBudget() async {
    let scripted = Scripted(5)
    await #expect {
        try await BenchmarkProgram.run(
            workloads: [scripted.workload(budget: .maximum("operations", 4))],
            arguments: [], productName: "Scripted")
    } throws: { error in
        guard case BenchmarkFailure.budget(_, "operations", .maximum, 4, 5) = error else {
            return false
        }
        return true
    }
}

@MainActor
@Test
func aCheckFailsAWorkloadWhoseStructureDiffersBetweenRuns() async {
    let scripted = Scripted(4, 5)
    await #expect {
        try await BenchmarkProgram.run(
            workloads: [scripted.workload(budget: .maximum("operations", 8))],
            arguments: [], productName: "Scripted")
    } throws: { error in
        guard case BenchmarkFailure.nondeterministic = error else { return false }
        return true
    }
}

@MainActor
@Test
func aMeasurementRunsItsIterationsAndWritesItsReport() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("benchmark-program-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let scripted = Scripted(4)
    try await BenchmarkProgram.run(
        workloads: [scripted.workload(budget: .exact("operations", 4))],
        arguments: ["--output", directory.path, "--iterations", "5"], productName: "Scripted")
    #expect(scripted.runs == 5)
    let report = try Data(contentsOf: directory.appendingPathComponent("report.json"))
    #expect(String(decoding: report, as: UTF8.self).contains("\"iterations\" : 5"))
}

@MainActor
@Test
func iterationsWithoutAnOutputAreRefused() async {
    let scripted = Scripted(4)
    await #expect {
        try await BenchmarkProgram.run(
            workloads: [scripted.workload(budget: .exact("operations", 4))],
            arguments: ["--iterations", "5"], productName: "Scripted")
    } throws: { error in
        guard case BenchmarkFailure.argument = error else { return false }
        return true
    }
    #expect(scripted.runs == 0)
}
