#if LAYOUT_SOLVE
internal import Dispatch

// Only the split benchmark samples this boundary. Take the timestamp
// before touching the counters, using the same clock as ViewRun.
@MainActor
package enum LayoutSolveTiming {
    private static var end: UInt64?
    private static var delivered: UInt64?
    private static var passes = 0

    package static func reset() {
        end = nil
        delivered = nil
        passes = 0
    }

    static func placed() {
        end = DispatchTime.now().uptimeNanoseconds
        passes += 1
    }

    static func applied() {
        delivered = DispatchTime.now().uptimeNanoseconds
    }

    package static func result(finished: UInt64) -> (end: UInt64, delivered: UInt64, passes: Int) {
        // A clean scheduler return has no placement or delivery.
        precondition((end == nil) == (delivered == nil))
        return (end ?? finished, delivered ?? finished, passes)
    }
}
#endif

#if LAYOUT_DIAGNOSTICS || LAYOUT_PHASES

@MainActor
package final class ViewLayoutDiagnostics {
    static var current = ViewLayoutDiagnostics()
    #if LAYOUT_PHASES
    // Retain only scalar observations until the trace ends. Formatting a
    // row or reconstructing a hierarchy between steps changes first use.
    private let core = LayoutDiagnostics.current
    package var constructing = Duration.zero
    package var allocating = Duration.zero
    package var attaching = Duration.zero
    private var styling = Duration.zero
    package static func currentStyleSample(_ start: ContinuousClock.Instant) {
        current.styling += start.duration(to: .now)
    }
    var initializing = Duration.zero
    var registering = Duration.zero
    var compiling = Duration.zero
    var retiring = Duration.zero
    var arranging = Duration.zero
    var geometryEffects = Duration.zero
    var finishingPass = Duration.zero
    #endif
    var countReads = 0
    var childReads = 0
    var styleReads = 0
    var ruleReads = 0
    var stateAccesses = 0
    var measurements = 0
    var tightMeasurements = 0
    var forwardedLinks = 0
    var nativePrefixUpdates = 0
    var directRetirements = 0
    var measured: Set<ObjectIdentifier> = []
    var changed = 0
    var isolatedChanges = 0
    var siblingRanges = 0
    var deliveryBytes = 0
    package private(set) var delivered: Set<ObjectIdentifier> = []
    var solver = Duration.zero
    var delivery = Duration.zero
    var hooks = Duration.zero
    var hookCalls = 0
    var schedulerVisits = 0
    var frameWrites = 0
    var translatedFrames = 0
    var directFrames = 0
    var recipientChanges = 0
    var ancestorMarks = 0
    var dirtyChildInsertions = 0
    var frameRequests = 0
    var hostNotifications = 0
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
        return core.counters + [
            ("solverNs", solver.layoutNanoseconds), ("deliveryNs", delivery.layoutNanoseconds),
            ("hooksNs", hooks.layoutNanoseconds),
            ("arrangeNs", arranging.layoutNanoseconds),
            ("geometryEffectsNs", geometryEffects.layoutNanoseconds),
            ("finishPassNs", finishingPass.layoutNanoseconds),
            ("constructNs", constructing.layoutNanoseconds),
            ("allocationEntryNs", allocating.layoutNanoseconds),
            ("attachNs", attaching.layoutNanoseconds),
            ("initializeNs", initializing.layoutNanoseconds),
            ("registerNs", registering.layoutNanoseconds),
            ("styleNs", styling.layoutNanoseconds),
            ("compileNs", compiling.layoutNanoseconds),
            ("retireNs", retiring.layoutNanoseconds),
        ]
        #else
        let calls =
            countReads + childReads + styleReads + ruleReads + stateAccesses
            + measurements
        return LayoutDiagnostics.current.counters + [
            ("hostCalls", calls), ("countReads", countReads),
            ("childReads", childReads), ("styleReads", styleReads),
            ("stateAccesses", stateAccesses),
            ("tightMeasurements", tightMeasurements),
            ("forwardedLinks", forwardedLinks), ("nativePrefixUpdates", nativePrefixUpdates),
            ("directRetirements", directRetirements),
            ("measurements", measurements), ("remeasurements", measurements - measured.count),
            ("changed", changed), ("delivered", delivered.count), ("hookCalls", hookCalls),
            ("isolatedChanges", isolatedChanges), ("siblingRanges", siblingRanges),
            ("deliveryBytes", deliveryBytes),
            ("schedulerVisits", schedulerVisits), ("frameWrites", frameWrites),
            ("translatedFrames", translatedFrames),
            ("directFrames", directFrames), ("recipientChanges", recipientChanges),
            ("ancestorMarks", ancestorMarks), ("frameRequests", frameRequests),
            ("dirtyChildInsertions", dirtyChildInsertions),
            ("hostNotifications", hostNotifications),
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
