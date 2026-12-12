import Foundation

/// Every pair has one observation per Collider iteration on each side.
/// Compare medians across those iterations. Keep the original trial samples
/// so isolated slow dispatches remain available for diagnosis.
struct Distribution: Codable {
    let cpu: Int32
    let iterations: Int
    let workloads: [String: Metrics]

    struct Metrics: Codable {
        let batchesPerSecond: Pairs
        let dispatchAndFlushP99NS: Pairs
        let roundTripP99NS: Pairs
    }

    struct Pairs: Codable {
        let first: [Double]
        let second: [Double]
        let median: Double
        let regressionAllowance: Double

        init(
            _ pairs: [[Observation]], _ metric: KeyPath<Observation, Double>,
            throughput: Bool = false
        ) {
            let a = pairs.map { pair in
                medianValue(pair.filter { !$0.second }.map { $0[keyPath: metric] })
            }
            let b = pairs.map { pair in
                medianValue(pair.filter { $0.second }.map { $0[keyPath: metric] })
            }
            first = a
            second = b
            median = medianValue(a + b)
            let changes = zip(a, b).map { before, after in
                throughput ? 1 - after / before : after / before - 1
            }
            regressionAllowance = max(0, percentile(changes, 95))
        }
    }

    struct Observation {
        let second: Bool
        let rate: Double
        let dispatch: Double
        let roundTrip: Double

        init(_ trial: Trial) {
            second = trial.second
            let latency = trial.samples.map(\.roundTripNS)
            rate = 1e9 * Double(latency.count) / Double(latency.reduce(0, +))
            dispatch = Double(percentile(trial.samples.map(\.dispatchAndFlushNS), 99))
            roundTrip = Double(percentile(latency, 99))
        }
    }

    init(cpu: Int32, iterations: Int, observations: [Workload: [[Observation]]]) {
        self.cpu = cpu
        self.iterations = iterations
        workloads = Dictionary(
            uniqueKeysWithValues: observations.map { workload, pairs in
                (
                    workload.rawValue,
                    Metrics(
                        batchesPerSecond: Pairs(pairs, \.rate, throughput: true),
                        dispatchAndFlushP99NS: Pairs(pairs, \.dispatch),
                        roundTripP99NS: Pairs(pairs, \.roundTrip))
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
