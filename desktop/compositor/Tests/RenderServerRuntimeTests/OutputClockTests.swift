import CompositorDisplayPlanning
import CompositorRenderRuntime
import CompositorRendererLinux
import CompositorServer
import CompositorServerTypes
import CompositorWaylandRuntime
import ControlProtocol
import RenderModel
@testable import RenderServerRuntime
import RenderServerTestSupport
import Testing

/// Each output's clock over the virtual backend: frames compose at the
/// output's repaint deadline and flip on its own vblank grid, and the cursor
/// moves on its plane straight from input.
@MainActor
private final class Clocks {
    static let start: UInt64 = 1_000_000_000
    let fixture: WaylandRouterTestFixture
    private var nextNode: UInt64 = 1_000_000

    init(_ outputs: [VirtualOutputBackend.Output]) throws {
        fixture = try #require(WaylandRouterTestFixture(outputs: outputs, startNs: Self.start))
        fixture.desktop.server.cursor.setImage(
            CursorImage(
                pixels: [1, 2, 3, 255], width: 1, height: 1, hotPixelX: 0,
                hotPixelY: 0, scale: 1))
        // The bring-up frame phases every output's grid.
        while fixture.presentFrame() {}
    }

    var backend: VirtualOutputBackend { fixture.backend }

    func display(_ id: UInt64) throws -> Display {
        try #require(fixture.desktop.server.layout.display(id: id))
    }

    /// Change the scene on every output and ask `outputID` for a frame, as a
    /// client commit does.
    func damage(_ outputID: UInt64) throws {
        let displays = fixture.desktop.server.layout.displays
        let right = displays.map { $0.logicalRect.maxX }.max() ?? 4
        var layer = LayerCreated(
            nodeId: nextNode, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: Float(right), h: 4))
        layer.initialContent = .external(ClientSurfaceID(raw: UInt32(nextNode)))
        var transaction = RenderModel.Transaction(contextId: compositorContextId)
        transaction.created = [layer]
        transaction.inserted = [LayerInserted(nodeId: nextNode, parentId: 0, index: 0)]
        nextNode += 1
        guard case .success = fixture.desktop.store.ingest(transaction) else {
            Issue.record("the scene change was rejected")
            return
        }
        try display(outputID).requestRedraw(.surfaceDamage)
    }

    /// Run frames until `outputID` flips, returning when it flipped.
    func flip(_ outputID: UInt64) throws -> UInt64 {
        let before = try display(outputID).clock.presentedSerial
        for _ in 0..<8 {
            fixture.presentFrame()
            if try display(outputID).clock.presentedSerial > before {
                return try #require(display(outputID).clock.lastCompleted?.presentationNs)
            }
        }
        let clock = try display(outputID).clock
        Issue.record(
            "output \(outputID) did not flip: armed=\(String(describing: clock.armed)) flight=\(String(describing: clock.flight)) demand=\(clock.demand.rawValue) now=\(backend.nowNs)"
        )
        return 0
    }

    /// Move the pointer to `x`, `y` through the input path.
    func movePointer(toX x: Double, y: Double) {
        let events = fixture.desktop.server.events
        var record = WireEventRecord(
            kind: .mouseMoved, timestampNs: backend.nowNs, x: x, y: y)
        record.data0 = (x - events.cursorX).bitPattern
        record.data1 = (y - events.cursorY).bitPattern
        record.data2 = record.data0
        record.data3 = record.data1
        fixture.desktop.wayland.dispatchInputEvent(record, pointerFrame: true)
    }
}

private let refresh60: UInt64 = 16_666_667
private let margin = RefreshTimeline.commitMarginNs

/// Whether `ns` lies on a grid of `period` starting at `phase`.
private func onGrid(_ ns: UInt64, period: UInt64, phase: UInt64) -> Bool {
    ns >= phase && (ns - phase) % period == 0
}

