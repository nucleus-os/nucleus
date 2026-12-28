import FrameExecution
import FramePlanning
import NucleusGraphics
internal import NucleusRendering
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

/// A prepared frame is recorded only while what decides on its pixels still
/// holds, and nothing else cancels it: what changes meanwhile is left for the
/// frame after it.
@MainActor
@Suite(.serialized) struct PreparedFrameTests {
    private static let client: UInt64 = 5

    private struct Lane {
        let renderer: CompositorRenderer
        let presenter: OffscreenPresenter
        let scene: ScenePublisher<VulkanRenderGPU>
        var core: RenderCore<VulkanRenderGPU> { renderer.core }

        /// Record `frame` as an output pass does. Whether it was submitted.
        @MainActor
        func record(_ frame: PreparedFrame) throws -> Bool {
            let target = try requireValue(
                presenter.acquireTarget(frame.outputID), "no target to record into")
            let recorded = core.recordFrame(frame, target: target)
            core.waitForGpuIdle()
            if recorded == nil { presenter.discardAcquiredTarget(frame.outputID) }
            return recorded != nil
        }

        /// Give the client surface a new image of one gray.
        @MainActor
        func showClient(_ gray: UInt8) throws {
            try core.showClient(PreparedFrameTests.client, gray: gray)
        }

        @MainActor
        func attach(_ outputID: UInt64) throws {
            try requireTrue(
                presenter.attach(
                    outputID: outputID, pixelWidth: 64, pixelHeight: 64, logicalX: 0,
                    logicalY: 0, logicalWidth: 64, logicalHeight: 64, fractionalScale: 1,
                    color: .sRGBDefault),
                "output \(outputID) did not attach")
        }
    }

