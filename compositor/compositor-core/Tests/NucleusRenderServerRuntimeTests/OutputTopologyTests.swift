import Foundation
import NucleusCompositorColorProfile
import NucleusCompositorLcmsC
import NucleusCompositorRenderRuntime
import NucleusCompositorServer
import NucleusCompositorServerTypes
import NucleusCompositorWaylandRuntime
import NucleusCompositorWindowManager
import NucleusCompositorWindowScene
import NucleusConfig
import NucleusLayers
import NucleusRenderModel
import NucleusRenderer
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
    let owner: OutputTopology
    let policy = RecordingPolicy()

    init() {
        windowManager = WindowManager(server: server)
        wayland = WaylandRuntime(
            server: server, windowManager: windowManager,
            author: WindowSceneAuthor(commitSinkFactory: { InMemoryCommitSink() }))!
        backend = VirtualOutputBackend(server: server, store: store, startNs: 1_000_000_000)
        frameDemand = DisplayFrameDemand(server: server, store: store)
        owner = OutputTopology(
            defaultScale: 1, server: server, windowManager: windowManager,
            backend: backend, frameDemand: frameDemand, waylandRuntime: wayland)
        server.policy = policy
    }

    /// The state of the connected output with `id`.
    func state(_ id: UInt64) -> OutputState? { owner.states.first { $0.id == id } }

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

/// Records the output removals the gesture policy hears of.
@MainActor
private final class RecordingPolicy: CompositorPolicy {
    var outputsWillRemove: [DisplayID] = []

    func gestureOutputWillRemove(_ outputID: DisplayID) { outputsWillRemove.append(outputID) }
    func dispatchKeybind(keycode _: UInt32, modifiers _: UInt64, pressed _: Bool)
        -> KeybindOutcome
    { KeybindOutcome(kind: .pass, action: 0, value: 0) }
    func dispatchGesture(_: NormalizedGestureEvent, target _: GesturePolicyTarget?)
        -> GesturePolicyOutcome
    { .client }
    func cancelActiveGesture() {}
    func cursorApplyDefault() {}
    func cursorApplyNamed(_: String) {}
    func acceptedShellAction(action _: UInt8, configurationIndex _: UInt32, value _: UInt32) {}
    func showWindowMenu(windowID _: UInt64, x _: Double, y _: Double, capabilities _: UInt32) {}
}

private let dp1 = VirtualOutputBackend.Output(
    id: 1, name: "DP-1", pixelWidth: 2560, pixelHeight: 1440)
private let hdmi = VirtualOutputBackend.Output(
    id: 2, name: "HDMI-A-1", pixelWidth: 1920, pixelHeight: 1080)

/// One value per output: configuration, display tools, and hotplug all
/// change an output through its `OutputState`, and everything that shows it
/// follows that state.
@MainActor
@Suite struct OutputStateOwnershipTests {
    private func request(
        _ id: UInt64, enabled: Bool = true, scale: Double? = nil, x: Int32? = nil, y: Int32? = nil
    ) -> OutputConfigurationRequest {
        OutputConfigurationRequest(
            outputID: id, enabled: enabled, scale: scale, positionX: x, positionY: y)
    }

