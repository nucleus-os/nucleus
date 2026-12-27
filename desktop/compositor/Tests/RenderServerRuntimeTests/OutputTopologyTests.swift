import NucleusGraphics
import Foundation
import CompositorColorProfile
import CompositorLcmsC
import CompositorRenderRuntime
import CompositorRendererLinux
import CompositorServer
import CompositorServerTypes
import CompositorWaylandRuntime
import CompositorWindowManager
import CompositorWindowScene
import FrameExecution
import NucleusConfig
import Layers
import RenderModel
import Testing

@testable import RenderServerRuntime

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
        backend = VirtualOutputBackend(server: server, startNs: 1_000_000_000)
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

    private var requests: UInt64 = 0

    /// Ask the backend for a frame of the store's scene on the binding
    /// `outputID` has, and return its reply.
    func render(_ outputID: UInt64, targetNs: UInt64 = 1_000_000_000) -> OutputFrameReply.Result? {
        guard let generation = owner.bindings[outputID], let publication = store.publishScene()
        else { return nil }
        requests += 1
        let id = FrameRequestID(serial: requests)
        backend.render(
            OutputFrameRequest(
                id: id, outputID: outputID, outputGeneration: generation, targetNs: targetNs,
                publication: publication, cursor: nil, colorAdjustment: OutputColorAdjustment(),
                scanout: nil))
        let reply = backend.replies[outputID]
        #expect(reply?.request == id)
        return reply?.result
    }
}

private let wide = VirtualOutputBackend.Output(id: 1, pixelWidth: 2560, pixelHeight: 1440)
private let side = VirtualOutputBackend.Output(id: 2, pixelWidth: 1920, pixelHeight: 1080)

@MainActor
@Suite struct OutputTopologyTests {
    @Test func hotplugAddsAnOutputBesideTheFirstAndRemovalWithdrawsIt() async {
        let topology = Topology()
        topology.backend.connect(wide)
        #expect(await topology.owner.reconcile())
        #expect(topology.displayIDs == [1])
        #expect(topology.server.outputAvailability == .available)

        topology.backend.connect(side)
        #expect(await topology.owner.reconcile())
        #expect(topology.displayIDs == [1, 2])
        #expect(topology.backend.appliedOutputIDs == [1, 2])
        // A new output joins to the right of the desktop.
        #expect(topology.display(2)?.logicalRect.x == 2560)
        #expect(topology.backend.attachment(of: 2)?.logicalX == 2560)

        topology.backend.disconnect(2)
        #expect(await topology.owner.reconcile())
        #expect(topology.displayIDs == [1])
        #expect(topology.backend.appliedOutputIDs == [1])

        topology.backend.disconnect(1)
        #expect(await topology.owner.reconcile())
        #expect(topology.displayIDs.isEmpty)
        #expect(topology.server.outputAvailability == .suspendedNoOutputs)
    }

    @Test func aModeChangeReattachesTheOutputWhereItWas() async {
        let topology = Topology()
        topology.backend.connect(wide)
        topology.backend.connect(side)
        #expect(await topology.owner.reconcile())

        var changed = side
        changed.pixelWidth = 1280
        changed.pixelHeight = 720
        topology.backend.connect(changed)
        #expect(await topology.owner.reconcile())
        #expect(topology.display(2)?.pixelSize.width == 1280)
        #expect(topology.display(2)?.logicalRect.width == 1280)
        #expect(topology.display(2)?.logicalRect.x == 2560)
        #expect(topology.backend.attachment(of: 2)?.logicalWidth == 1280)
    }

    @Test func anAddedOutputThatFailsToAttachLeavesNoDisplay() async {
        let topology = Topology()
        topology.backend.connect(wide)
        #expect(await topology.owner.reconcile())
        topology.backend.failingAttaches = [2]
        topology.backend.connect(side)
        #expect(await topology.owner.reconcile())
        #expect(topology.displayIDs == [1])
        #expect(topology.backend.appliedOutputIDs == [1])
    }

    @Test func aChangedOutputThatFailsToAttachIsWithdrawn() async {
        let topology = Topology()
        topology.backend.connect(wide)
        topology.backend.connect(side)
        #expect(await topology.owner.reconcile())
        topology.backend.failingAttaches = [2]
        var changed = side
        changed.refreshMhz = 144_000
        topology.backend.connect(changed)
        #expect(await topology.owner.reconcile())
        #expect(topology.displayIDs == [1])
        #expect(topology.backend.appliedOutputIDs == [1])
    }

    @Test func aFailedRetirementKeepsTheAppliedTopology() async {
        let topology = Topology()
        topology.backend.connect(wide)
        topology.backend.connect(side)
        #expect(await topology.owner.reconcile())
        topology.backend.disconnect(2)
        topology.backend.nextRetirement = .failed
        #expect(await !topology.owner.reconcile())
        #expect(topology.displayIDs == [1, 2])
        #expect(topology.backend.appliedOutputIDs == [1, 2])
    }

    @Test func aDrainingRetirementCompletesOnTheRetry() async {
        let topology = Topology()
        topology.backend.connect(wide)
        topology.backend.connect(side)
        #expect(await topology.owner.reconcile())
        topology.backend.disconnect(2)
        topology.backend.nextRetirement = .draining
        let unplug = Task.immediate { await topology.owner.reconcile() }
        #expect(topology.displayIDs == [1, 2])
        #expect(topology.owner.changing == [2])
        topology.owner.retryDraining()
        #expect(await unplug.value)
        #expect(topology.displayIDs == [1])
        #expect(topology.owner.changing.isEmpty)
    }
}