    /// One output, or two, over a gray window whose client shows an image.
    private func makeLane(
        _ composing: Composing, outputs: ClosedRange<UInt64> = 1...1
    ) throws -> Lane {
        let resourceHost = SwiftResourceHost()
        let renderNode = try requireProvisionedDrmRenderNode()
        let renderer = try requireValue(
            CompositorRenderer.create(
                renderNode: renderNode, enableValidation: true,
                resourceHost: resourceHost, asyncRenderWakeSink: RendererTestWakeSink(),
                makeComposer: composing.maker),
            "no renderer")
        let lane = Lane(
            renderer: renderer,
            presenter: try requireValue(
                OffscreenPresenter.create(renderer: renderer), "no offscreen presenter"),
            scene: ScenePublisher(
                store: RetainedTreeStore(resourceHost: resourceHost), core: renderer.core,
                wake: RendererTestWakeSink()))
        for output in outputs { try lane.attach(output) }
        try lane.showClient(90)
        var window = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: 8, y: 8),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 32, h: 32))
        window.initialContent = .external(ClientSurfaceID(raw: UInt32(Self.client)))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [window]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        try lane.scene.store.ingest(transaction).get()
        return lane
    }

    private func move(to x: Float, in lane: Lane) throws {
        var update = LayerPropertyUpdate(nodeId: 1)
        update.position = Point2D(x: x, y: 8)
        var transaction = Transaction(contextId: compositorContextId)
        transaction.propertyUpdates = [update]
        try lane.scene.store.ingest(transaction).get()
    }

    @Test(arguments: Composing.allCases, FrameGenerations.Staleness.allCases)
    func gpuDRM_aFrameIsDiscardedOnceAGenerationMovesOn(
        _ composing: Composing, _ staleness: FrameGenerations.Staleness
    ) throws {
        let lane = try makeLane(composing)
        let core = lane.core
        func prepare() throws -> PreparedFrame {
            let published = try requireValue(lane.scene.publish(), "no room for the scene")
            return try requireValue(
                core.prepareFrame(outputID: 1, adopted: published), "no frame was prepared")
        }
        // Copies ask for the frame before it is prepared, so it may serve them.
        try requireTrue(
            core.requestFrameCopy(
                7, FrameCopyRequest(outputID: 1, width: 64, height: 64, destination: .pixels)
            ) { _ in }, "the copy was refused")
        let frame = try prepare()
        #expect(frame.copies == [7])
        #expect(core.admission.staleness(of: frame, holding: core.frameDriver) == nil)

        switch staleness {
        case .device:
            try requireTrue(core.recreateGraphiteRenderer(), "the renderer was not replaced")
        case .output:
            // The binding stays, but the output is no longer where it was.
            try requireTrue(
                lane.presenter.reconfigure(
                    outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: 32, logicalHeight: 32,
                    fractionalScale: 2, color: .sRGBDefault), "the output did not change")
        case .lock:
            core.adopt(
                try requireValue(
                    lane.scene.store.publishScene(lockComposition: [:], lockGeneration: 1),
                    "no room for the locked scene"))
        case .resources:
            try lane.showClient(120)
        case .history:
            // The same preparation cannot repair the composition twice.
            #expect(try lane.record(frame))
        }

        #expect(core.admission.staleness(of: frame, holding: core.frameDriver) == staleness)
        let submitted = core.lastSubmittedSerial
        #expect(try !lane.record(frame), "a stale frame was recorded")
        #expect(core.lastSubmittedSerial == submitted)
        // The copy waits for a frame that shows something current.
        #expect(core.hasPendingFrameCopies(1) == (staleness != .history))
    }

    /// The red of the pixels at `places` in output 1's next frame, which it
    /// shows whether or not anything changed.
    private func nextFrame(
        in lane: Lane, on display: ConvertingPresenter, at places: [(x: Int, y: Int)]
    ) throws -> [UInt8] {
        var pixels: [UInt8]?
        try requireTrue(
            lane.core.requestFrameCopy(
                9, FrameCopyRequest(outputID: 1, width: 64, height: 64, destination: .pixels)
            ) { if case .copied(let copied) = $0 { pixels = copied?.bytes() } },
            "the copy was refused")
        try requireTrue(lane.scene.renderReady(backend: display), "no frame was shown")
        lane.core.waitForGpuIdle()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while pixels == nil, ContinuousClock.now < deadline { lane.core.pollWork() }
        let shown = try requireValue(pixels, "the copy did not finish")
        return places.map { shown[($0.y * 64 + $0.x) * 4 + 2] }
    }

    /// The scene moves on while a frame is prepared. The frame shows the
    /// scene it was asked for, and the next one shows the later scene whole.
    /// Where a client's content moved on as well, the frame would mix the two,
    /// so it comes to nothing and leaves its damage.
    @Test(arguments: Composing.allCases, [false, true])
    func gpuDRM_whatChangesDuringPreparationIsLeftForTheNextFrame(
        _ composing: Composing, content: Bool
    ) throws {
        let lane = try makeLane(composing)
        let core = lane.core
        let display = ConvertingPresenter(lane.presenter, converts: false)
        #expect(lane.scene.renderReady(backend: display))
        core.waitForGpuIdle()

        try move(to: 14, in: lane)
        let published = try requireValue(lane.scene.publish(), "no room for the scene")
        let claim = try requireValue(
            core.claimFrame(outputID: 1, adopted: published), "no frame was claimed")
        #expect(lane.scene.renderReady(backend: display) == false, "two frames at once")
        try move(to: 26, in: lane)
        if content { try lane.showClient(200) }
        _ = try requireValue(lane.scene.publish(), "no room for the scene")

        let report = core.completeFrame(claim.draft(), of: claim, backend: display)
        core.waitForGpuIdle()
        #expect(report?.outcome == (content ? nil : .submitted))
        #expect(!core.everyOutputShows(core.admission.adoptedRevision))

        let gray: UInt8 = content ? 200 : 90
        let shown = try nextFrame(
            in: lane, on: display, at: [(10, 20), (20, 20), (30, 20), (55, 20), (60, 20)])
        #expect(shown == [0, 0, gray, gray, 0])
        #expect(core.everyOutputShows(core.admission.adoptedRevision))
    }

    /// How a frame that takes copies ends.
    enum CopiedFrame: CaseIterable {
        case shown, refused
        /// Refused, with no copy among its own that could be drawn.
        case refusedWithoutCopies
    }

    /// A frame draws each of its copies into a destination of its own. One
    /// that cannot be drawn costs neither the frame nor the others, and each
    /// hears one outcome, whichever way the frame ends.
    @Test(arguments: Composing.allCases, CopiedFrame.allCases)
    func gpuDRM_everyCopyOfAFrameHearsOneOutcome(
        _ composing: Composing, _ ending: CopiedFrame
    ) throws {
        let lane = try makeLane(composing)
        let core = lane.core
        let display = ConvertingPresenter(lane.presenter, converts: false)
        var outcomes: [UInt64: [[UInt8]?]] = [:]
        func copy(
            _ id: UInt64, of source: FrameCopyRegion? = nil, size: Int32,
            cursor: OutputCursor? = nil
        ) throws {
            let request = FrameCopyRequest<VulkanFrameTarget>(
                outputID: 1, source: source, width: size, height: size, destination: .pixels,
                cursor: cursor)
            try requireTrue(
                core.requestFrameCopy(id, request) { outcome in
                    var pixels: [UInt8]?
                    if case .copied(let copied) = outcome { pixels = copied?.bytes() }
                    outcomes[id, default: []].append(pixels)
                }, "copy \(id) was refused")
        }
        func pointer(_ size: Int32, pixels: Int) -> OutputCursor {
            OutputCursor(
                pixels: [UInt8](repeating: 255, count: pixels * 4), width: size, height: size,
                x: 12, y: 12, generation: 1)
        }
        // One shows more than the output has. The other's pointer lacks pixels.
        try copy(1, of: FrameCopyRegion(x: 48, y: 0, width: 32, height: 32), size: 32)
        try copy(2, size: 64, cursor: pointer(4, pixels: 3))
        var drawable: [UInt64] = []
        if ending != .refusedWithoutCopies {
            try copy(3, size: 64)
            try copy(4, size: 32)
            // A pointer can bring more pixels than it shows.
            try copy(
                5, of: FrameCopyRegion(x: 8, y: 8, width: 16, height: 16), size: 32,
                cursor: pointer(4, pixels: 20))
            drawable = [3, 4, 5]
        }
        if ending != .shown {
            try lane.scene.store.addCurve(over: 1)
            try lane.scene.store.paintCurve(0)
            unsafe core.gpu.graphiteContext.failNextInsertion(.invalidRecording)
        }
        #expect(lane.scene.renderReady(backend: display) == (ending == .shown))
        core.waitForGpuIdle()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while outcomes.count < 2 + drawable.count, ContinuousClock.now < deadline {
            core.pollWork()
        }
        core.pollWork()

        #expect(outcomes.count == 2 + drawable.count)
        for (id, heard) in outcomes { #expect(heard.count == 1, "copy \(id) heard \(heard.count)") }
        #expect(outcomes[1] == [nil])
        #expect(outcomes[2] == [nil])
        #expect(core.inFlightFrameCopies.isEmpty)
        guard ending == .shown else {
            for id in drawable { #expect(outcomes[id] == [nil]) }
            return
        }
        /// The red of copy `id` at each of `places`.
        func red(_ id: UInt64, width: Int, at places: [(x: Int, y: Int)]) throws -> [UInt8] {
            let pixels = try requireValue(outcomes[id]?.first ?? nil, "copy \(id) failed")
            return places.map { pixels[($0.y * width + $0.x) * 4 + 2] }
        }
        // The window is gray from 8 to 40. Only the last copy asked for the
        // pointer, which covers 12 to 16 and is shown twice its size.
        #expect(
            try red(3, width: 64, at: [(4, 20), (13, 13), (30, 20), (50, 20)]) == [0, 90, 90, 0])
        #expect(
            try red(4, width: 32, at: [(2, 10), (7, 7), (15, 10), (25, 10)]) == [0, 90, 90, 0])
        #expect(
            try red(5, width: 32, at: [(2, 2), (12, 12), (20, 12), (30, 30)]) == [90, 255, 90, 90])
    }

    /// A copy the GPU still reads back when the renderer is replaced arrives
    /// all the same, and holds back none drawn by the next renderer.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aCopyBeingReadOutlivesItsRenderer(_ composing: Composing) throws {
        let lane = try makeLane(composing)
        let core = lane.core
        let display = ConvertingPresenter(lane.presenter, converts: false)
        #expect(lane.scene.renderReady(backend: display))
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        var copied: [UInt64: [UInt8]?] = [:]
        func copy(_ id: UInt64) throws {
            let request = FrameCopyRequest<VulkanFrameTarget>(
                outputID: 1, width: 64, height: 64, destination: .pixels)
            try requireTrue(
                core.requestFrameCopy(id, request) { outcome in
                    var pixels: [UInt8]?
                    if case .copied(let read) = outcome { pixels = read?.bytes() }
                    copied[id] = .some(pixels)
                }, "copy \(id) was refused")
        }
        let gate = try QueueGate(core.gpu.device)
        defer {
            withExtendedLifetime(lane) {
                gate.openAll()
                core.waitForGpuIdle()
            }
        }
        // Nothing asks the renderer what the GPU finished between the gate
        // and the replacement, so the read is still open for it.
        try gate.close()
        try copy(1)
        try move(to: 20, in: lane)
        #expect(lane.scene.renderReady(backend: display))
        gate.openAll()
        try requireTrue(core.recreateGraphiteRenderer(), "the renderer was not replaced")
        try lane.showClient(90)
        try copy(2)
        try move(to: 24, in: lane)
        #expect(lane.scene.renderReady(backend: display))

        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while copied.count < 2, ContinuousClock.now < deadline { core.pollWork() }
        for (id, x) in [(UInt64(1), 20), (2, 24)] {
            let pixels = try requireValue(copied[id] ?? nil, "copy \(id) did not arrive")
            let row = (0..<64).map { pixels[(20 * 64 + $0) * 4] }
            #expect(row == (0..<64).map { (x..<x + 32).contains($0) ? 90 : 0 })
        }
    }

    /// What becomes of an attempt at a frame.
    enum Fate: CaseIterable {
        case accepted, refused, unchanged, blocked
        /// The output goes while its display still decides.
        case withdrawn
        /// The device goes while the display still decides.
        case lost
        case notAcquired, notRecorded, notFinalized

        var ending: FrameEnding {
            switch self {
            case .accepted: .accepted
            case .refused: .refused
            case .unchanged: .unchanged
            case .blocked: .blocked
            case .withdrawn, .lost: .withdrawn
            case .notAcquired: .failed(.acquisition)
            case .notRecorded: .failed(.recording)
            case .notFinalized: .failed(.finalization)
            }
        }

        var submits: Bool {
            switch self {
            case .accepted, .refused, .withdrawn, .lost, .notFinalized: true
            case .unchanged, .blocked, .notAcquired, .notRecorded: false
            }
        }
    }

    /// Every attempt can be followed from the revision it was to show to its
    /// one ending, and its submission to the GPU's being done with it, also
    /// where the display saw nothing of either.
    @Test(arguments: Composing.allCases, Fate.allCases)
    func gpuDRM_everyAttemptIsRecordedToItsEnd(_ composing: Composing, _ fate: Fate) throws {
        let lane = try makeLane(composing)
        let core = lane.core
        let display = ConvertingPresenter(lane.presenter, converts: false)
        // A frame from before anything listened leaves no record behind.
        #expect(lane.scene.renderReady(backend: display))
        core.waitForGpuIdle()
        var records: [FrameRecord] = []
        core.onFrameRecord = { records.append($0) }

        try move(to: fate == .unchanged ? 8 : 20, in: lane)
        let context = unsafe core.context.contextID()
        switch fate {
        case .accepted, .unchanged: break
        case .refused: display.answer = .refused
        case .blocked: display.isReady = false
        case .withdrawn, .lost: display.answer = .pending
        case .notAcquired: display.hasTarget = false
        case .notRecorded:
            try lane.scene.store.addCurve(over: 1)
            try lane.scene.store.paintCurve(0)
            unsafe core.gpu.graphiteContext.failNextInsertion(.invalidRecording)
        case .notFinalized: display.finalizes = false
        }
        #expect(lane.scene.renderReady(backend: display) == (fate == .accepted))
        let revision = core.admission.adoptedRevision
        let serial = core.lastSubmittedSerial
        switch fate {
        case .withdrawn: lane.presenter.detach(1)
        case .lost:
            unsafe core.gpu.graphiteContext.loseDevice()
            #expect(core.checkForDeviceLoss())
        default: core.waitForGpuIdle()
        }

        guard case .started(let attempt) = records.first else {
            throw VulkanLaneTestFailure.requirement("no attempt was recorded: \(records)")
        }
        #expect(attempt.output == 1)
        #expect(attempt.revision == revision)
        let submission = SubmissionIdentity(context: context, serial: serial)
        var completions = 0
        var others: [FrameRecord] = []
        for record in records.dropFirst() {
            if case .completed(submission, let completion) = record {
                completions += 1
                // Whether a device finished before it was lost is its own.
                if fate != .lost { #expect(completion != .unobserved) }
            } else {
                others.append(record)
            }
        }
        #expect(completions == (fate.submits ? 1 : 0))
        // The composer takes a painting that Graphite refuses for one without
        // memory.
        let ending: FrameEnding =
            composing == .native && fate == .notRecorded ? .failed(.exhausted) : fate.ending
        #expect(
            others == (fate.submits ? [.submitted(attempt, submission)] : [])
                + [.ended(attempt, ending, submitted: fate.submits ? submission : nil)])
    }

    /// A frame that is recorded draws the same work, takes the same serial and
    /// comes to the same outcome as one that is not. Whether a process traces
    /// is settled as it starts, so the frames are written out here: a lane run
    /// with `--trace` has to draw them too.
    @Test(arguments: Composing.allCases)
    func gpuDRM_recordingAFrameChangesNothingOfIt(_ composing: Composing) throws {
        func frames(recorded: Bool) throws -> [[UInt64]] {
            let lane = try makeLane(composing)
            let display = ConvertingPresenter(lane.presenter, converts: false)
            var records = 0
            if recorded { lane.core.onFrameRecord = { _ in records += 1 } }
            var drawn: [[UInt64]] = []
            for x: Float in [8, 20, 20, 26] {
                try move(to: x, in: lane)
                let published = try requireValue(lane.scene.publish(), "no room for the scene")
                lane.core.renderReady(backend: display, adopted: published) { report in
                    let frame = report.telemetry
                    drawn.append([
                        report.outcome == .submitted ? 1 : 0, lane.core.lastSubmittedSerial,
                        frame?.frameSerial ?? 0, frame?.passCount ?? 0,
                        frame?.operationCount ?? 0, frame?.drawnOperationCount ?? 0,
                        frame?.damagePixelCount ?? 0, frame?.intermediateBytes ?? 0,
                        frame?.uniqueTextureCount ?? 0,
                    ])
                }
                lane.core.waitForGpuIdle()
            }
            #expect((records > 0) == recorded)
            return drawn
        }
        let plain = try frames(recorded: false)
        // Submitted, serial, the frame's serial, passes, operations, those
        // drawn, damaged pixels, intermediate bytes and textures.
        let wanted: [[UInt64]] = [
            [1, 1, 1, 3, 1, 1, 4096, 0, 1],
            [1, 2, 2, 3, 1, 1, 1408, 0, 1],
            [0, 2, 0, 0, 0, 0, 0, 0, 0],
            [1, 3, 3, 3, 1, 1, 1216, 0, 1],
        ]
        #expect(plain == wanted)
        #expect(try frames(recorded: true) == plain)
    }

    /// Recording changes nothing of what waits for the GPU either: which
    /// frames a display with three images takes, how many submissions are
    /// outstanding after each, and the order they and their copies retire in.
    /// The test decides when the GPU finishes each. The steps are written out
    /// for the same reason as above.
    @Test(arguments: Composing.allCases)
    func gpuDRM_recordingAFrameChangesNothingOfTheQueue(_ composing: Composing) throws {
        func steps(recorded: Bool) throws -> [String] {
            let lane = try makeLane(composing)
            let core = lane.core
            let display = ConvertingPresenter(lane.presenter, converts: false)
            // Settles the client's image, which the first frame uploads.
            #expect(lane.scene.renderReady(backend: display))
            core.waitForGpuIdle()
            core.releaseRetiredGpuResources()

            var steps: [String] = []
            var completed: [SubmissionCompletion] = []
            if recorded {
                core.onFrameRecord = {
                    if case .completed(let submission, let completion) = $0 {
                        completed.append(completion)
                        steps.append("recorded \(submission.serial)")
                    }
                }
            }
            var copies = 0
            func copy(_ id: UInt64) throws {
                let request = FrameCopyRequest<VulkanFrameTarget>(
                    outputID: 1, width: 64, height: 64, destination: .pixels)
                try requireTrue(
                    core.requestFrameCopy(id, request) { outcome in
                        copies += 1
                        if case .copied = outcome {
                            steps.append("copied \(id)")
                        } else {
                            steps.append("copy \(id) failed")
                        }
                    }, "copy \(id) was refused")
            }
            func outstanding() -> UInt64 {
                core.lastSubmittedSerial - core.pollCompletedSubmissionSerial()
            }
            display.images = 3
            let gate = try QueueGate(core.gpu.device)
            defer {
                withExtendedLifetime(lane) {
                    gate.openAll()
                    core.waitForGpuIdle()
                }
            }
            func ask() throws {
                let published = try requireValue(lane.scene.publish(), "no room for the scene")
                core.renderReady(backend: display, adopted: published) {
                    steps.append(
                        "\($0.outcome) \(core.lastSubmittedSerial), \(outstanding()) outstanding")
                }
            }
            /// Finish what waits behind the gates up to `last`, which leaves
            /// `left` submissions, and hear of `heard` copies in all.
            func finish(through last: UInt64, leaving left: UInt64, copies heard: Int) throws {
                gate.open(through: last)
                let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                while outstanding() > left || copies < heard {
                    try requireTrue(ContinuousClock.now < deadline, "the GPU finished nothing")
                    core.pollWork()
                }
                steps.append("\(outstanding()) left")
            }

            for (index, x) in [Float(12), 16, 20].enumerated() {
                try gate.close()
                try copy(UInt64(index) + 1)
                try move(to: x, in: lane)
                try ask()
            }
            // Every image waits for the GPU. The copy waits for a frame.
            try gate.close()
            try copy(4)
            try move(to: 24, in: lane)
            try ask()
            core.pollWork()
            try finish(through: 1, leaving: 2, copies: 1)
            try ask()
            try finish(through: 3, leaving: 1, copies: 3)
            // Nothing changed since, however much is outstanding.
            try ask()
            try finish(through: 4, leaving: 0, copies: 4)

            #expect(completed == completed.filter { $0 != .unobserved })
            #expect(completed.count == (recorded ? 4 : 0))
            let validation = try #require(core.gpu.device.instance.validation)
            #expect(validation.errorCount == 0)
            return steps
        }
        let plain = try steps(recorded: false)
        let wanted = [
            "submitted 2, 1 outstanding", "submitted 3, 2 outstanding",
            "submitted 4, 3 outstanding", "blocked 4, 3 outstanding",
            "copied 1", "2 left", "submitted 5, 3 outstanding",
            "copied 2", "copied 3", "1 left", "unchanged 5, 1 outstanding",
            "copied 4", "0 left",
        ]
        #expect(plain == wanted)
        let recorded = try steps(recorded: true)
        #expect(recorded.filter { !$0.hasPrefix("recorded") } == plain)
        #expect(
            recorded.filter { $0.hasPrefix("recorded") }
                == (2...5).map { "recorded \($0)" })
    }

    /// A display that converts the colors itself skips a revision that changes
    /// nothing it shows, as one the renderer converts for does.
    @Test(arguments: Composing.allCases, [false, true])
    func gpuDRM_anOutputWithItsOwnColorsSkipsAnUnchangedFrame(
        _ composing: Composing, displayConverts: Bool
    ) throws {
        let lane = try makeLane(composing)
        lane.core.setColorAdjustment(
            outputID: 1, OutputColorAdjustment(nightLightKelvin: 4000))
        try requireTrue(lane.core.colorPipeline(outputID: 1) != nil, "nothing to convert")
        let display = ConvertingPresenter(lane.presenter, converts: displayConverts)
        #expect(lane.scene.renderReady(backend: display))
        lane.core.waitForGpuIdle()
        #expect(display.presented == 1)

        // The window is set where it already is: a revision without a change.
        try move(to: 8, in: lane)
        #expect(!lane.scene.renderReady(backend: display))
        #expect(display.presented == 1, "an unchanged frame was presented")

        try move(to: 20, in: lane)
        #expect(lane.scene.renderReady(backend: display))
        lane.core.waitForGpuIdle()
        #expect(display.presented == 2)
    }

    /// Outputs prepare apart: what one draws neither cancels nor changes the
    /// frame another prepared before it.
    @Test(arguments: Composing.allCases)
    func gpuDRM_anotherOutputsFrameDoesNotCancelThisOne(_ composing: Composing) throws {
        let lane = try makeLane(composing, outputs: 1...2)
        let published = try requireValue(lane.scene.publish(), "no room for the scene")
        let frames = try (1...2).map { output in
            try requireValue(
                lane.core.prepareFrame(outputID: output, adopted: published),
                "output \(output) prepared no frame")
        }
        for frame in frames {
            #expect(
                lane.core.admission.staleness(of: frame, holding: lane.core.frameDriver) == nil)
            #expect(try lane.record(frame), "output \(frame.outputID) was not recorded")
        }
        let validation = try #require(lane.core.gpu.device.instance.validation)
        #expect(validation.errorCount == 0)
    }
}