    @Test func aConfiguredOutputStartsWithItsScaleAndPosition() {
        let topology = Topology()
        topology.backend.connect(dp1)
        #expect(
            topology.owner.adoptConfiguration([
                OutputConfig(name: "DP-1", scale: 2, position: OutputPosition(x: 100, y: 50))
            ]))
        let display = topology.display(1)
        #expect(display?.fractionalScale == 2)
        #expect(display?.logicalRect.x == 100)
        #expect(display?.logicalRect.y == 50)
        #expect(display?.logicalRect.width == 1280)
        #expect(topology.backend.attachment(of: 1)?.fractionalScale == 2)
        #expect(topology.state(1)?.name == "DP-1")
    }

    @Test func aScaleChangeAppliesWithoutAModeset() {
        let topology = Topology()
        topology.backend.connect(dp1)
        #expect(topology.owner.adoptConfiguration([]))
        #expect(topology.backend.modesets[1] == 1)

        #expect(topology.owner.apply([request(1, scale: 1.25)]))
        #expect(topology.backend.modesets[1] == 1)
        #expect(topology.display(1)?.fractionalScale == 1.25)
        #expect(topology.display(1)?.logicalRect.width == 2048)
        #expect(topology.backend.attachment(of: 1)?.fractionalScale == 1.25)
        #expect(topology.backend.attachment(of: 1)?.logicalWidth == 2048)
    }

    @Test func reloadingTheConfigurationClearsADisplayToolsChanges() {
        let topology = Topology()
        topology.backend.connect(dp1)
        #expect(
            topology.owner.adoptConfiguration([OutputConfig(name: "DP-1", scale: 2)]))
        #expect(topology.owner.apply([request(1, scale: 1.5, x: 300, y: 0)]))
        #expect(topology.display(1)?.fractionalScale == 1.5)
        #expect(topology.display(1)?.logicalRect.x == 300)

        #expect(
            topology.owner.adoptConfiguration([OutputConfig(name: "DP-1", scale: 2)]))
        #expect(topology.display(1)?.fractionalScale == 2)
        #expect(topology.display(1)?.logicalRect.x == 0)
        #expect(topology.backend.modesets[1] == 1)
    }

    @Test func aDisabledOutputStaysListedAndReturnsWhenEnabled() {
        let topology = Topology()
        topology.backend.connect(dp1)
        topology.backend.connect(hdmi)
        #expect(topology.owner.adoptConfiguration([]))
        #expect(topology.display(2)?.logicalRect.x == 2560)

        #expect(topology.owner.apply([request(2, enabled: false)]))
        #expect(topology.displayIDs == [1])
        #expect(topology.backend.appliedOutputIDs == [1])
        #expect(topology.state(2)?.enabled == false)
        #expect(topology.owner.states.map(\.id) == [1, 2])
        #expect(topology.policy.outputsWillRemove == [2])

        #expect(topology.owner.apply([request(2)]))
        #expect(topology.displayIDs == [1, 2])
        #expect(topology.state(2)?.enabled == true)
        // It returns home, not to wherever the desktop now ends.
        #expect(topology.display(2)?.logicalRect.x == 2560)
    }

    @Test func theLastEnabledOutputCannotBeDisabled() {
        let topology = Topology()
        topology.backend.connect(dp1)
        topology.backend.connect(hdmi)
        #expect(topology.owner.adoptConfiguration([]))
        #expect(
            topology.owner.rejection([request(1, enabled: false), request(2, enabled: false)])
                == .lastEnabledOutput)
        #expect(!topology.owner.apply([request(1, enabled: false), request(2, enabled: false)]))
        #expect(topology.displayIDs == [1, 2])

        #expect(topology.owner.apply([request(2, enabled: false)]))
        #expect(topology.owner.rejection([request(1, enabled: false)]) == .lastEnabledOutput)
        #expect(topology.owner.rejection([request(9)]) == .unknownHead)

        // A configuration that disables every output keeps one.
        #expect(
            topology.owner.adoptConfiguration([
                OutputConfig(name: "DP-1", enabled: false),
                OutputConfig(name: "HDMI-A-1", enabled: false),
            ]))
        #expect(topology.displayIDs.count == 1)
    }

    @Test func removingAnOutputMovesItsWindowsToAnotherOutput() {
        let topology = Topology()
        topology.backend.connect(dp1)
        topology.backend.connect(hdmi)
        #expect(topology.owner.adoptConfiguration([]))
        let window = topology.server.createWindow(source: .xdg)
        window.currentOutputID = 2
        window.preferredOutputID = 2

        topology.backend.disconnect(2)
        #expect(topology.owner.reconcile())
        #expect(topology.policy.outputsWillRemove == [2])
        #expect(window.currentOutputID == 1)
        #expect(topology.owner.states.map(\.id) == [1])
    }

    @Test func anOutputThatFailsToAttachIsListedDisabledWithItsReason() {
        let topology = Topology()
        topology.backend.connect(dp1)
        topology.backend.failingAttaches = [2]
        topology.backend.connect(hdmi)
        #expect(topology.owner.adoptConfiguration([]))
        #expect(topology.displayIDs == [1])
        #expect(topology.backend.appliedOutputIDs == [1])
        #expect(topology.state(2)?.enabled == false)
        #expect(topology.owner.attachFailure(of: 2) == .modeRejected)

        topology.backend.failingAttaches = []
        #expect(topology.owner.reconcile())
        #expect(topology.displayIDs == [1, 2])
        #expect(topology.owner.attachFailure(of: 2) == nil)
    }

    @Test func aReplugReturnsTheOutputHome() {
        let topology = Topology()
        topology.backend.connect(dp1)
        topology.backend.connect(hdmi)
        #expect(topology.owner.adoptConfiguration([]))
        topology.backend.disconnect(1)
        #expect(topology.owner.reconcile())
        // The remaining output keeps its place rather than sliding left.
        #expect(topology.display(2)?.logicalRect.x == 2560)
        topology.backend.connect(dp1)
        #expect(topology.owner.reconcile())
        #expect(topology.display(1)?.logicalRect.x == 0)
        #expect(topology.display(2)?.logicalRect.x == 2560)
    }

    /// A Display P3 panel whose EDID reports gamma 2.2 and HDR10.
    private static let studio = VirtualOutputBackend.Output(
        id: 3, name: "DP-2", make: "NUC", model: "Studio", serial: "S1",
        colorFacts: DisplayColorFacts(
            primaries: .displayP3, gamma: 2.2, supportsPQ: true, supportsBT2020: true,
            desiredMaxLuminance: 600, maxBitsPerComponent: 6...10,
            colorspaces: ["Default", "BT2020_RGB"], acceptsHDRMetadata: true),
        pixelWidth: 3840, pixelHeight: 2160)

    /// An sRGB ICC profile in a temporary file, which `body` names.
    private func withSRGBProfile(_ body: (String) throws -> Void) throws {
        let profile = unsafe cmsCreate_sRGBProfile()!
        defer { unsafe _ = cmsCloseProfile(profile) }
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("nucleus-output-\(UUID().uuidString).icc").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        try #require(unsafe cmsSaveProfileToFile(profile, path) != 0)
        try body(path)
    }

    @Test func anOutputsColorComesFromItsEDIDAndSurvivesAModeChangeAndAReplug() {
        let topology = Topology()
        topology.backend.connect(Self.studio)
        #expect(topology.owner.reconcile())
        let color = topology.state(3)?.color
        #expect(color?.source == .edid)
        #expect(color?.primaries == .displayP3)
        #expect(color?.transfer == .gamma(2.2))
        #expect(color?.luminance.maximum == 600)
        #expect(color?.maxBitsPerComponent == 10)
        #expect(color?.supportsHDR10 == true)

        var changed = Self.studio
        changed.pixelWidth = 2560
        changed.pixelHeight = 1440
        topology.backend.connect(changed)
        #expect(topology.owner.reconcile())
        #expect(topology.state(3)?.color == color)

        topology.backend.disconnect(3)
        #expect(topology.owner.reconcile())
        #expect(topology.state(3) == nil)
        topology.backend.connect(Self.studio)
        #expect(topology.owner.reconcile())
        #expect(topology.state(3)?.color == color)
    }

    @Test func aConfiguredProfileOverridesTheEDIDByTheDisplaysIdentity() throws {
        try withSRGBProfile { path in
            let topology = Topology()
            topology.backend.connect(Self.studio)
            // The configuration names the display, not the connector it is
            // plugged into.
            #expect(
                topology.owner.adoptConfiguration([
                    OutputConfig(name: "NUC Studio S1", colorProfile: path)
                ]))
            let color = topology.state(3)?.color
            #expect(color?.source == .iccProfile(path))
            #expect(color?.transfer == .sRGB)
            #expect(color?.primaries.red.x.distance(to: 0.64).magnitude ?? 1 < 1e-3)
            // What the EDID alone says about the link stays.
            #expect(color?.maxBitsPerComponent == 10)
            #expect(topology.owner.colorProfileFailure(of: 3) == nil)

            var moved = Self.studio
            moved.name = "HDMI-A-2"
            topology.backend.disconnect(3)
            #expect(topology.owner.reconcile())
            topology.backend.connect(moved)
            #expect(topology.owner.reconcile())
            #expect(topology.state(3)?.color == color)

            // Reloading without the profile returns the output to its EDID.
            #expect(topology.owner.adoptConfiguration([]))
            #expect(topology.state(3)?.color.source == .edid)
        }
    }

    @Test func aProfileThatFailsLeavesTheEDIDAndNamesWhy() {
        let topology = Topology()
        topology.backend.connect(Self.studio)
        let missing = "/nonexistent/nucleus-display.icc"
        #expect(
            topology.owner.adoptConfiguration([
                OutputConfig(name: "DP-2", colorProfile: missing)
            ]))
        #expect(topology.state(3)?.color.source == .edid)
        let failure = topology.owner.colorProfileFailure(of: 3)
        #expect(failure?.path == missing)
        #expect(failure?.reason.hasPrefix("cannot be opened") == true)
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
    func outputCursorPresented(outputID _: UInt64, presentationNs _: UInt64) {}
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

    @Test func aFrameReportsTheSurfacesItsPlanSamplesAndFlipsAtTheNextVblank() {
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

        // Each frame flips at the first vblank of its output's grid after its
        // commit; the grid starts at the backend's start.
        let vblank: UInt64 = 1_000_000_000 + 16_666_667
        topology.backend.advance(toNanoseconds: vblank - 1)
        #expect(sink.presented.isEmpty)
        topology.backend.advance(toNanoseconds: vblank)
        #expect(sink.presented.map(\.presentationNs) == [vblank, vblank])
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
