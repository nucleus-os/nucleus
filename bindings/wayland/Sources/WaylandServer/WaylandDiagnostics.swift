import Tracy

/// Use a finite set of plot names. A client can affect values but cannot
/// intern new labels, put protocol strings in a trace or grow per-peer tracks.
@MainActor
package enum WaylandDiagnostics {
    package enum BufferWait: Int { case ready, storage, acquire }

    package static func bufferWait(_ reason: BufferWait) {
        guard Trace.enabled else { return }
        Trace.plot("Wayland buffer wait", Int64(reason.rawValue))
    }

    static func turn(_ observation: WaylandScheduler.Observation) {
        guard Trace.enabled else { return }
        Trace.plot(
            "Wayland ready delay (ns)",
            nanoseconds(observation.ready.duration(to: observation.start)))
        Trace.plot("Wayland service (ns)", nanoseconds(observation.duration))
        Trace.plot("Wayland source", observation.token)
        Trace.plot("Wayland round", observation.round)
        Trace.plot("Wayland requests", Int64(observation.requests))
        Trace.plot("Wayland runnable", Int64(observation.runnable))
        Trace.plot("Wayland wait", Int64(observation.wait.rawValue))
    }

    private static func nanoseconds(_ duration: Duration) -> Int64 {
        let parts = duration.components
        let (seconds, overflow) = parts.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        let (result, additionOverflow) = seconds.addingReportingOverflow(
            parts.attoseconds / 1_000_000_000)
        return overflow || additionOverflow ? .max : result
    }

    static func snapshotWait(_ duration: Duration) {
        guard Trace.enabled else { return }
        Trace.plot("Wayland SHM commit to pixels (ns)", nanoseconds(duration))
    }

    static func peak(_ item: WaylandAccounts.Item, _ count: Int, aggregate: Bool) {
        guard Trace.enabled else { return }
        let scope = aggregate ? "display" : "client"
        Trace.plot("Wayland \(scope) peak \(item)", Int64(count))
    }

    static func disconnected(_ reason: WaylandServerConnection.End) {
        guard Trace.enabled else { return }
        Trace.message("Wayland disconnect \(reason)")
    }
}
