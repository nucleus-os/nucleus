#if os(Linux)
import Glibc
import NucleusCompositorRenderRuntime
import NucleusRenderModel
import NucleusRenderServerTestSupport
import Testing

/// The session's loop over the real renderer: it composes what is due, then
/// sleeps until an armed deadline, a flip, or an event.
@MainActor
@Suite(.serialized)
struct FrameLoopTests {
    /// A pass that draws nothing new flips nothing, so no event follows it.
    /// While the tree still animates, the pass leaves an output armed, or the
    /// loop sleeps through the animation and it ends only when something
    /// unrelated wakes it, as a spring's invisible last steps did at 120 Hz.
    /// The renderer decides what is new, so this runs on a render node.
    @Test func gpuDRM_anAnimationThatDrawsNothingNewKeepsTheLoopAwakeUntilItEnds() throws {
        guard let variable = unsafe getenv("NUCLEUS_TEST_DRM_RENDER_NODE"),
            case let node = unsafe String(cString: variable), !node.isEmpty
        else {
            try Test.cancel(
                "NUCLEUS_TEST_DRM_RENDER_NODE is not provisioned; the DRM lane runs only under Collider on a machine with a render node"
            )
        }
        let fixture = try #require(
            WaylandRouterTestFixture(
                renderNode: node,
                outputs: [
                    VirtualOutputBackend.Output(
                        id: 1, name: "DP-1", pixelWidth: 1280, pixelHeight: 720,
                        refreshMhz: 120_000)
                ]))
        let desktop = fixture.desktop
        Self.serve(fixture, forNs: 200_000_000)

        // A layer far outside the output: its opacity animates, and nothing
        // the output shows changes, so every pass draws nothing new.
        let layerID: UInt64 = 900_000
        var transaction = NucleusRenderModel.Transaction(contextId: compositorContextId)
        transaction.created = [
            LayerCreated(
                nodeId: layerID, kind: .container, position: Point2D(x: 20_000, y: 20_000),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 4, h: 4))
        ]
        transaction.inserted = [LayerInserted(nodeId: layerID, parentId: 0, index: 0)]
        guard case .success = desktop.store.ingest(transaction) else {
            Issue.record("the layer was rejected")
            return
        }
        Self.serve(fixture, forNs: 50_000_000)
        let token: UInt64 = 77
        var completed = false
        desktop.store.addCompletionObserver { event in
            if event.token == token { completed = true }
        }
        desktop.store.addAnimation(
            layerId: layerID,
            AnimationRecord(
                id: AnimationID(raw: 9), layerId: layerID,
                animation: .spring(
                    SpringAnimation(
                        keyPath: .opacity, fromValue: 1, toValue: 0.5,
                        mass: 1, stiffness: 676, damping: 52)),
                completionToken: CompletionToken(raw: token), beginTimePending: true))

        // The runtime's loop: collect demand after the turn's events, compose
        // what is due, then sleep until the earliest deadline or flip.
        let limit = Self.nowNs() + 3_000_000_000
        while !completed {
            desktop.backend.advanceToMonotonicNow()
            desktop.collectFrameDemand()
            desktop.renderDueOutputs()
            if completed { break }
            guard
                let next = [desktop.nextTickNs(), desktop.backend.nextFlipNs()]
                    .compactMap({ $0 }).min()
            else {
                Issue.record(
                    "the loop would sleep with the tree animating (active \(desktop.store.hasActiveAnimations))"
                )
                return
            }
            let now = Self.nowNs()
            guard now < limit else {
                Issue.record("the animation did not end within 3 s")
                return
            }
            if next > now { usleep(UInt32(min(next - now, 50_000_000) / 1_000)) }
        }
    }

    private static func serve(_ fixture: WaylandRouterTestFixture, forNs: UInt64) {
        let end = nowNs() + forNs
        while nowNs() < end {
            fixture.serveFrames()
            usleep(500)
        }
    }

    private static func nowNs() -> UInt64 {
        var now = timespec()
        unsafe clock_gettime(CLOCK_MONOTONIC, &now)
        return UInt64(now.tv_sec) * 1_000_000_000 + UInt64(now.tv_nsec)
    }
}
#endif
