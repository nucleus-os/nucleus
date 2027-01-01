#if os(Linux)
import Glibc
package import BitmeadowPresentation
package import WaylandClientDispatch
import WaylandProtocolTypes

package func renderNow() -> UInt64 {
    var now = timespec()
    guard unsafe clock_gettime(CLOCK_MONOTONIC, &now) == 0 else { return 0 }
    return UInt64(now.tv_sec) * 1_000_000_000 + UInt64(now.tv_nsec)
}

/// One callback slot and eight outstanding feedback records per output.
/// Only the renderer mutates the grid. A tick hands the UI a value.
package final class BitmeadowSurfaceFrameClock {
    package let surface: WaylandRenderProxy<WlSurfaceClient>
    private let presentation: WaylandRenderProxy<WpPresentationClient>?
    private var callback: WaylandRenderProxy<WlCallbackClient>?
    private var submission: ((WaylandCommitOutcome) -> Void)?
    package private(set) var grid = PresentationGrid()
    private struct Pending {
        let proxy: WaylandRenderProxy<WpPresentationFeedbackClient>
        let target: FrameTarget
        let use: BitmeadowSurfaceUse
        let observe: ((WindowFrameProbe.Event) -> Void)?
        var output: UInt64?
    }
    private var feedbacks: [UInt: Pending] = [:]
    private var output: UInt64?
    package private(set) var target: FrameTarget?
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
        _ state: WaylandRenderState, use: BitmeadowSurfaceUse?, target: FrameTarget,
        observe: ((WindowFrameProbe.Event) -> Void)? = nil,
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
                    feedbacks[proxy.identity] = Pending(
                        proxy: proxy, target: target, use: use, observe: observe)
                } else {
                    observe?(.cancelled)
                    use?.finishFeedback(.cancelled)
                }
                try encode()
            }
        } catch {
            cancel(use)
            throw error
        }
        self.target = nil
        submission = { [weak self] outcome in
            use?.submitted(outcome)
            if outcome != .committed { self?.cancel(use) }
            completion(outcome)
        }
    }

    private func cancel(_ use: BitmeadowSurfaceUse?) {
        callback = nil
        use?.submitted(.superseded)
        if let key = feedbacks.first(where: { $0.value.use === use })?.key {
            feedbacks.removeValue(forKey: key)?.observe?(.cancelled)
        }
    }

    package func receive(_ id: UInt, _ event: WaylandRenderEvent) {
        switch event {
        case .submission(let outcome):
            let finish = submission
            submission = nil
            finish?(outcome)
        case .tick(let start):
            guard callback?.identity == id else { return }
            callback = nil
            let now = renderNow()
            target = grid.target(tickedAt: now, earlyCallback: feedbacks.isEmpty ? nil : now)
            if start > 0 { target?.callbackNanoseconds = start }
        case .output(let identity):
            if feedbacks[id]?.output == nil { feedbacks[id]?.output = UInt64(identity) }
        case .presented(let hi, let lo, let ns, let refresh, let seqHi, let seqLo, let flags):
            guard let pending = feedbacks.removeValue(forKey: id) else { return }
            let time = (UInt64(hi) << 32 | UInt64(lo)) &* 1_000_000_000 &+ UInt64(ns)
            let kinds = WpPresentationFeedbackKind(rawValue: flags)
            let variable = kinds.contains(.variableRate)
            let known = (presentation?.version ?? 0) < 3 || variable || kinds.contains(.fixedRate)
            if output != pending.output {
                output = pending.output
                grid = PresentationGrid()
            }
            grid.presented(
                at: time, refreshNanoseconds: known ? UInt64(refresh) : 0,
                variableRate: variable, target: pending.target)
            if let observe = pending.observe {
                let sequence = UInt64(seqHi) << 32 | UInt64(seqLo)
                observe(
                    .presented(
                        Self.evidence(
                            time: time, output: output, sequence: sequence,
                            refresh: UInt64(refresh),
                            hardwareClock: kinds.contains(.hwClock),
                            fixed: known && !variable, variable: variable)))
            }
            pending.use.finishFeedback(.presented, presentedNanoseconds: time)
        case .discarded:
            guard let pending = feedbacks.removeValue(forKey: id) else { return }
            pending.observe?(.discarded)
            pending.use.finishFeedback(.discarded)
        case .released: break
        }
    }

    /// In particular, hardware completion alone cannot date visibility.
    /// With no clock claim or refresh period the time can be only a receipt.
    static func evidence(
        time: UInt64, output: UInt64?, sequence: UInt64, refresh: UInt64,
        hardwareClock: Bool, fixed: Bool, variable: Bool
    ) -> WindowFrameProbe.Presentation {
        let rate: WindowFrameProbe.Refresh =
            variable ? .variable : (fixed && refresh > 0 ? .fixed(refresh) : .unknown)
        return .init(
            time: time,
            source: hardwareClock ? .hardwareClock : (refresh == 0 ? .receipt : .estimated),
            output: output, sequence: sequence == 0 ? nil : sequence, refresh: rate)
    }

    package func disarm() {
        submission?(.disconnected)
        submission = nil
        callback = nil
        for entry in feedbacks.values {
            entry.observe?(.cancelled)
            entry.use.finishFeedback(.cancelled)
        }
        feedbacks.removeAll()
    }
    deinit { disarm() }
}
#endif