@MainActor
@Suite struct OutputClockTests {
    @Test func discardedAndStaleFlipsCannotChangeTheDisplayedPrimary() throws {
        let clocks = try Clocks([.init(id: 1, pixelWidth: 800, pixelHeight: 600)])
        let observations = clocks.fixture.desktop.observation
        observations.subscription = ControlWatch(framesPerSecond: 0)
        _ = observations.takeEvents()
        let initial = try #require(observations.path(for: 1))
        func submit(_ id: UInt64, direct: Bool, decision: ScanoutDecision? = nil) {
            let submission = OutputSubmission(
                id: .init(outputID: 1, outputGeneration: initial.generation, serial: id),
                acceptedNs: Clocks.start,
                contributions: direct
                    ? [.direct(clientSurfaceID: 7, content: nil, width: 800, height: 600)] : [],
                compiledPipelines: 0)
            observations.noteSubmitted(submission, decision: decision, hdr: false)
        }
        func show(_ id: UInt64) {
            observations.notePresented(
                OutputPresentation(
                    id: .init(outputID: 1, outputGeneration: initial.generation, serial: id),
                    presentationNs: Clocks.start + id, sequence: id,
                    refreshCount: nil, timeline: RefreshTimeline(refreshNs: refresh60),
                    hardwareFlip: true, readyNs: nil),
                timing: nil)
        }
        submit(10, direct: true)
        observations.noteDiscarded(
            .init(outputID: 1, outputGeneration: initial.generation, serial: 10))
        submit(11, direct: true)
        observations.noteDiscarded(
            .init(outputID: 1, outputGeneration: initial.generation + 1, serial: 11))
        show(10)
        #expect(observations.path(for: 1)?.displayed == initial.displayed)
        show(11)
        #expect(observations.path(for: 1)?.displayed?.direct == true)
        #expect(observations.takeEvents().filter { $0.kind == .outputPathChanged }.count == 1)
        submit(12, direct: false)
        show(12)
        submit(13, direct: true)
        show(13)
        let path = try #require(observations.path(for: 1))
        #expect(path.acceptedDirect == initial.acceptedDirect + 3)
        #expect(path.presentedDirect == initial.presentedDirect + 2)
        #expect(path.presented == initial.presented + 3)
        #expect(observations.takeEvents().allSatisfy { $0.kind != .outputPathChanged })

        var covered = ScanoutDecision()
        covered.overlayPlane = true
        submit(14, direct: true, decision: covered)
        #expect(observations.path(for: 1)?.displayed?.overlayPlane == false)
        show(14)
        let overlaid = try #require(observations.path(for: 1))
        #expect(overlaid.displayed?.direct == true && overlaid.displayed?.overlayPlane == true)
        #expect(overlaid.acceptedCovered == 1 && overlaid.presentedCovered == 1)
        #expect(overlaid.presentedDirect == path.presentedDirect + 1)
    }

