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

/// Measures `scripted` against `budget` and returns its report, if one was
/// written.
@MainActor
private func measure(
    _ scripted: Scripted, budget: MetricBudget, arguments: [String] = []
) async throws -> String {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("benchmark-program-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try await BenchmarkProgram.run(
        workloads: [scripted.workload(budget: budget)],
        arguments: ["--output", directory.path] + arguments, productName: "Scripted")
    return String(
        decoding: try Data(contentsOf: directory.appendingPathComponent("report.json")),
        as: UTF8.self)
}

@MainActor
@Test
func aMeasurementRunsItsIterationsAndWritesItsReport() async throws {
    let scripted = Scripted(4)
    let report = try await measure(
        scripted, budget: .exact("operations", 4), arguments: ["--iterations", "5"])
    #expect(scripted.runs == 5)
    #expect(report.contains("\"iterations\" : 5"))
}

@MainActor
@Test
func aMeasurementFailsACountOutsideItsBudget() async {
    await #expect {
        try await measure(Scripted(5), budget: .maximum("operations", 4))
    } throws: { error in
        guard case BenchmarkFailure.budget(_, "operations", .maximum, 4, 5) = error else {
            return false
        }
        return true
    }
}

@MainActor
@Test
func aMeasurementFailsAWorkloadWhoseStructureDiffersBetweenRuns() async {
    await #expect {
        try await measure(Scripted(4, 5), budget: .maximum("operations", 8))
    } throws: { error in
        guard case BenchmarkFailure.nondeterministic = error else { return false }
        return true
    }
}

@MainActor
@Test
func aProgramWithoutAnOutputIsRefused() async {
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
