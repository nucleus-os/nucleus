#if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES
import AufbauCore

@MainActor
package final class ViewLayoutDiagnostics {
    static var current = ViewLayoutDiagnostics()
    var parentReads = 0
    var countReads = 0
    var childReads = 0
    var styleReads = 0
    var stateAccesses = 0
    var measurements = 0
    var measured: Set<ObjectIdentifier> = []
    var changed = 0
    package private(set) var delivered: Set<ObjectIdentifier> = []
    var solver = Duration.zero
    var delivery = Duration.zero
    var hooks = Duration.zero
    var hookCalls = 0
    package enum Callback {
        case measure(ObjectIdentifier, LayoutProposal)
        case arrange(ObjectIdentifier)
        case layout(ObjectIdentifier)
    }
    package private(set) var callbacks: [Callback] = []

    func measure(_ view: View, _ proposal: LayoutProposal) {
        measurements += 1
        measured.insert(ObjectIdentifier(view))
        callbacks.append(.measure(ObjectIdentifier(view), proposal))
    }

    func layout(_ view: View) {
        hookCalls += 1
        callbacks.append(.layout(ObjectIdentifier(view)))
    }

    func arrange(_ view: View) {
        precondition(delivered.insert(ObjectIdentifier(view)).inserted)
        callbacks.append(.arrange(ObjectIdentifier(view)))
    }

    package static func begin() -> ViewLayoutDiagnostics {
        LayoutDiagnostics.current = LayoutDiagnostics()
        current = ViewLayoutDiagnostics()
        return current
    }

    package func counters(_ views: [View]) -> [(String, Int)] {
        #if LAYOUT_PHASES
        return LayoutDiagnostics.current.counters + [
            ("solverNs", solver.layoutNanoseconds), ("deliveryNs", delivery.layoutNanoseconds),
            ("hooksNs", hooks.layoutNanoseconds),
        ]
        #else
        let calls =
            parentReads + countReads + childReads + styleReads + stateAccesses + measurements
        return LayoutDiagnostics.current.counters + [
            ("hostCalls", calls), ("parentReads", parentReads), ("countReads", countReads),
            ("childReads", childReads), ("styleReads", styleReads),
            ("stateAccesses", stateAccesses),
            ("measurements", measurements), ("remeasurements", measurements - measured.count),
            ("changed", changed), ("delivered", delivered.count), ("hookCalls", hookCalls),
            ("alternateBytes", views.reduce(0) { $0 + $1.layoutState.alternateBytes }),
        ]
        #endif
    }
}
#endif
