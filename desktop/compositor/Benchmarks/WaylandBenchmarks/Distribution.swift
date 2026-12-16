import Foundation

/// Summarize independent iterations. The raw trials retain every stall.
struct Distribution: Encodable {
    let cpu: Int32
    let iterations: Int
    let workloads: [String: Metrics]

    struct Metrics: Encodable {
        let batchesPerSecond: Double
        let dispatchAndFlushP99NS: Double
        let roundTripP99NS: Double
    }

    struct Observation {
        let rate: Double
        let dispatch: Double
        let roundTrip: Double

        init(_ trial: Trial) {
            let latency = trial.samples.map(\.roundTripNS)
            rate = 1e9 * Double(latency.count) / Double(latency.reduce(0, +))
            dispatch = Double(percentile(trial.samples.map(\.dispatchAndFlushNS), 99))
            roundTrip = Double(percentile(latency, 99))
        }
    }

    init(cpu: Int32, iterations: Int, observations: [Workload: [Observation]]) {
        self.cpu = cpu
        self.iterations = iterations
        workloads = Dictionary(
            uniqueKeysWithValues: observations.map { workload, trials in
                (
                    workload.rawValue,
                    Metrics(
                        batchesPerSecond: medianValue(trials.map(\.rate)),
                        dispatchAndFlushP99NS: medianValue(trials.map(\.dispatch)),
                        roundTripP99NS: medianValue(trials.map(\.roundTrip)))
                )
            })
    }
}

private func medianValue(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
}

private func percentile<T: Comparable>(_ values: [T], _ percent: Int) -> T {
    values.sorted()[(values.count * percent + 99) / 100 - 1]
}
