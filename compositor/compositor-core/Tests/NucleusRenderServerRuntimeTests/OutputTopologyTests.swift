import NucleusCompositorRenderRuntime
import NucleusCompositorServer
import NucleusCompositorWaylandRuntime
import NucleusCompositorWindowManager
import NucleusCompositorWindowScene
import NucleusLayers
import NucleusRenderModel
import Testing

@testable import NucleusRenderServerRuntime

/// The output topology owner over the virtual backend: the desktop layout and
/// the backend's applied outputs follow what is connected, through the same
/// contract a session's connectors use.
@MainActor
private final class Topology {
    let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
    let server = NucleusCompositorServer()
    let windowManager: WindowManager
    let wayland: WaylandRuntime
    let backend: VirtualOutputBackend
    let frameDemand: DisplayFrameDemand
    let owner: OutputTopologyReconciler

    init() {
        windowManager = WindowManager(server: server)
        wayland = WaylandRuntime(server: server, windowManager: windowManager)
        wayland.activateRouter(
            author: WindowSceneAuthor(commitSinkFactory: { InMemoryCommitSink() }))
        backend = VirtualOutputBackend(store: store)
        frameDemand = DisplayFrameDemand(server: server, store: store)
        owner = OutputTopologyReconciler(
            defaultScale: 1, server: server, windowManager: windowManager,
            backend: backend, frameDemand: frameDemand, waylandRuntime: wayland)
    }

    var displayIDs: [UInt64] { server.layout.displays.map(\.id).sorted() }

    func display(_ id: UInt64) -> Display? { server.layout.display(id: id) }
}

private let wide = VirtualOutputBackend.Output(id: 1, pixelWidth: 2560, pixelHeight: 1440)
private let side = VirtualOutputBackend.Output(id: 2, pixelWidth: 1920, pixelHeight: 1080)

@MainActor
@Suite struct OutputTopologyTests {
    @Test func hotplugAddsAnOutputBesideTheFirstAndRemovalWithdrawsIt() {
        let topology = Topology()
        topology.backend.connect(wide)
        #expect(topology.owner.reconcile())
        #expect(topology.displayIDs == [1])
        #expect(topology.server.outputAvailability == .available)

        topology.backend.connect(side)
        #expect(topology.owner.reconcile())
        #expect(topology.displayIDs == [1, 2])
        #expect(topology.backend.appliedOutputIDs == [1, 2])
        // A new output joins to the right of the desktop.
        #expect(topology.display(2)?.logicalRect.x == 2560)
        #expect(topology.backend.attachment(of: 2)?.logicalX == 2560)

        topology.backend.disconnect(2)
        #expect(topology.owner.reconcile())
        #expect(topology.displayIDs == [1])
        #expect(topology.backend.appliedOutputIDs == [1])

        topology.backend.disconnect(1)
        #expect(topology.owner.reconcile())
        #expect(topology.displayIDs.isEmpty)
        #expect(topology.server.outputAvailability == .suspendedNoOutputs)
    }

    @Test func aModeChangeReattachesTheOutputWhereItWas() {
        let topology = Topology()
        topology.backend.connect(wide)
        topology.backend.connect(side)
        #expect(topology.owner.reconcile())

        var changed = side
        changed.pixelWidth = 1280
        changed.pixelHeight = 720
        topology.backend.connect(changed)
        #expect(topology.owner.reconcile())
        #expect(topology.display(2)?.pixelSize.width == 1280)
        #expect(topology.display(2)?.logicalRect.width == 1280)
        #expect(topology.display(2)?.logicalRect.x == 2560)
        #expect(topology.backend.attachment(of: 2)?.logicalWidth == 1280)
    }

    @Test func anAddedOutputThatFailsToAttachLeavesNoDisplay() {
        let topology = Topology()
        topology.backend.connect(wide)
        #expect(topology.owner.reconcile())
        topology.backend.failingAttaches = [2]
        topology.backend.connect(side)
        #expect(topology.owner.reconcile())
        #expect(topology.displayIDs == [1])
        #expect(topology.backend.appliedOutputIDs == [1])
    }

    @Test func aChangedOutputThatFailsToAttachIsWithdrawn() {
        let topology = Topology()
        topology.backend.connect(wide)
        topology.backend.connect(side)
        #expect(topology.owner.reconcile())
        topology.backend.failingAttaches = [2]
        var changed = side
        changed.refreshMhz = 144_000
        topology.backend.connect(changed)
        #expect(topology.owner.reconcile())
        #expect(topology.displayIDs == [1])
        #expect(topology.backend.appliedOutputIDs == [1])
    }