/// A change waits for the renderer, and the desktop runs meanwhile: what it
/// asks for then waits its turn, and what it stops leaves nothing behind.
@MainActor
@Suite struct OutputChangeOrderTests {
    @Test func theOtherOutputsRunWhileOneAttaches() async {
        let topology = Topology()
        topology.backend.connect(wide)
        #expect(await topology.owner.reconcile())
        topology.backend.holdsChanges = true
        topology.backend.connect(side)
        let hotplug = Task.immediate { await topology.owner.reconcile() }
        #expect(topology.backend.isHoldingChange)
        #expect(topology.displayIDs == [1])
        #expect(topology.owner.changing == [2])
        guard case .submitted = topology.render(1) else {
            Issue.record("the shown output took no frame")
            return
        }

        topology.backend.answerChange()
        #expect(await hotplug.value)
        #expect(topology.displayIDs == [1, 2])
        #expect(topology.owner.changing.isEmpty)
    }

    @Test func hotplugsDuringAChangeAttachEachOutputOnce() async {
        let topology = Topology()
        topology.backend.holdsChanges = true
        topology.backend.connect(wide)
        var hotplugs = [Task.immediate { await topology.owner.reconcile() }]
        topology.backend.connect(side)
        hotplugs.append(Task.immediate { await topology.owner.reconcile() })
        topology.backend.connect(.init(id: 3, pixelWidth: 800, pixelHeight: 600))
        hotplugs.append(Task.immediate { await topology.owner.reconcile() })
        #expect(topology.displayIDs.isEmpty)

        topology.backend.holdsChanges = false
        topology.backend.answerChange()
        for hotplug in hotplugs { #expect(await hotplug.value) }
        #expect(topology.displayIDs == [1, 2, 3])
        #expect(topology.backend.modesets == [1: 1, 2: 1, 3: 1])
    }

    @Test func aDisplayToolsEditAppliesToWhatTheChangeBeforeItLeft() async {
        let topology = Topology()
        topology.backend.connect(dp1)
        #expect(await topology.owner.reconcile())
        topology.backend.holdsChanges = true
        topology.backend.connect(hdmi)
        let hotplug = Task.immediate { await topology.owner.reconcile() }
        let edit = Task.immediate {
            await topology.owner.apply([
                OutputConfigurationRequest(outputID: 2, enabled: true, scale: 1.25)
            ])
        }
        #expect(topology.state(2) == nil)

        topology.backend.holdsChanges = false
        topology.backend.answerChange()
        #expect(await hotplug.value)
        #expect(await edit.value == .succeeded)
        #expect(topology.display(2)?.fractionalScale == 1.25)
        #expect(topology.backend.modesets == [1: 1, 2: 1])
    }

    @Test func aReloadedConfigurationOutlivesTheEditBeingApplied() async {
        let topology = Topology()
        topology.backend.connect(dp1)
        #expect(await topology.owner.adoptConfiguration([]))
        topology.backend.holdsChanges = true
        let edit = Task.immediate {
            await topology.owner.apply([
                OutputConfigurationRequest(outputID: 1, enabled: true, scale: 1.5)
            ])
        }
        let reload = Task.immediate {
            await topology.owner.adoptConfiguration([OutputConfig(name: "DP-1", scale: 2)])
        }
        topology.backend.answerChange()
        #expect(await edit.value == .succeeded)
        #expect(await reload.value)
        #expect(topology.display(1)?.fractionalScale == 2)
        #expect(await topology.owner.reconcile())
        #expect(topology.display(1)?.fractionalScale == 2)
    }

    /// A paused session's display takes no change, and the desktop keeps its
    /// outputs across the pause.
    @Test func aPauseStopsAnAttachAndTheNextReconcileMakesItAgain() async {
        let topology = Topology()
        topology.backend.connect(wide)
        topology.backend.connect(side)
        #expect(await topology.owner.reconcile())
        topology.backend.holdsChanges = true
        var faster = side
        faster.refreshMhz = 144_000
        topology.backend.connect(faster)
        let change = Task.immediate { await topology.owner.reconcile() }
        let waiting = Task.immediate { await topology.owner.reconcile() }

        topology.owner.cancelChanges()
        topology.backend.failingAttaches = [2]
        topology.backend.holdsChanges = false
        topology.backend.answerChange()
        #expect(await !change.value)
        #expect(await !waiting.value)
        #expect(topology.displayIDs == [1, 2])
        #expect(topology.owner.attachFailure(of: 2) == nil)
        #expect(topology.policy.outputsWillRemove.isEmpty)
        #expect(topology.owner.changing.isEmpty)

        topology.backend.failingAttaches = []
        #expect(await topology.owner.reconcile())
        #expect(topology.backend.attachment(of: 2)?.mode == .listed(faster.preferredMode))
        #expect(topology.backend.modesets == [1: 1, 2: 2])
    }

    /// The display answers a retirement after the pause that stopped it. The
    /// output leaves the desktop with the next reconcile.
    @Test func aPauseStopsARetirementAndTheNextReconcileFinishesIt() async {
        let topology = Topology()
        topology.backend.connect(wide)
        topology.backend.connect(side)
        #expect(await topology.owner.reconcile())
        topology.backend.disconnect(2)
        topology.backend.holdsRetirements = true
        let unplug = Task.immediate { await topology.owner.reconcile() }
        #expect(topology.backend.isHoldingChange)
        #expect(topology.owner.changing == [2])

        topology.owner.cancelChanges()
        topology.backend.holdsRetirements = false
        topology.backend.answerChange()
        #expect(await !unplug.value)
        #expect(topology.displayIDs == [1, 2])
        #expect(topology.policy.outputsWillRemove.isEmpty)
        #expect(topology.owner.changing.isEmpty)

        #expect(await topology.owner.reconcile())
        #expect(topology.displayIDs == [1])
        #expect(topology.policy.outputsWillRemove == [2])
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
    func cursorDisplaysChanged() {}
    func acceptedShellAction(action _: UInt8, configurationIndex _: UInt32, value _: UInt32) {}
    func showWindowMenu(windowID _: UInt64, x _: Double, y _: Double, capabilities _: UInt32) {}
}

private let dp1 = VirtualOutputBackend.Output(
    id: 1, name: "DP-1", pixelWidth: 2560, pixelHeight: 1440)
private let hdmi = VirtualOutputBackend.Output(
    id: 2, name: "HDMI-A-1", pixelWidth: 1920, pixelHeight: 1080)
/// A laptop's built-in panel.
private let panel = VirtualOutputBackend.Output(
    id: 3, name: "eDP-1", pixelWidth: 1920, pixelHeight: 1200)

/// One value per output: configuration, display tools, and hotplug all
/// change an output through its `OutputState`, and everything that shows it
/// follows that state.
@MainActor
@Suite struct OutputStateOwnershipTests {
    @Test func aPendingDisplayEditPublishesOnlyAfterDrainAndOnlyOnce() async {
        let topology = Topology()
        topology.backend.connect(dp1)
        topology.backend.connect(hdmi)
        #expect(await topology.owner.reconcile())
        let edit = [request(1, scale: 1.5, x: 200, y: 0), request(2, enabled: false)]
        let before = topology.owner.states
        let sink = RecordingSink()
        topology.backend.presentationSink = sink
        _ = topology.render(2)
        #expect(sink.submitted.map(\.outputID) == [2])
        let change = Task.immediate { await topology.owner.apply(edit) }
        // The outputs' events can come without the flip the edit waits for.
        topology.owner.retryDraining()
        await Task.yield()
        #expect(topology.owner.states == before)
        #expect(topology.owner.changing == [2])
        #expect(topology.backend.appliedOutputIDs == [1, 2])
        #expect(topology.policy.outputsWillRemove.isEmpty)
        topology.backend.advance(toNanoseconds: 1_100_000_000)
        #expect(sink.presented.map(\.outputID) == [2])
        topology.owner.retryDraining()
        topology.owner.retryDraining()
        #expect(await change.value == .succeeded)
        #expect(topology.policy.outputsWillRemove == [2])
        #expect(topology.display(1)?.fractionalScale == 1.5)
        #expect(topology.display(1)?.logicalRect.x == 200)
    }

    @Test func rejectedOrCancelledEditsCannotReturnOnTheNextHardwareEvent() async {
        @MainActor final class Client { var live = true }
        for cause in ["retirement", "testThenReject", "disconnect", "supersede", "unplug"] {
            let topology = Topology()
            topology.backend.connect(dp1)
            topology.backend.connect(hdmi)
            #expect(await topology.owner.reconcile())
            let edit = [request(1, scale: 1.75), request(2, enabled: false)]
            let client = Client()
            if cause == "testThenReject" {
                #expect(await topology.owner.apply(edit, testing: true) == .succeeded)
                #expect(topology.displayIDs == [1, 2])
                topology.backend.rejectNextConfiguration = true
            } else {
                topology.backend.nextRetirement = .draining
            }
            let change = Task.immediate {
                await topology.owner.apply(edit, isLive: { client.live })
            }
            switch cause {
            case "retirement": topology.backend.nextRetirement = .failed
            case "disconnect": client.live = false
            case "supersede":
                #expect(await topology.owner.apply([request(1, scale: 1.25)]) == .succeeded)
            case "unplug": topology.backend.disconnect(2)
            default: break
            }
            topology.owner.retryDraining()
            #expect(
                await change.value
                    == (cause == "retirement" || cause == "testThenReject" ? .failed : .cancelled))
            #expect(await topology.owner.reconcile())
            #expect(topology.displayIDs == (cause == "unplug" ? [1] : [1, 2]))
            #expect(topology.display(1)?.fractionalScale == (cause == "supersede" ? 1.25 : 1))
            #expect(topology.backend.appliedOutputIDs == Set(topology.displayIDs))
            #expect(topology.owner.changing.isEmpty)
        }
    }

    @Test func failingTheSecondAllocationPreservesBothOriginalHeads() async {
        let topology = Topology()
        topology.backend.connect(dp1)
        topology.backend.connect(hdmi)
        #expect(await topology.owner.reconcile())
        let before = topology.owner.states
        let modesets = topology.backend.modesets
        let edit = [UInt64(1), 2].map {
            OutputConfigurationRequest(
                outputID: $0, enabled: true,
                mode: OutputMode(width: 1024, height: 768, refresh: 60, custom: true))
        }
        topology.backend.failingAttaches = [2]
        #expect(await topology.owner.apply(edit, testing: true) == .failed)
        #expect(await topology.owner.apply(edit) == .failed)
        topology.backend.failingAttaches = []
        #expect(await topology.owner.reconcile())
        #expect(topology.owner.states == before)
        #expect(topology.backend.modesets == modesets)
        #expect(topology.policy.outputsWillRemove.isEmpty)
    }

    private func request(
        _ id: UInt64, enabled: Bool = true, scale: Double? = nil, x: Int32? = nil, y: Int32? = nil
    ) -> OutputConfigurationRequest {
        OutputConfigurationRequest(
            outputID: id, enabled: enabled, scale: scale, positionX: x, positionY: y)
    }

    @Test func aConfiguredOutputStartsWithItsScaleAndPosition() async {
        let topology = Topology()
        topology.backend.connect(dp1)
        #expect(
            await topology.owner.adoptConfiguration([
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

    @Test func aScaleChangeAppliesWithoutAModeset() async {
        let topology = Topology()
        topology.backend.connect(dp1)
        #expect(await topology.owner.adoptConfiguration([]))
        #expect(topology.backend.modesets[1] == 1)

        #expect(await topology.owner.apply([request(1, scale: 1.25)]) == .succeeded)
        #expect(topology.backend.modesets[1] == 1)
        #expect(topology.display(1)?.fractionalScale == 1.25)
        #expect(topology.display(1)?.logicalRect.width == 2048)
        #expect(topology.backend.attachment(of: 1)?.fractionalScale == 1.25)
        #expect(topology.backend.attachment(of: 1)?.logicalWidth == 2048)
    }

    @Test func reloadingTheConfigurationClearsADisplayToolsChanges() async {
        let topology = Topology()
        topology.backend.connect(dp1)
        #expect(
            await topology.owner.adoptConfiguration([OutputConfig(name: "DP-1", scale: 2)]))
        #expect(await topology.owner.apply([request(1, scale: 1.5, x: 300, y: 0)]) == .succeeded)
        #expect(topology.display(1)?.fractionalScale == 1.5)
        #expect(topology.display(1)?.logicalRect.x == 300)

        #expect(
            await topology.owner.adoptConfiguration([OutputConfig(name: "DP-1", scale: 2)]))
        #expect(topology.display(1)?.fractionalScale == 2)
        #expect(topology.display(1)?.logicalRect.x == 0)
        #expect(topology.backend.modesets[1] == 1)
    }

    @Test func aDisabledOutputStaysListedAndReturnsWhenEnabled() async {
        let topology = Topology()
        topology.backend.connect(dp1)
        topology.backend.connect(hdmi)
        #expect(await topology.owner.adoptConfiguration([]))
        #expect(topology.display(2)?.logicalRect.x == 2560)

        #expect(await topology.owner.apply([request(2, enabled: false)]) == .succeeded)
        #expect(topology.displayIDs == [1])
        #expect(topology.backend.appliedOutputIDs == [1])
        #expect(topology.state(2)?.enabled == false)
        #expect(topology.owner.states.map(\.id) == [1, 2])
        #expect(topology.policy.outputsWillRemove == [2])

        #expect(await topology.owner.apply([request(2)]) == .succeeded)
        #expect(topology.displayIDs == [1, 2])
        #expect(topology.state(2)?.enabled == true)
        // It returns home, not to wherever the desktop now ends.
        #expect(topology.display(2)?.logicalRect.x == 2560)
    }

    @Test func theLastEnabledOutputCannotBeDisabled() async {
        let topology = Topology()
        topology.backend.connect(dp1)
        topology.backend.connect(hdmi)
        #expect(await topology.owner.adoptConfiguration([]))
        #expect(
            topology.owner.rejection([request(1, enabled: false), request(2, enabled: false)])
                == .lastEnabledOutput)
        #expect(
            await topology.owner.apply([request(1, enabled: false), request(2, enabled: false)])
                == .failed)
        #expect(topology.displayIDs == [1, 2])

        #expect(await topology.owner.apply([request(2, enabled: false)]) == .succeeded)
        #expect(topology.owner.rejection([request(1, enabled: false)]) == .lastEnabledOutput)
        #expect(topology.owner.rejection([request(9)]) == .unknownHead)

        // A configuration that disables every output keeps one.
        #expect(
            await topology.owner.adoptConfiguration([
                OutputConfig(name: "DP-1", enabled: false),
                OutputConfig(name: "HDMI-A-1", enabled: false),
            ]))
        #expect(topology.displayIDs.count == 1)
    }

    @Test func removingAnOutputMovesItsWindowsToAnotherOutput() async {
        let topology = Topology()
        topology.backend.connect(dp1)
        topology.backend.connect(hdmi)
        #expect(await topology.owner.adoptConfiguration([]))
        let window = topology.server.createWindow(source: .xdg)
        window.currentOutputID = 2
        window.preferredOutputID = 2

        topology.backend.disconnect(2)
        #expect(await topology.owner.reconcile())
        #expect(topology.policy.outputsWillRemove == [2])
        #expect(window.currentOutputID == 1)
        #expect(topology.owner.states.map(\.id) == [1])
    }

    /// Closing the lid while another display shows turns the internal panel
    /// off and moves its windows, and a display tool cannot turn it back on
    /// under the lid. Opening the lid restores it where it was.
    @Test func aClosedLidTurnsThePanelOffWhileAnotherDisplayShows() async {
        let topology = Topology()
        topology.backend.connect(panel)
        topology.backend.connect(hdmi)
        #expect(await topology.owner.adoptConfiguration([]))
        let homes = [2, 3].map { topology.display($0)?.logicalRect.x }
        let window = topology.server.createWindow(source: .xdg)
        window.currentOutputID = 3
        window.preferredOutputID = 3

        topology.owner.lidClosed = true
        #expect(await topology.owner.reconcile())
        #expect(topology.displayIDs == [2])
        #expect(topology.backend.appliedOutputIDs == [2])
        #expect(topology.state(3)?.enabled == false)
        #expect(topology.owner.states.map(\.id) == [2, 3])
        #expect(topology.policy.outputsWillRemove == [3])
        #expect(window.currentOutputID == 2)
        #expect(topology.owner.rejection([request(3)]) == .lidClosed)
        #expect(await topology.owner.apply([request(3)]) == .failed)
        #expect(topology.displayIDs == [2])

        topology.owner.lidClosed = false
        #expect(await topology.owner.reconcile())
        #expect(topology.displayIDs == [2, 3])
        #expect(topology.state(3)?.enabled == true)
        #expect([2, 3].map { topology.display($0)?.logicalRect.x } == homes)
    }

    /// With no other display, the lid is logind's: the panel stays on under
    /// a closed lid, turns off once a display connects and turns on again
    /// once that display leaves.
    @Test func aClosedLidLeavesThePanelOnWithNoOtherDisplay() async {
        let topology = Topology()
        topology.backend.connect(panel)
        topology.owner.lidClosed = true
        #expect(await topology.owner.adoptConfiguration([]))
        #expect(topology.displayIDs == [3])

        topology.backend.connect(hdmi)
        #expect(await topology.owner.reconcile())
        #expect(topology.displayIDs == [2])
        #expect(topology.state(3)?.enabled == false)

        // A display tool may turn the other display off, which brings the
        // panel back rather than leaving nothing on.
        #expect(topology.owner.rejection([request(2, enabled: false), request(3)]) == nil)

        topology.backend.disconnect(2)
        #expect(await topology.owner.reconcile())
        #expect(topology.displayIDs == [3])
        #expect(topology.state(3)?.enabled == true)
    }

    @Test func anOutputThatFailsToAttachIsListedDisabledWithItsReason() async {
        let topology = Topology()
        topology.backend.connect(dp1)
        topology.backend.failingAttaches = [2]
        topology.backend.connect(hdmi)
        #expect(await topology.owner.adoptConfiguration([]))
        #expect(topology.displayIDs == [1])
        #expect(topology.backend.appliedOutputIDs == [1])
        #expect(topology.state(2)?.enabled == false)
        #expect(topology.owner.attachFailure(of: 2) == .modeRejected)

        topology.backend.failingAttaches = []
        #expect(await topology.owner.reconcile())
        #expect(topology.displayIDs == [1, 2])
        #expect(topology.owner.attachFailure(of: 2) == nil)
    }

    @Test func aReplugReturnsTheOutputHome() async {
        let topology = Topology()
        topology.backend.connect(dp1)
        topology.backend.connect(hdmi)
        #expect(await topology.owner.adoptConfiguration([]))
        topology.backend.disconnect(1)
        #expect(await topology.owner.reconcile())
        // The remaining output keeps its place rather than sliding left.
        #expect(topology.display(2)?.logicalRect.x == 2560)
        topology.backend.connect(dp1)
        #expect(await topology.owner.reconcile())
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
    private func withSRGBProfile(_ body: (String) async throws -> Void) async throws {
        let profile = unsafe cmsCreate_sRGBProfile()!
        defer { unsafe _ = cmsCloseProfile(profile) }
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("nucleus-output-\(UUID().uuidString).icc").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        try #require(unsafe cmsSaveProfileToFile(profile, path) != 0)
        try await body(path)
    }

    @Test func anOutputsColorComesFromItsEDIDAndSurvivesAModeChangeAndAReplug() async {
        let topology = Topology()
        topology.backend.connect(Self.studio)
        #expect(await topology.owner.reconcile())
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
        #expect(await topology.owner.reconcile())
        #expect(topology.state(3)?.color == color)

        topology.backend.disconnect(3)
        #expect(await topology.owner.reconcile())
        #expect(topology.state(3) == nil)
        topology.backend.connect(Self.studio)
        #expect(await topology.owner.reconcile())
        #expect(topology.state(3)?.color == color)
    }

    @Test func aConfiguredProfileOverridesTheEDIDByTheDisplaysIdentity() async throws {
        try await withSRGBProfile { path in
            let topology = Topology()
            topology.backend.connect(Self.studio)
            // The configuration names the display, not the connector it is
            // plugged into.
            #expect(
                await topology.owner.adoptConfiguration([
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
            #expect(await topology.owner.reconcile())
            topology.backend.connect(moved)
            #expect(await topology.owner.reconcile())
            #expect(topology.state(3)?.color == color)

            // Reloading without the profile returns the output to its EDID.
            #expect(await topology.owner.adoptConfiguration([]))
            #expect(topology.state(3)?.color.source == .edid)
        }
    }

    /// The configuration runs an HDR10 display in HDR10 with a modeset, at
    /// the SDR white it names, and back to SDR with another; changing SDR
    /// white alone needs none.
    @Test func hdr10TurnsOnAndOffWithAModeset() async {
        let topology = Topology()
        topology.backend.connect(Self.studio)
        #expect(await topology.owner.reconcile())
        #expect(topology.backend.modesets[3] == 1)
        #expect(topology.state(3)?.color.hdr == nil)

        #expect(await topology.owner.adoptConfiguration([OutputConfig(name: "DP-2", hdr: true)]))
        let hdr = topology.state(3)?.color
        #expect(hdr?.transfer == .perceptualQuantizer && hdr?.primaries == .bt2020)
        #expect(hdr?.luminance.referenceWhite == OutputConfig.defaultSDRWhite)
        #expect(hdr?.hdr?.masteringPrimaries == .displayP3)
        #expect(hdr?.hdr?.maximumLuminance == 600)
        #expect(topology.backend.modesets[3] == 2)
        #expect(topology.owner.hdrFailure(of: 3) == nil)

        #expect(
            await topology.owner.adoptConfiguration([
                OutputConfig(name: "DP-2", hdr: true, sdrWhite: 300)
            ]))
        #expect(topology.state(3)?.color.luminance.referenceWhite == 300)
        #expect(topology.backend.modesets[3] == 2)

        #expect(await topology.owner.adoptConfiguration([]))
        #expect(topology.state(3)?.color.hdr == nil)
        #expect(topology.backend.modesets[3] == 3)
    }

    /// HDR10 on a display or connector that cannot run it leaves the output
    /// in SDR and names why.
    @Test func hdr10AnOutputCannotRunStaysSDRAndNamesWhy() async {
        let topology = Topology()
        topology.backend.connect(Self.studio)
        var plain = Self.studio
        plain.id = 4
        plain.name = "DP-3"
        plain.serial = "S2"
        plain.colorFacts = DisplayColorFacts(primaries: .displayP3, gamma: 2.2)
        topology.backend.connect(plain)
        topology.backend.refusingHDR = [3]
        #expect(
            await topology.owner.adoptConfiguration([
                OutputConfig(name: "DP-2", hdr: true), OutputConfig(name: "DP-3", hdr: true),
            ]))
        #expect(topology.state(3)?.enabled == true && topology.state(3)?.color.hdr == nil)
        #expect(topology.owner.hdrFailure(of: 3)?.contains("HDR_OUTPUT_METADATA") == true)
        #expect(topology.state(4)?.color.hdr == nil)
        #expect(topology.owner.hdrFailure(of: 4)?.contains("does not support HDR10") == true)
    }

    @Test func aProfileThatFailsLeavesTheEDIDAndNamesWhy() async {
        let topology = Topology()
        topology.backend.connect(Self.studio)
        let missing = "/nonexistent/nucleus-display.icc"
        #expect(
            await topology.owner.adoptConfiguration([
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

    func outputReplied(_ reply: OutputFrameReply) {
        if case .submitted(let submission) = reply.result { submitted.append(submission) }
    }
    func outputReady(outputID _: UInt64, request _: FrameRequestID) {}
    func outputCompleted(_ completion: OutputPresentation) {}
    func outputPresented(_ presentation: OutputPresentation) {
        presented.append(presentation)
    }
    func outputPresentationDiscarded(
        outputID _: UInt64, outputGeneration _: UInt64, submissionID: UInt64
    ) {
        discarded.append(submissionID)
    }
    func outputCursorPresented(_: OutputCursorPresentation) {}
    func outputPhase(outputID _: UInt64, timestampNs _: UInt64, imageErrorNs _: UInt64?) {}
    func outputCursorRefused(outputID _: UInt64) {}
}

@MainActor
@Suite struct VirtualOutputPresentationTests {
    /// A scene with a client surface at `x` in the compositor's root.
    private func scene(surface: UInt32, x: Float) -> RenderModel.Transaction {
        var window = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: x, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 200, h: 200))
        window.initialContent = .external(ClientSurfaceID(raw: surface))
        var transaction = RenderModel.Transaction(contextId: compositorContextId)
        transaction.created = [window]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        return transaction
    }

    @Test func aFrameReportsTheSurfacesItsPlanSamplesAndFlipsAtTheNextVblank() async {
        let topology = Topology()
        let sink = RecordingSink()
        topology.backend.presentationSink = sink
        topology.backend.connect(wide)
        topology.backend.connect(side)
        #expect(await topology.owner.reconcile())
        // The surface sits on the first output, wholly left of the second.
        guard case .success = topology.store.ingest(scene(surface: 7, x: 100)) else {
            Issue.record("scene setup was rejected")
            return
        }

        _ = topology.render(1)
        _ = topology.render(2)
        #expect(sink.submitted.map(\.outputID) == [1, 2])
        let byOutput = Dictionary(
            uniqueKeysWithValues: sink.submitted.map { ($0.outputID, $0) })
        #expect(byOutput[1]?.contributions.map(\.clientSurfaceID) == [7])
        #expect(byOutput[2]?.contributions == [])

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
        #expect(topology.render(1, targetNs: 1_016_000_000) == .unchanged)
    }

    @Test func aRequestForAReplacedBindingMakesNoFrame() async throws {
        let topology = Topology()
        topology.backend.connect(wide)
        #expect(await topology.owner.reconcile())
        let replaced = try #require(topology.owner.bindings[1])
        topology.backend.disconnect(1)
        #expect(await topology.owner.reconcile())
        topology.backend.connect(wide)
        #expect(await topology.owner.reconcile())
        #expect(topology.owner.bindings[1] != replaced)
        let publication = try #require(topology.store.publishScene())
        topology.backend.render(
            OutputFrameRequest(
                id: FrameRequestID(serial: 1), outputID: 1, outputGeneration: replaced,
                targetNs: 1_000_000_000, publication: publication, cursor: nil,
                colorAdjustment: OutputColorAdjustment(), scanout: nil))
        #expect(topology.backend.replies[1]?.result == .failed(.unavailable))
        #expect(topology.backend.submittedFrames == 0)
    }

    @Test func aFrameStillInFlightIsDiscardedWhenItsOutputRetires() async {
        let topology = Topology()
        let sink = RecordingSink()
        topology.backend.presentationSink = sink
        topology.backend.connect(wide)
        #expect(await topology.owner.reconcile())
        guard case .success = topology.store.ingest(scene(surface: 7, x: 100)) else {
            Issue.record("scene setup was rejected")
            return
        }
        _ = topology.render(1)
        #expect(sink.submitted.count == 1)
        topology.backend.disconnect(1)
        #expect(await topology.owner.reconcile())
        #expect(sink.discarded == sink.submitted.map(\.submissionID))
        topology.backend.advance(toNanoseconds: 2_000_000_000)
        #expect(sink.presented.isEmpty)
    }
}

/// Which timing an output runs: the configuration and display tools name a
/// listed one or ask for a generated one, and a changed timing is a modeset.
@MainActor
@Suite struct OutputModeSelectionTests {
    /// A display listing its preferred 1440p at 60 Hz, 144 Hz at that size,
    /// and 1080p.
    private let monitor = VirtualOutputBackend.Output(
        id: 1, name: "DP-1", pixelWidth: 2560, pixelHeight: 1440, refreshMhz: 59_951,
        otherModes: [
            ConnectorMode(pixelWidth: 2560, pixelHeight: 1440, refreshMhz: 143_998),
            ConnectorMode(pixelWidth: 1920, pixelHeight: 1080, refreshMhz: 60_000),
        ])

    @Test func aConfiguredModeRunsAtTheListedRefreshNearestIt() async {
        let topology = Topology()
        topology.backend.connect(monitor)
        #expect(
            await topology.owner.adoptConfiguration([
                OutputConfig(
                    name: "DP-1", mode: OutputMode(width: 2560, height: 1440, refresh: 144))
            ]))
        #expect(topology.state(1)?.mode.refreshMhz == 143_998)
        #expect(topology.state(1)?.customMode == false)
        #expect(
            topology.backend.attachment(of: 1)?.mode
                == .listed(ConnectorMode(pixelWidth: 2560, pixelHeight: 1440, refreshMhz: 143_998)))
        #expect(topology.owner.modeFailure(of: 1) == nil)
    }

    @Test func aSizeWithoutARefreshRunsAtItsFastestListedRate() async {
        let topology = Topology()
        topology.backend.connect(monitor)
        #expect(
            await topology.owner.adoptConfiguration([
                OutputConfig(name: "DP-1", mode: OutputMode(width: 2560, height: 1440))
            ]))
        #expect(topology.state(1)?.mode.refreshMhz == 143_998)
    }

    @Test func aModeChangeIsAModesetAndTheLayoutTakesTheNewSize() async {
        let topology = Topology()
        topology.backend.connect(monitor)
        #expect(await topology.owner.adoptConfiguration([]))
        #expect(topology.backend.modesets[1] == 1)
        #expect(topology.state(1)?.mode.refreshMhz == 59_951)

        #expect(
            await topology.owner.adoptConfiguration([
                OutputConfig(name: "DP-1", mode: OutputMode(width: 1920, height: 1080))
            ]))
        #expect(topology.backend.modesets[1] == 2)
        #expect(topology.display(1)?.pixelSize.width == 1920)
        #expect(topology.display(1)?.logicalRect.width == 1920)
        #expect(topology.backend.attachment(of: 1)?.logicalWidth == 1920)

        // The same mode again changes nothing.
        #expect(
            await topology.owner.adoptConfiguration([
                OutputConfig(name: "DP-1", mode: OutputMode(width: 1920, height: 1080))
            ]))
        #expect(topology.backend.modesets[1] == 2)
    }

    @Test func aModeTheDisplayDoesNotListKeepsThePreferredOneAndSaysWhy() async {
        let topology = Topology()
        topology.backend.connect(monitor)
        #expect(
            await topology.owner.adoptConfiguration([
                OutputConfig(
                    name: "DP-1", mode: OutputMode(width: 2560, height: 1440, refresh: 120))
            ]))
        #expect(topology.state(1)?.mode.refreshMhz == 59_951)
        guard case .notListed(let mode, let listed)? = topology.owner.modeFailure(of: 1) else {
            Issue.record("no mode failure was reported")
            return
        }
        #expect(mode.refresh == 120)
        #expect(listed.count == 3)
    }

    @Test func aCustomModeRunsAGeneratedTimingAndPacesToIt() async {
        let topology = Topology()
        let sink = RecordingSink()
        topology.backend.presentationSink = sink
        topology.backend.connect(monitor)
        #expect(
            await topology.owner.adoptConfiguration([
                OutputConfig(
                    name: "DP-1",
                    mode: OutputMode(width: 1024, height: 768, refresh: 75, custom: true))
            ]))
        let state = topology.state(1)
        #expect(state?.customMode == true)
        #expect(state?.mode.pixelWidth == 1024)
        // CVT's 1024x768 at 75 Hz: an 82 MHz clock over 1360x805.
        #expect(state?.mode.refreshMhz == 74_900)
        guard case .custom(let timing)? = topology.backend.attachment(of: 1)?.mode else {
            Issue.record("the output is not driven at a custom timing")
            return
        }
        #expect(timing.clockKHz == 82_000)
        #expect(state?.refreshIntervalNs == 13_351_135)

        // Frames flip on the custom timing's vblanks.
        guard
            case .success = topology.store.ingest(
                {
                    var layer = LayerCreated(
                        nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
                        anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 10, h: 10))
                    layer.visualStyle = VisualStyle(backgroundColor: Color(1, 0, 0, 1))
                    var transaction = RenderModel.Transaction(
                        contextId: compositorContextId)
                    transaction.created = [layer]
                    transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
                    return transaction
                }())
        else {
            Issue.record("scene setup was rejected")
            return
        }
        _ = topology.render(1)
        #expect(sink.submitted.count == 1)
        topology.backend.advance(toNanoseconds: 1_100_000_000)
        #expect(sink.presented.map(\.presentationNs) == [1_000_000_000 + 13_351_135])
    }

    @Test func aDisplayToolSelectsAListedModeAndAKeptCustomModeIsNotSetAgain() async {
        let topology = Topology()
        topology.backend.connect(monitor)
        #expect(await topology.owner.adoptConfiguration([]))
        #expect(
            await topology.owner.apply([
                OutputConfigurationRequest(
                    outputID: 1, enabled: true,
                    mode: OutputMode(width: 1920, height: 1080, refresh: 60, custom: true))
            ]) == .succeeded)
        #expect(topology.state(1)?.mode.pixelWidth == 1920)
        #expect(topology.state(1)?.customMode == false)
        #expect(topology.backend.modesets[1] == 2)

        let custom = OutputMode(width: 1024, height: 768, refresh: 75, custom: true)
        #expect(
            await topology.owner.apply([
                OutputConfigurationRequest(outputID: 1, enabled: true, mode: custom)
            ]) == .succeeded)
        #expect(topology.backend.modesets[1] == 3)
        // A tool selects the custom mode it is shown, at the refresh the
        // timing achieves: the timing already running is kept.
        let shown = OutputMode(width: 1024, height: 768, refresh: 74.9, custom: true)
        #expect(
            await topology.owner.apply([
                OutputConfigurationRequest(outputID: 1, enabled: true, mode: shown)
            ]) == .succeeded)
        #expect(topology.backend.modesets[1] == 3)
        // A tool that only moves the output keeps its mode.
        #expect(
            await topology.owner.apply([
                OutputConfigurationRequest(outputID: 1, enabled: true, positionX: 100, positionY: 0)
            ]) == .succeeded)
        #expect(topology.backend.modesets[1] == 3)
        #expect(topology.state(1)?.mode.pixelWidth == 1024)
    }

    @Test func aModeNoTimingFitsRejectsTheWholeConfiguration() async {
        let topology = Topology()
        topology.backend.connect(monitor)
        #expect(await topology.owner.adoptConfiguration([]))
        let requests = [
            OutputConfigurationRequest(
                outputID: 1, enabled: true,
                mode: OutputMode(width: 70_000, height: 70_000, refresh: 60, custom: true))
        ]
        #expect(topology.owner.rejection(requests) == .modeUnavailable)
        #expect(await topology.owner.apply(requests) == .failed)
        #expect(topology.backend.modesets[1] == 1)
    }
}