    @Test func acceptedSceneDoesNotReplaceTheDisplayedPathBeforeFlip() throws {
        let clocks = try Clocks([.init(id: 1, pixelWidth: 800, pixelHeight: 600)])
        let desktop = clocks.fixture.desktop
        let observation = desktop.observation
        let before = try #require(observation.path(for: 1))
        try clocks.damage(1)
        clocks.backend.advance(toNanoseconds: try #require(desktop.nextTickNs()))
        desktop.renderDueOutputs()
        let pending = try #require(observation.path(for: 1))
        #expect(pending.accepted == before.accepted + 1)
        #expect(pending.presented == before.presented)
        #expect(pending.displayed == before.displayed)
        _ = try clocks.flip(1)
        let after = try #require(observation.path(for: 1))
        #expect(after.presented == before.presented + 1)
        #expect(after.accepted == pending.accepted)
        #expect(after.recent == ["virtual"])
    }

    /// The renderer makes the new mode's buffers while the desktop runs. The
    /// output asks for nothing meanwhile, and then for a frame still to come.
    @Test func anOutputBeingReplacedTakesNoFrameUntilItIs() async throws {
        let clocks = try Clocks([
            .init(id: 1, pixelWidth: 800, pixelHeight: 600),
            .init(id: 2, pixelWidth: 800, pixelHeight: 600),
        ])
        let outputs = clocks.fixture.desktop.outputs
        let replaced = try #require(outputs.bindings[2])
        let lastReply = clocks.backend.replies[2]
        clocks.backend.holdsChanges = true
        clocks.backend.connect(.init(id: 2, pixelWidth: 1024, pixelHeight: 768))
        let change = Task.immediate { await outputs.reconcile() }
        #expect(clocks.backend.isHoldingChange)
        try clocks.damage(2)
        try clocks.damage(1)
        #expect(clocks.fixture.desktop.nextTickNs(outputIDs: [2]) == nil)
        _ = try clocks.flip(1)
        clocks.backend.advance(toNanoseconds: clocks.backend.nowNs + 1_000_000_000)
        clocks.fixture.desktop.renderDueOutputs()
        #expect(clocks.backend.replies[2] == lastReply)

        clocks.backend.answerChange()
        #expect(await change.value)
        #expect(outputs.bindings[2] != replaced)
        let armed = try #require(clocks.display(2).clock.armed)
        #expect(armed.targetNs > clocks.backend.nowNs)
        _ = try clocks.flip(2)
    }

    @Test func callbackDemandAloneDoesNotSubmitAndDamageStillFlips() throws {
        let clocks = try Clocks([.init(id: 1, pixelWidth: 800, pixelHeight: 600)])
        let display = try clocks.display(1)
        let serial = display.clock.submittedSerial
        let desktop = clocks.fixture.desktop
        for _ in 0..<3 {
            display.requestRedraw(.frameCallback)
            let tick = try #require(desktop.nextTickNs())
            clocks.backend.advance(toNanoseconds: tick)
            desktop.renderDueOutputs()
            #expect(clocks.backend.replies[1]?.result == .unchanged)
            #expect(display.clock.submittedSerial == serial)
            #expect(desktop.nextTickNs() == nil)
        }
        try clocks.damage(1)
        _ = try clocks.flip(1)
        #expect(display.clock.submittedSerial == serial + 1)
    }

    @Test func aBlockedOutputKeepsTheLatestChangeWithoutPollingItsSibling() throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(id: 1, pixelWidth: 800, pixelHeight: 600),
            VirtualOutputBackend.Output(id: 2, pixelWidth: 800, pixelHeight: 600),
        ])
        let desktop = clocks.fixture.desktop
        let first = try clocks.display(1)
        let second = try clocks.display(2)
        try clocks.damage(1)
        clocks.backend.interruptNextFrame[2] = .blocked
        desktop.armFrames()
        let tick = try #require(first.clock.nextTickNs)
        #expect(second.clock.armed?.targetNs == first.clock.armed?.targetNs)
        clocks.backend.advance(toNanoseconds: tick)
        desktop.renderDueOutputs()
        let shown = try #require(clocks.backend.replies[1])
        let blocked = try #require(clocks.backend.replies[2])
        #expect(first.clock.awaitsFlip(of: shown.request))
        #expect(blocked.result == .blocked)
        #expect(second.clock.awaiting == .binding(blocked.request))
        // Credit for another request is not this one's.
        desktop.outputReady(outputID: 2, request: shown.request)
        #expect(second.clock.awaiting == .binding(blocked.request))
        #expect(second.clock.nextTickNs == nil)
        #expect(desktop.store.presentDirty)
        try clocks.damage(1)
        clocks.fixture.run(untilNanoseconds: tick + 5 * refresh60)
        #expect(first.clock.acknowledgedRevision == desktop.store.revision)
        #expect(second.clock.acknowledgedRevision != desktop.store.revision)
        #expect(desktop.nextTickNs() == nil)
        #expect(clocks.backend.nextFlipNs() == nil)
        clocks.backend.returnCredit(2)
        _ = try clocks.flip(2)
        #expect(second.clock.acknowledgedRevision == desktop.store.revision)
        #expect(!desktop.store.presentDirty)
    }

    @Test func aFailedAttemptRetriesWithoutNewContent() throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(id: 1, pixelWidth: 800, pixelHeight: 600)
        ])
        let desktop = clocks.fixture.desktop
        let display = try clocks.display(1)
        let acknowledged = display.clock.acknowledgedRevision
        try clocks.damage(1)
        let failures: [(VirtualOutputBackend.Interruption, OutputFrameReply.Result)] = [
            (.failed(.recording), .failed(.recording)), (.rejected, .rejected),
        ]
        for (failure, result) in failures {
            let tick = try #require(display.clock.nextTickNs)
            clocks.backend.advance(toNanoseconds: tick)
            clocks.backend.interruptNextFrame[1] = failure
            desktop.renderDueOutputs()
            #expect(clocks.backend.replies[1]?.result == result)
            #expect(display.clock.flight == nil)
            #expect(display.clock.acknowledgedRevision == acknowledged)
            #expect(try #require(display.clock.nextTickNs) >= tick + refresh60)
        }
        _ = try clocks.flip(1)
        #expect(display.clock.acknowledgedRevision == desktop.store.revision)
        #expect(display.clock.isIdle)
    }

    @Test func damageOnAnIdleOutputFlipsAtTheFirstVblankItsDeadlineMakes() throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(id: 1, pixelWidth: 1920, pixelHeight: 1080)
        ])
        // A frame here costs nothing, which the clock learns from one.
        try clocks.damage(1)
        let vblank = try clocks.flip(1) + 5 * refresh60
        clocks.backend.advance(toNanoseconds: vblank - margin - 1)
        try clocks.damage(1)
        #expect(try clocks.display(1).clock.nextTickNs == vblank - margin)
        #expect(try clocks.flip(1) == vblank)
        // Just after the next deadline: the vblank after it.
        clocks.backend.advance(toNanoseconds: vblank + refresh60 - margin + 1)
        try clocks.damage(1)
        #expect(try clocks.flip(1) == vblank + 2 * refresh60)
    }

    @Test func twoOutputsAtDifferentRatesFlipOnTheirOwnGrids() throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(id: 1, pixelWidth: 1920, pixelHeight: 1080),
            VirtualOutputBackend.Output(
                id: 2, pixelWidth: 2560, pixelHeight: 1440, refreshMhz: 144_000,
                phaseOffsetNs: 3_000_000),
        ])
        let refresh144 = try clocks.display(2).clock.refreshNs
        // Both outputs take damage every 5 ms for half a second.
        var flips: [UInt64: [UInt64]] = [1: [], 2: []]
        for _ in 0..<100 {
            try clocks.damage(1)
            try clocks.display(2).requestRedraw(.surfaceDamage)
            clocks.fixture.run(untilNanoseconds: clocks.backend.nowNs + 5_000_000)
            for id: UInt64 in [1, 2] {
                if let flip = try clocks.display(id).clock.lastCompleted?.presentationNs,
                    flips[id]?.last != flip
                {
                    flips[id]?.append(flip)
                }
            }
        }
        #expect((flips[1]?.count ?? 0) >= 25)
        #expect((flips[2]?.count ?? 0) >= 60)
        #expect(flips[1]!.allSatisfy { onGrid($0, period: refresh60, phase: Clocks.start) })
        #expect(
            flips[2]!.allSatisfy {
                onGrid($0, period: refresh144, phase: Clocks.start + 3_000_000)
            })
        #expect(
            try clocks.display(2).clock.missedFrames == 0,
            "144 Hz flips \(flips[2]!.map { $0 - Clocks.start })")
        #expect(
            try clocks.display(1).clock.missedFrames == 0,
            "60 Hz flips \(flips[1]!.map { $0 - Clocks.start })")
    }

    @Test func hiddenMotionEndsWithoutAFrameAndDelayedMotionWaitsForItsStart() throws {
        let clocks = try Clocks([
            .init(id: 1, pixelWidth: 800, pixelHeight: 600),
            .init(id: 2, pixelWidth: 800, pixelHeight: 600),
        ])
        let desktop = clocks.fixture.desktop
        let first = try clocks.display(1)
        let second = try clocks.display(2)
        let store = desktop.store
        let id: UInt64 = 900_000
        var insert = RenderModel.Transaction(contextId: compositorContextId)
        var layer = LayerCreated(
            nodeId: id, kind: .container, position: .init(x: -200, y: 40),
            anchorPoint: .init(), bounds: .init(w: 64, h: 64))
        layer.initialContent = .external(ClientSurfaceID(raw: 20))
        insert.created = [layer]
        insert.inserted = [LayerInserted(nodeId: id, parentId: 0, index: 0)]
        let before = clocks.backend.replies.mapValues(\.request)
        try store.ingest(insert).get()
        store.addAnimation(
            layerId: id,
            AnimationRecord(
                id: .init(raw: 1), layerId: id,
                animation: .basic(
                    .init(keyPath: .positionX, fromValue: -200, toValue: -160, duration: 0.1)),
                beginTimePending: true))
        clocks.fixture.run(untilNanoseconds: clocks.backend.nowNs + 200_000_000)
        #expect(!store.hasActiveAnimations && !store.presentDirty)
        #expect(store.tree.get(id)?.effectivePosition().x == -160)
        #expect(clocks.backend.replies.mapValues(\.request) == before)

        let start = clocks.backend.nowNs + 500_000_000
        store.addAnimation(
            layerId: id,
            AnimationRecord(
                id: .init(raw: 2), layerId: id,
                animation: .basic(
                    .init(
                        keyPath: .positionX, fromValue: -160, toValue: 100, duration: 0.15,
                        beginTime: Double(start) / 1_000_000_000))))
        clocks.fixture.run(untilNanoseconds: start - 4 * refresh60)
        #expect(first.clock.submittedSerial <= 2)
        #expect(second.clock.nextTickNs == nil)
        clocks.fixture.run(untilNanoseconds: start + 300_000_000)
        #expect(first.clock.submittedSerial > 2)
        #expect(clocks.backend.replies[2]?.request == before[2])
        #expect(!store.hasActiveAnimations && !store.presentDirty)
    }

    @Test func onlyTheOutputsInReachOfMotionNeedFrames() throws {
        let clocks = try Clocks([
            .init(id: 1, pixelWidth: 800, pixelHeight: 600),
            .init(id: 2, pixelWidth: 800, pixelHeight: 600, refreshMhz: 144_000),
        ])
        let desktop = clocks.fixture.desktop
        let left = try clocks.display(1)
        let right = try clocks.display(2)
        let store = desktop.store
        let id: UInt64 = 900_000
        let x = Float(left.logicalRect.x + 80)
        let destination = Float(right.logicalRect.x + 80)
        var insert = RenderModel.Transaction(contextId: compositorContextId)
        var layer = LayerCreated(
            nodeId: id, kind: .container, position: .init(x: x, y: 40),
            anchorPoint: .init(), bounds: .init(w: 64, h: 64))
        layer.initialContent = .external(ClientSurfaceID(raw: 20))
        insert.created = [layer]
        insert.inserted = [LayerInserted(nodeId: id, parentId: 0, index: 0)]
        try store.ingest(insert).get()
        clocks.fixture.run(untilNanoseconds: clocks.backend.nowNs + 100_000_000)
        func move(from: Float, to: Float) {
            store.addAnimation(
                layerId: id,
                AnimationRecord(
                    id: .init(raw: 1), layerId: id,
                    animation: .basic(
                        .init(
                            keyPath: .positionX, fromValue: from, toValue: to, duration: 0.15,
                            timingFunction: .linear)),
                    beginTimePending: true))
            desktop.armFrames()
        }

        let still = right.clock.submittedSerial
        let reply = clocks.backend.replies[2]?.request
        let moving = left.clock.submittedSerial
        move(from: x, to: x + 60)
        #expect(left.clock.nextTickNs != nil)
        #expect(right.clock.nextTickNs == nil)
        clocks.fixture.run(untilNanoseconds: clocks.backend.nowNs + 300_000_000)
        #expect(left.clock.submittedSerial > moving + 1)
        #expect(right.clock.submittedSerial == still)
        #expect(clocks.backend.replies[2]?.request == reply)
        #expect(right.clock.acknowledgedRevision == store.revision)
        #expect(!store.presentDirty && !store.hasActiveAnimations)

        // A capture on the other target may prepare a frame. Its fresh
        // walk has no damage and its own refresh governs the next copy.
        move(from: x + 60, to: x)
        for _ in 0..<4 {
            right.requestRedraw(.screencopy)
            let tick = try #require(right.clock.nextTickNs)
            clocks.fixture.run(untilNanoseconds: tick)
            #expect(clocks.backend.replies[2]?.result == .unchanged)
            #expect(right.clock.submittedSerial == still)
            right.requestRedraw(.screencopy)
            #expect(right.clock.nextTickNs == tick + right.clock.refreshNs)
        }
        clocks.fixture.run(untilNanoseconds: clocks.backend.nowNs + 300_000_000)
        #expect(right.clock.nextTickNs == nil && right.clock.submittedSerial == still)

        move(from: x, to: destination)
        #expect(left.clock.nextTickNs != nil && right.clock.nextTickNs != nil)
        clocks.fixture.run(untilNanoseconds: clocks.backend.nowNs + 300_000_000)
        #expect(right.clock.submittedSerial > still)
        #expect(store.tree.get(id)?.effectivePosition().x == destination)
        #expect(!store.presentDirty && !store.hasActiveAnimations)

        var remove = RenderModel.Transaction(contextId: compositorContextId)
        remove.removed = [LayerRemoved(nodeId: id)]
        try store.ingest(remove).get()
        desktop.armFrames()
        #expect(right.clock.nextTickNs != nil && left.clock.nextTickNs == nil)
        _ = try clocks.flip(2)
        #expect(!store.presentDirty)
    }

    @Test func aModeChangeRephasesTheClockOnTheNewGrid() throws {
        var output = VirtualOutputBackend.Output(id: 1, pixelWidth: 1920, pixelHeight: 1080)
        let clocks = try Clocks([output])
        output.refreshMhz = 120_000
        #expect(clocks.fixture.connect(output))
        let refresh120 = try clocks.display(1).clock.refreshNs
        #expect(refresh120 == 8_333_333)
        var flips: [UInt64] = []
        for _ in 0..<4 {
            try clocks.damage(1)
            flips.append(try clocks.flip(1))
        }
        #expect(
            flips.dropFirst().allSatisfy { onGrid($0, period: refresh120, phase: Clocks.start) })
        #expect(zip(flips, flips.dropFirst()).allSatisfy { $1 - $0 == refresh120 })
    }

    @Test func variableRefreshFlipsWhenTheFrameIsReady() throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(
                id: 1, pixelWidth: 1920, pixelHeight: 1080, adaptiveSyncCapable: true,
                compositionCostNs: 2_000_000)
        ])
        try clocks.damage(1)
        _ = try clocks.flip(1)
        #expect(try clocks.display(1).clock.timeline.isVariable)
        // Long after the last flip: the frame composes at once and flips as
        // soon as it is ready, off any fixed grid.
        clocks.backend.advance(toNanoseconds: clocks.backend.nowNs + 50_000_123)
        let damagedAt = clocks.backend.nowNs
        try clocks.damage(1)
        let flipped = try clocks.flip(1)
        #expect(flipped == damagedAt + 2_000_000, "flipped \(flipped - damagedAt) after damage")
    }

    @Test func aCompositionThatOverrunsItsDeadlineMissesOnceThenLeadsByItsCost() throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(
                id: 1, pixelWidth: 1920, pixelHeight: 1080, compositionCostNs: 10_000_000)
        ])
        let missedAtStart = try clocks.display(1).clock.missedFrames
        for _ in 0..<6 {
            try clocks.damage(1)
            _ = try clocks.flip(1)
        }
        let clock = try clocks.display(1).clock
        #expect(clock.compositionCostNs == 10_000_000)
        #expect(clock.leadNs == 10_000_000 + margin)
        // Once the cost is known, every frame makes its vblank.
        #expect(clock.missedFrames <= missedAtStart + 1)
        try clocks.damage(1)
        let tick = try #require(try clocks.display(1).clock.nextTickNs)
        let target = try #require(try clocks.display(1).clock.armed?.targetNs)
        #expect(try clocks.flip(1) == target)
        #expect(target - tick == 10_000_000 + margin)
    }

    /// Frames that each take 40 ms, under changes every 5 ms, beside an output
    /// that keeps up. The slow output holds one frame at a time, drawn for the
    /// vblank it shows at, and what arrives meanwhile becomes one frame.
    @Test func anOverloadedOutputQueuesNothingAndHoldsUpNoOther() throws {
        var slow = VirtualOutputBackend.Output(id: 1, pixelWidth: 1920, pixelHeight: 1080)
        let clocks = try Clocks([
            slow,
            VirtualOutputBackend.Output(
                id: 2, pixelWidth: 2560, pixelHeight: 1440, refreshMhz: 120_000),
        ])
        slow.compositionCostNs = 40_000_000
        clocks.backend.connect(slow)
        var presented: [FrameTiming] = []
        func load(for steps: Int) throws {
            for _ in 0..<steps {
                try clocks.damage(1)
                try clocks.display(2).requestRedraw(.surfaceDamage)
                clocks.fixture.run(untilNanoseconds: clocks.backend.nowNs + 5_000_000)
                let clock = try clocks.display(1).clock
                #expect(clock.submittedSerial - clock.presentedSerial <= 1)
                if let timing = clock.lastCompleted, timing.request != presented.last?.request {
                    presented.append(timing)
                }
            }
        }
        // The clock learns that no frame fits a refresh.
        try load(for: 80)
        let missed = try clocks.display(1).clock.missedFrames
        presented.removeAll()
        try load(for: 200)
        #expect(try clocks.display(1).clock.missedFrames == missed)
        #expect(try clocks.display(2).clock.missedFrames == 0)
        let flips = presented.compactMap(\.presentationNs)
        #expect(flips.count >= 18)
        #expect(zip(flips, flips.dropFirst()).allSatisfy { $1 - $0 == 3 * refresh60 })
        for timing in presented {
            #expect(timing.presentationNs == timing.targetNs)
            #expect(timing.targetNs - timing.latchNs <= 40_000_000 + margin)
        }

        // The load ends. The frame in flight and one more show everything.
        slow.compositionCostNs = 0
        clocks.backend.connect(slow)
        try clocks.damage(1)
        let submitted = try clocks.display(1).clock.submittedSerial
        clocks.fixture.run(untilNanoseconds: clocks.backend.nowNs + 1_000_000_000)
        let clock = try clocks.display(1).clock
        #expect(clock.isIdle)
        #expect(clock.submittedSerial <= submitted + 1)
        #expect(clock.presentedSerial == clock.submittedSerial)
        #expect(clock.acknowledgedRevision == clocks.fixture.desktop.store.revision)
    }

    @Test func aTimerComposesAtItsDeadlineWithNoOtherDemand() throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(id: 1, pixelWidth: 1920, pixelHeight: 1080)
        ])
        let due = clocks.backend.nowNs + 150_000_000
        try clocks.display(1).wake(atNanoseconds: due)
        let tick = try #require(clocks.fixture.desktop.nextTickNs())
        #expect(tick >= due && tick < due + refresh60)
        clocks.fixture.presentFrame()
        #expect(clocks.backend.nowNs >= tick)
        #expect(try clocks.display(1).clock.timerNs == nil)
        #expect(try clocks.display(1).clock.isIdle)
    }

    /// Motion on an idle output commits the cursor plane alone at the commit
    /// deadline of the next vblank, without a frame.
    @Test func pointerMotionCommitsTheCursorPlaneAtTheNextDeadline() throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(id: 1, pixelWidth: 1920, pixelHeight: 1080)
        ])
        let phase = try #require(clocks.display(1).clock.timeline.refreshedNs)
        clocks.backend.advance(toNanoseconds: clocks.backend.nowNs + 4_000_000)
        clocks.movePointer(toX: 400, y: 300)
        #expect(clocks.backend.cursorCommits.isEmpty)
        let vblank = try #require(clocks.backend.nextFlipNs())
        #expect(onGrid(vblank, period: refresh60, phase: phase))
        clocks.backend.advance(toNanoseconds: vblank)
        let commit = try #require(clocks.backend.cursorCommits.last)
        #expect(commit.commitNs == vblank - margin)
        #expect(commit.presentationNs == vblank)
        #expect(commit.cursor?.x == 400 && commit.cursor?.y == 300)
        // No frame was composed for it.
        #expect(try clocks.display(1).clock.nextTickNs == nil)
    }

    @Test func aCursorOnlyFlipIsAPresentationWithoutAComposition() throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(id: 1, pixelWidth: 1920, pixelHeight: 1080)
        ])
        let observation = clocks.fixture.desktop.observation
        observation.subscription = ControlWatch(framesPerSecond: 1)
        let path = try #require(observation.path(for: 1))
        let before = observation.controlFrames.first?.presentedFrames ?? 0
        clocks.movePointer(toX: 400, y: 300)
        let flipNs = try #require(clocks.backend.nextFlipNs())
        clocks.backend.advance(toNanoseconds: flipNs)
        let frames = try #require(observation.controlFrames.first)
        let cursor = try #require(observation.path(for: 1))
        #expect(cursor.presented == path.presented)
        #expect(cursor.cursorPresented == path.cursorPresented + 1)
        #expect(frames.presentedFrames == before + 1)
        #expect(frames.latest?.presentationNanoseconds == flipNs)
        #expect(frames.latest?.composition == nil)
        #expect(try clocks.display(1).clock.timeline.refreshedNs == flipNs)
        let presented = observation.takeEvents().filter { $0.kind == .framePresented }
        #expect(presented.map(\.presentation?.presentationNanoseconds) == [flipNs])
    }

    /// Motion before the deadline commits only the newest position; motion
    /// during the flip commits at the next deadline, once a refresh.
    @Test func eachVblankShowsTheNewestPositionOnce() throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(id: 1, pixelWidth: 1920, pixelHeight: 1080)
        ])
        clocks.movePointer(toX: 100, y: 100)
        let flipNs = try #require(clocks.backend.nextFlipNs())
        for step in 1...3 {
            clocks.backend.advance(toNanoseconds: clocks.backend.nowNs + 1_000_000)
            clocks.movePointer(toX: 100 + Double(step) * 10, y: 100)
        }
        clocks.backend.advance(toNanoseconds: flipNs - margin / 2)
        #expect(clocks.backend.cursorCommits.map(\.cursor?.x) == [130])
        #expect(clocks.backend.cursorCommits.first?.commitNs == flipNs - margin)
        // Motion while the commit awaits its flip waits for the next deadline.
        clocks.movePointer(toX: 140, y: 100)
        clocks.movePointer(toX: 150, y: 100)
        clocks.backend.advance(toNanoseconds: flipNs + refresh60 - margin - 1)
        #expect(clocks.backend.cursorCommits.count == 1)
        clocks.backend.advance(toNanoseconds: flipNs + refresh60)
        let commits = clocks.backend.cursorCommits
        #expect(commits.map(\.cursor?.x) == [130, 150])
        #expect(commits.map(\.presentationNs) == [flipNs, flipNs + refresh60])
        #expect(try clocks.display(1).clock.nextTickNs == nil)
    }

    /// A frame committed before the deadline carries the newest cursor, so
    /// the plane makes no commit of its own and the frame no extra one.
    @Test func aFrameBeforeTheDeadlineCarriesTheCursor() throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(id: 1, pixelWidth: 1920, pixelHeight: 1080)
        ])
        let display = try clocks.display(1)
        try clocks.damage(1)
        clocks.movePointer(toX: 400, y: 300)
        let presented = display.clock.presentedSerial
        let flipNs = try clocks.flip(1)
        #expect(display.clock.presentedSerial == presented + 1)
        #expect(clocks.backend.cursorCommits.isEmpty)
        #expect(clocks.backend.planeCursor(outputID: 1)?.x == 400)
        // A move after it commits alone at the next deadline.
        clocks.movePointer(toX: 420, y: 300)
        clocks.backend.advance(toNanoseconds: flipNs + refresh60)
        #expect(clocks.backend.cursorCommits.map(\.cursor?.x) == [420])
        #expect(display.clock.missedFrames == 0)
    }

    /// A plane that refuses the image leaves it to frames from then on.
    @Test func aRefusedPlaneLeavesTheCursorToAFrame() throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(id: 1, pixelWidth: 1920, pixelHeight: 1080)
        ])
        let display = try clocks.display(1)
        clocks.backend.refusingCursorCommits = [1]
        clocks.movePointer(toX: 400, y: 300)
        clocks.backend.advance(toNanoseconds: try #require(clocks.backend.nextFlipNs()))
        #expect(clocks.backend.cursorCommits.isEmpty)
        // The plane shows the cursor where it was until a frame takes it out.
        #expect(clocks.backend.planeCursor(outputID: 1)?.x != 400)
        #expect(display.clock.demand.contains(.cursor))
        _ = try clocks.flip(1)
        clocks.movePointer(toX: 410, y: 300)
        #expect(display.clock.demand.contains(.cursor))
        _ = try clocks.flip(1)
        #expect(clocks.backend.cursorCommits.isEmpty)
        #expect(clocks.backend.planeCursor(outputID: 1) == nil)
    }

    /// Where the plane would commit at once, a move that comes with a frame
    /// goes in the frame's commit: a commit of its own would take the refresh
    /// the frame needs. A move by itself still commits at once.
    @Test(arguments: [false, true])
    func aMoveWithAFrameGoesInItsCommit(variable: Bool) throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(
                id: 1, pixelWidth: 1920, pixelHeight: 1080, adaptiveSyncCapable: variable)
        ])
        let display = try clocks.display(1)
        clocks.movePointer(toX: 300, y: 300)
        clocks.backend.advance(toNanoseconds: try #require(clocks.backend.nextFlipNs()))
        // Long enough that no earlier flip says when the next vblank is.
        clocks.backend.advance(toNanoseconds: clocks.backend.nowNs + 2_000_000_000)
        let commits = clocks.backend.cursorCommits.count
        try clocks.damage(1)
        clocks.movePointer(toX: 400, y: 300)
        clocks.movePointer(toX: 500, y: 300)
        #expect(clocks.backend.cursorCommits.count == commits)
        let frames = display.clock.presentedSerial
        _ = try clocks.flip(1)
        #expect(display.clock.presentedSerial == frames + 1)
        #expect(clocks.backend.cursorCommits.count == commits)
        #expect(clocks.backend.planeCursor(outputID: 1)?.x == 500)

        clocks.backend.advance(toNanoseconds: clocks.backend.nowNs + 2_000_000_000)
        clocks.movePointer(toX: 600, y: 300)
        #expect(clocks.backend.cursorCommits.count == commits + 1)
        #expect(clocks.backend.cursorCommits.last?.commitNs == clocks.backend.nowNs)
    }

    @Test func anOutputWithoutACursorPlaneComposesTheCursorAtItsDeadline() throws {
        let clocks = try Clocks([
            VirtualOutputBackend.Output(
                id: 1, pixelWidth: 1920, pixelHeight: 1080, cursorPlane: false)
        ])
        clocks.movePointer(toX: 400, y: 300)
        #expect(clocks.backend.cursorCommits.isEmpty)
        #expect(try clocks.display(1).clock.demand.contains(.cursor))
    }
}