/// Presents output 1 into an offscreen target, as a display that converts its
/// colors itself, or leaves that to the renderer. It accepts each frame unless
/// told otherwise.
private final class ConvertingPresenter: PresentationBackend {
    private let offscreen: OffscreenPresenter
    private let converts: Bool
    private(set) var presented = 0
    var isReady = true
    /// How many frames it takes before the GPU finishes one; nil for any.
    var images: Int?
    private var waiting: [UInt64] = []
    var hasTarget = true
    var finalizes = true
    var answer = PresentationAnswer.accepted

    init(_ offscreen: OffscreenPresenter, converts: Bool) {
        self.offscreen = offscreen
        self.converts = converts
    }

    func presentableOutputIDs() -> [UInt64] { [1] }
    func isReadyToPresent(_ outputID: UInt64) -> Bool {
        guard let images else { return isReady }
        let completed = offscreen.core.pollCompletedSubmissionSerial()
        waiting.removeAll { $0 <= completed }
        return isReady && waiting.count < images
    }
    func convertsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool { converts }
    func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {}
    func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? {
        hasTarget ? offscreen.acquireTarget(outputID) : nil
    }
    func didSubmitTarget(_ frame: RecordedFrame) -> Bool { finalizes }
    func present(_ frame: RecordedFrame) -> PresentationAnswer {
        presented += 1
        waiting.append(frame.submission.serial)
        return answer
    }
    func didPresentFrame() {}
}