@Suite struct CVTTimingTests {
    /// What `cvt` prints for each size and rate.
    @Test(
        arguments: [
            (1024, 768, 75.0, [82_000, 1024, 1088, 1192, 1360, 768, 771, 775, 805]),
            (1024, 768, 30.0, [30_000, 1024, 1056, 1152, 1280, 768, 771, 775, 784]),
            (1920, 1080, 60.0, [173_000, 1920, 2048, 2248, 2576, 1080, 1083, 1088, 1120]),
            (2560, 1440, 144.0, [808_750, 2560, 2792, 3072, 3584, 1440, 1443, 1448, 1568]),
            (800, 600, 50.0, [30_750, 800, 824, 896, 992, 600, 603, 607, 621]),
        ])
    func theTimingMatchesTheVESAFormula(
        width: Int, height: Int, refresh: Double, expected: [Int]
    ) throws {
        let timing = try #require(
            CVTTiming(width: UInt32(width), height: UInt32(height), refreshHz: refresh))
        #expect(
            [
                Int(timing.clockKHz), Int(timing.hdisplay), Int(timing.hsyncStart),
                Int(timing.hsyncEnd), Int(timing.htotal), Int(timing.vdisplay),
                Int(timing.vsyncStart), Int(timing.vsyncEnd), Int(timing.vtotal),
            ] == expected)
    }

    @Test func aWidthOffTheGranularityKeepsItsPixelsAndItsLinePeriod() throws {
        let timing = try #require(CVTTiming(width: 1366, height: 768, refreshHz: 60))
        let rounded = try #require(CVTTiming(width: 1360, height: 768, refreshHz: 60))
        #expect(timing.hdisplay == 1366)
        #expect(timing.htotal == rounded.htotal + 6)
        #expect(abs(Int(timing.refreshMhz) - Int(rounded.refreshMhz)) <= 50)
    }

    @Test func noTimingFitsSizesBeyondTheKernelsFields() {
        #expect(CVTTiming(width: 70_000, height: 70_000, refreshHz: 60) == nil)
        #expect(CVTTiming(width: 1024, height: 768, refreshHz: 0) == nil)
    }
}
