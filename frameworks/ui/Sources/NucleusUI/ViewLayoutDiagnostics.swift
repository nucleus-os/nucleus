#if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES

@MainActor
package final class ViewLayoutDiagnostics {
    static var current = ViewLayoutDiagnostics()
    var parentReads = 0
    var countReads = 0
    var childReads = 0
    var styleReads = 0
    var ruleReads = 0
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
        case measure(ObjectIdentifier, String)
        case arrange(ObjectIdentifier)
        case layout(ObjectIdentifier)
    }
    package private(set) var callbacks: [Callback] = []

    func measure(_ view: View, _ proposal: LayoutProposal) {
        measurements += 1
        measured.insert(ObjectIdentifier(view))
        func axis(_ value: LayoutAxis) -> String {
            func number(_ value: Double?) -> String { value.map { String($0) } ?? "-" }
            return
                "\(value.minimum) \(value.available) \(number(value.definite)) \(number(value.percentageBase))"
        }
        let offer =
            "\(axis(proposal.width)) \(axis(proposal.height)) \(proposal.direction) \(proposal.environmentRevision)"
        callbacks.append(.measure(ObjectIdentifier(view), offer))
    }

    package static var typeSizes: [(String, Int, Int, Int)] {
        LayoutDiagnostics.typeSizes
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
            parentReads + countReads + childReads + styleReads + ruleReads + stateAccesses
            + measurements
        return LayoutDiagnostics.current.counters + [
            ("hostCalls", calls), ("parentReads", parentReads), ("countReads", countReads),
            ("childReads", childReads), ("styleReads", styleReads),
            ("stateAccesses", stateAccesses),
            ("measurements", measurements), ("remeasurements", measurements - measured.count),
            ("changed", changed), ("delivered", delivered.count), ("hookCalls", hookCalls),
            (
                "alternateBytes",
                views.reduce(0) { sum, view in
                    guard let attachment = view.layoutAttachment else { return sum }
                    return sum + attachment.store.withState(attachment.token) { $0.alternateBytes }
                }
            ),
            ("ruleReads", ruleReads),
            ("scratchBytes", views.first?.layoutAttachment?.store.scratchBytes ?? 0),
        ]
        #endif
    }
}
#endif
