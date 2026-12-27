#if os(Linux)
import Glibc
package import NucleusPresentation
package import WaylandClientDispatch
import WaylandProtocolTypes

package func renderNow() -> UInt64 {
    var now = timespec()
    guard unsafe clock_gettime(CLOCK_MONOTONIC, &now) == 0 else { return 0 }
    return UInt64(now.tv_sec) * 1_000_000_000 + UInt64(now.tv_nsec)
}

/// One callback slot and eight outstanding feedback records per output.
/// Only the renderer mutates the grid. A tick hands the UI a value.
package final class NucleusSurfaceFrameClock {
    package let surface: WaylandRenderProxy<WlSurfaceClient>
    private let presentation: WaylandRenderProxy<WpPresentationClient>?
    private var callback: WaylandRenderProxy<WlCallbackClient>?
    private var submission: ((WaylandCommitOutcome) -> Void)?
    package private(set) var grid = PresentationGrid()
    private var feedbacks:
        [UInt: (
            WaylandRenderProxy<WpPresentationFeedbackClient>, FrameTarget, [UInt64],
            NucleusSurfaceUse
        )] = [:]
    package private(set) var target: FrameTarget?
    package private(set) var latency = InputLatencyLog()
    package var input: [UInt64] = []
    package var ready: Bool { callback == nil && feedbacks.count < 8 }

    package init(
        surface: WaylandRenderProxy<WlSurfaceClient>,
        presentation: WaylandRenderProxy<WpPresentationClient>?
    ) {
        self.surface = surface
        self.presentation = presentation
    }

    package func takeTarget() -> FrameTarget? {
        defer { target = nil }
        return target
    }

    package func commit(
        _ state: WaylandRenderState, use: NucleusSurfaceUse?, target: FrameTarget,
        completion: @escaping (WaylandCommitOutcome) -> Void,
        encode: () throws(WaylandProxyError) -> Void
    ) throws(WaylandProxyError) {
        guard ready else { throw .queueFull }
        // One in flight per surface makes the surface itself the receipt key.
        do {
            try surface.submit(state, token: surface.identity) { () throws(WaylandProxyError) in
                callback = try surface.frame()
                if let use, let presentation {
                    let proxy = try presentation.feedback(surface: surface)
                    feedbacks[proxy.identity] = (proxy, target, input, use)
                } else {
                    use?.finishFeedback(.cancelled)
                }
                try encode()
            }
        } catch {
            cancel(use)
            throw error
        }
        input.removeAll()
        self.target = nil
        submission = { [weak self] outcome in
            use?.submitted(outcome)
            if outcome != .committed { self?.cancel(use) }
            completion(outcome)
        }
    }

    private func cancel(_ use: NucleusSurfaceUse?) {
        callback = nil
        use?.submitted(.superseded)
        if let key = feedbacks.first(where: { $0.value.3 === use })?.key {
            feedbacks[key] = nil
        }
    }

    package func receive(_ id: UInt, _ event: WaylandRenderEvent) {
        switch event {
        case .submission(let outcome):
            let finish = submission
            submission = nil
            finish?(outcome)
        case .tick:
            guard callback?.identity == id else { return }
            callback = nil
            let now = renderNow()
            target = grid.target(tickedAt: now, earlyCallback: feedbacks.isEmpty ? nil : now)
        case .presented(let hi, let lo, let ns, let refresh, let flags):
            guard let (_, aimed, timestamps, use) = feedbacks.removeValue(forKey: id) else {
                return
            }
            let time = (UInt64(hi) << 32 | UInt64(lo)) &* 1_000_000_000 &+ UInt64(ns)
            let kinds = WpPresentationFeedbackKind(rawValue: flags)
            let variable = kinds.contains(.variableRate)
            let known = (presentation?.version ?? 0) < 3 || variable || kinds.contains(.fixedRate)
            grid.presented(
                at: time, refreshNanoseconds: known ? UInt64(refresh) : 0,
                variableRate: variable, target: aimed)
            latency.presented(timestamps, atNanoseconds: time)
            use.finishFeedback(.presented, presentedNanoseconds: time)
        case .discarded:
            feedbacks.removeValue(forKey: id)?.3.finishFeedback(.discarded)
        case .released: break
        }
    }

    package func disarm() {
        submission?(.disconnected)
        submission = nil
        callback = nil
        for entry in feedbacks.values { entry.3.finishFeedback(.cancelled) }
        feedbacks.removeAll()
    }
    deinit { disarm() }
}
#endif
