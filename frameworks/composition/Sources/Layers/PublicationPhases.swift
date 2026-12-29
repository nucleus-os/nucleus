#if PUBLICATION_PHASES
internal import Dispatch

// The headless diagnostic runs a single synchronous publication at a time.
// Record consecutive intervals on one clock, even across the sink boundary.
@MainActor
package enum PublicationPhases {
    package enum Stage: Int, CaseIterable {
        case schedule, traversal, snapshot, topology, properties, content, animations, stageCache
        case completion, materialize, submit, lower, validate, apply, accepted, cache, cleanup
    }

    private static var durations = Array(repeating: UInt64(0), count: Stage.allCases.count)
    private static var previous: UInt64?

    package static func begin() {
        precondition(previous == nil)
        for index in durations.indices { durations[index] = 0 }
        previous = DispatchTime.now().uptimeNanoseconds
    }

    package static func end(_ stage: Stage, at timestamp: UInt64? = nil) {
        guard let start = previous else { return }
        let now = timestamp ?? DispatchTime.now().uptimeNanoseconds
        durations[stage.rawValue] += now - start
        previous = now
    }

    package static func finish() -> [String: UInt64] {
        end(.cleanup)
        previous = nil
        return Dictionary(
            uniqueKeysWithValues: Stage.allCases.map { ("ui_\($0)", durations[$0.rawValue]) })
    }
}
#endif