    @Test func aFailedRetirementKeepsTheAppliedTopology() {
        let topology = Topology()
        topology.backend.connect(wide)
        topology.backend.connect(side)
        #expect(topology.owner.reconcile())
        topology.backend.disconnect(2)
        topology.backend.nextRetirement = .failed
        #expect(!topology.owner.reconcile())
        #expect(topology.displayIDs == [1, 2])
        #expect(topology.backend.appliedOutputIDs == [1, 2])
    }

    @Test func aDrainingRetirementCompletesOnTheRetry() {
        let topology = Topology()
        topology.backend.connect(wide)
        topology.backend.connect(side)
        #expect(topology.owner.reconcile())
        topology.backend.disconnect(2)
        topology.backend.nextRetirement = .draining
        #expect(!topology.owner.reconcile())
        #expect(topology.displayIDs == [1, 2])
        #expect(topology.owner.continuePendingReconcile())
        #expect(topology.displayIDs == [1])
    }
}

/// Records what a backend reports.
@MainActor
private final class RecordingSink: OutputPresentationSink {
    var submitted: [OutputSubmission] = []
    var presented: [OutputPresentation] = []
    var discarded: [UInt64] = []

    func outputSubmitted(_ submission: OutputSubmission) { submitted.append(submission) }
    func outputPresented(_ presentation: OutputPresentation) {
        presented.append(presentation)
    }
    func outputPresentationDiscarded(
        outputID _: UInt64, outputGeneration _: UInt64, submissionID: UInt64
    ) {
        discarded.append(submissionID)
    }
}

@MainActor
@Suite struct VirtualOutputPresentationTests {
    /// A scene with a client surface at `x` in the compositor's root.
    private func scene(surface: UInt32, x: Float) -> NucleusRenderModel.Transaction {
        var window = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: x, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 200, h: 200))
        window.initialContent = .external(IOSurfaceID(raw: surface))
        var transaction = NucleusRenderModel.Transaction(contextId: compositorContextId)
        transaction.created = [window]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        return transaction
    }

    @Test func aFrameReportsTheSurfacesItsPlanSamplesAndPresentsAtItsTarget() {
        let topology = Topology()
        let sink = RecordingSink()
        topology.backend.presentationSink = sink
        topology.backend.connect(wide)
        topology.backend.connect(side)
        #expect(topology.owner.reconcile())
        // The surface sits on the first output, wholly left of the second.
        guard case .success = topology.store.ingest(scene(surface: 7, x: 100)) else {
            Issue.record("scene setup was rejected")
            return
        }

        #expect(topology.backend.renderOutputs([1: 1_000_000_000, 2: 1_000_000_000]))
        let byOutput = Dictionary(
            uniqueKeysWithValues: sink.submitted.map { ($0.outputID, $0) })
        #expect(byOutput[1]?.sampledIOSurfaceIDs == [7])
        #expect(byOutput[2]?.sampledIOSurfaceIDs == [])
        // Every output presented the scene, so the tree has nothing pending.
        #expect(!topology.store.presentDirty)

        // Nothing presents before its target; then each at its target.
        topology.backend.advance(toNanoseconds: 999_000_000)
        #expect(sink.presented.isEmpty)
        topology.backend.advance(toNanoseconds: 1_000_000_000)
        #expect(sink.presented.map(\.presentationNs) == [1_000_000_000, 1_000_000_000])
        #expect(
            Set(sink.presented.map(\.submissionID)) == Set(sink.submitted.map(\.submissionID)))

        // An unchanged scene submits nothing more.
        #expect(!topology.backend.renderOutputs([1: 1_016_000_000]))
    }

    @Test func aFrameStillInFlightIsDiscardedWhenItsOutputRetires() {
        let topology = Topology()
        let sink = RecordingSink()
        topology.backend.presentationSink = sink
        topology.backend.connect(wide)
        #expect(topology.owner.reconcile())
        guard case .success = topology.store.ingest(scene(surface: 7, x: 100)) else {
            Issue.record("scene setup was rejected")
            return
        }
        #expect(topology.backend.renderOutputs([1: 1_000_000_000]))
        topology.backend.disconnect(1)
        #expect(topology.owner.reconcile())
        #expect(sink.discarded == sink.submitted.map(\.submissionID))
        topology.backend.advance(toNanoseconds: 2_000_000_000)
        #expect(sink.presented.isEmpty)
    }
}
