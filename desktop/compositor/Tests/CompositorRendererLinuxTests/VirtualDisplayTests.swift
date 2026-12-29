import CompositorDrmC
internal import DmaBufLayout
import Drm
internal import NucleusRendering
import FrameExecution
@testable import FramePlanning
import Foundation
import Glibc
import RenderModel
import NucleusGraphics
import Testing

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

// The renderer draws on the GPU's render node and a virtual display on the
// test seat scans its frames out: the two are different devices, so each
// scanout buffer is a linear dma-buf the GPU renders and vkms imports. The
// display controller's writeback is the proof: it holds the pixels the CRTC
// composed, not what the renderer meant to draw.
@MainActor
@Suite(.serialized) struct VirtualDisplayTests {
    /// What the renderer and the display say, heard in `serve`.
    let answers = RenderAnswers(wake: {})

    func virtualDisplay() async throws -> (
        DRMScanoutPresenter, RetainedTreeStore, ConnectedOutput
    ) {
        let displayNode = try requireValue(
            ProcessInfo.processInfo.environment["NUCLEUS_TEST_DRM_DISPLAY_NODE"],
            "the lane provisions no virtual display")
        let (presenter, store) = try await makePresenter(on: [displayNode])
        #expect(presenter.displays[0]?.copiesFrames == true, "vkms is not the GPU's own display")
        return (presenter, store, try await attachOutput(of: presenter))
    }

    /// Present what a renderer draws on the display devices `displayNodes`.
    private func makePresenter(
        on displayNodes: [String]
    ) async throws -> (DRMScanoutPresenter, RetainedTreeStore) {
        let renderNode = try requireProvisionedDrmRenderNode()
        let resourceHost = SwiftResourceHost()
        var nodes: [DisplayNode] = []
        for path in displayNodes {
            let displayFd = path.withCString { unsafe open($0, O_RDWR | O_CLOEXEC) }
            try requireTrue(displayFd >= 0, "could not open \(path)")
            nodes.append(DisplayNode(path: path, fileDescriptor: displayFd))
        }
        let presenter = try await DRMScanoutPresenter.create(
            gpus: [DisplayGPU(renderPath: renderNode, displays: nodes)],
            seat: SeatDisplays(name: "seat0"), enableValidation: true,
            resourceHost: resourceHost, asyncRenderWakeSink: RendererTestWakeSink(),
            answers: answers, close: { _ = Glibc.close($0) })
        return (presenter, RetainedTreeStore(resourceHost: resourceHost))
    }

    /// Hear the renderer's and the display's answers until `done`, as the
    /// session's loop does.
    func serve(until done: () -> Bool) {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !done(), ContinuousClock.now < deadline {
            answers.deliver()
            usleep(1_000)
        }
    }

    /// Ask `presenter` for the scene in `store` as it is now on `id`, and wait
    /// for the reply.
    func show(
        _ id: UInt64, of store: RetainedTreeStore, on presenter: DRMScanoutPresenter,
        cursor: OutputCursor? = nil
    ) throws -> OutputRenderResult {
        var result: OutputRenderResult?
        try presenter.renderOutput(id, of: store, cursor: cursor) { result = $0 }
        serve { result != nil }
        return try requireValue(result, "the request for a frame had no reply")
    }

    /// Attach the device's first output at its preferred mode.
    private func attachOutput(of presenter: DRMScanoutPresenter) async throws -> ConnectedOutput {
        try await attachOutputs(of: presenter, limit: 1)[0]
    }

    /// Attach up to `limit` of the device's outputs at their preferred modes,
    /// all showing one place.
    private func attachOutputs(
        of presenter: DRMScanoutPresenter, limit: Int = .max
    ) async throws -> [ConnectedOutput] {
        let proposed = await presenter.proposeTopology()
        let proposal = try requireValue(proposed, "the virtual display proposed no topology")
        try requireTrue(!proposal.outputs.isEmpty, "the virtual display has no output")
        let outputs = Array(proposal.outputs.prefix(limit))
        for output in outputs {
            try await presenter.attach(output, Self.attachment(of: output))
        }
        presenter.commitTopology(
            generation: proposal.generation, appliedOutputIDs: Set(outputs.map(\.id)))
        return outputs
    }

    /// Commit `offer` to its display as a frame without a cursor, once the
    /// display takes it, and have the renderer hear the answer.
    private func commit(
        _ offer: ScanoutOffer, on presenter: DRMScanoutPresenter,
        _ prepare: @escaping @Sendable (DRMDisplayDevice) throws -> Void = { _ in }
    ) async throws -> ScanoutAnswer {
        let answer: ScanoutAnswer = try await withCheckedThrowingContinuation { continuation in
            Task {
                do {
                    try await presenter.onDisplay { device in
                        try prepare(device)
                        device.show(
                            offer,
                            as: FrameCommit(
                                cursor: .hidden, clientFillsOutput: false,
                                clientSpansOutput: false)
                        ) { continuation.resume(returning: $0) }
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        let isAccepted = if case .accepted = answer { true } else { false }
        presenter.renderer(at: 0).owner.post { $0.settle(offer, accepted: isAccepted) }
        return answer
    }

    /// Add a small square to `store`'s scene as layer `node`, so that a frame
    /// of it shows something new. Squares alternate between two dark grays
    /// of nearly equal brightness.
    private static func addSquare(_ node: UInt64, to store: RetainedTreeStore) throws {
        var square = LayerCreated(
            nodeId: node, kind: .container, position: Point2D(x: Float(node % 64) * 4, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 4, h: 4))
        let gray: Float = node % 2 == 0 ? 0.2 : 0.22
        square.visualStyle = VisualStyle(backgroundColor: Color(gray, gray, gray, 1))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [square]
        transaction.inserted = [LayerInserted(nodeId: node, parentId: 0, index: 0)]
        guard case .success = store.ingest(transaction) else {
            throw VulkanLaneTestFailure.requirement("the scene change was rejected")
        }
    }

    /// `output` alone at its preferred mode, a point for each pixel.
    private static func attachment(of output: ConnectedOutput) -> OutputAttachment {
        OutputAttachment(
            mode: .listed(output.preferredMode), logicalX: 0, logicalY: 0,
            logicalWidth: Double(output.preferredMode.pixelWidth),
            logicalHeight: Double(output.preferredMode.pixelHeight),
            fractionalScale: 1, adaptiveSync: nil, color: .sRGBDefault)
    }

    @Test func gpuDRM_aShadowFollowsItsLayerOnTheDisplay() async throws {
        let (presenter, store, output) = try await virtualDisplay()
        let paints = store.resourceHost.paintContents
        let red = Color(1, 0, 0, 1)
        let green = Color(0, 1, 0, 1)
        let blue = Color(0, 0, 1, 1)
        // Offset the blurred rectangle clear of the paint so writeback
        // independently identifies both the content and its shadow.
        for step in 0...4 {
            let paint = paints.register(
                [
                    PaintCommand(
                        kind: .rect, x: 0, y: 0, w: 64, h: 64,
                        color: step == 0 ? red : green)
                ], width: 64, height: 64)
            defer { paints.release(paint) }
            let shadow = LayerShadow(
                offsetX: step < 2 ? 96 : 192, blurRadius: 8, color: step >= 3 ? red : blue)
            var transaction = Transaction(contextId: compositorContextId)
            if step == 0 {
                var layer = LayerCreated(
                    nodeId: 1, kind: .container, position: Point2D(x: 32, y: 32),
                    anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 64, h: 64))
                layer.initialContent = .paint(paint)
                layer.visualStyle = VisualStyle(shadow: shadow)
                transaction.created = [layer]
                transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
            } else {
                var update = LayerPropertyUpdate(nodeId: 1)
                update.content = .paint(paint)
                update.shadow = .set(shadow)
                if step == 4 { update.transform = .scale(0.5, 0.5, 1) }
                transaction.propertyUpdates = [update]
            }
            guard case .success = store.ingest(transaction) else {
                throw VulkanLaneTestFailure.requirement("shadow transaction rejected")
            }
            var captured: WritebackFrame??
            try requireTrue(
                presenter.captureNextScannedOutFrame(outputID: output.id) {
                    captured = .some($0)
                }, "no writeback")
            let result = try show(output.id, of: store, on: presenter)
            let sample = try requireValue(result.telemetry, "no composition")
            // New paint beside a shadow that stays put leaves the shadow alone.
            if step == 1 { #expect(sample.damagePixelCount == 64 * 64) }
            serve { captured != nil }
            let image = try requireValue(captured ?? nil, "no shadow frame")
            if step == 4 {
                #expect(image.rgb(x: 48, y: 48) == 0x00FF00)
                #expect(image.rgb(x: 144, y: 48) == 0xFF0000)
                #expect(image.rgb(x: 256, y: 64) == 0)
                continue
            }
            #expect(image.rgb(x: 64, y: 64) == (step == 0 ? 0xFF0000 : 0x00FF00))
            #expect(image.rgb(x: 160, y: 64) == (step < 2 ? 0x0000FF : 0))
            let moved: UInt32 = step == 3 ? 0xFF0000 : 0x0000FF
            #expect(image.rgb(x: 256, y: 64) == (step < 2 ? 0 : moved))
        }
        await shutDown(presenter)
    }

    /// Each buffer the display scans out is a copy that takes only what its
    /// frame wrote. Two squares move at once, far apart, and every frame shows
    /// them where they are and nowhere they were.
    @Test func gpuDRM_aCopiedFrameKeepsWhatItsBufferAlreadyHeld() async throws {
        let (presenter, store, output) = try await virtualDisplay()
        let cell = 32
        let columns = Int(output.preferredMode.pixelWidth) / cell
        let rows = Int(output.preferredMode.pixelHeight) / cell
        func cells(_ step: Int) -> [(column: Int, row: Int)] {
            let first = (step * 5 % (columns / 2), step * 3 % rows)
            return [first, (columns - 1 - first.0, rows - 1 - first.1)]
        }
        for step in 0..<12 {
            var transaction = Transaction(contextId: compositorContextId)
            for (index, at) in cells(step).enumerated() {
                let id = UInt64(index + 1)
                let position = Point2D(x: Float(at.column * cell), y: Float(at.row * cell))
                if step == 0 {
                    var square = LayerCreated(
                        nodeId: id, kind: .container, position: position,
                        anchorPoint: Point2D(x: 0, y: 0),
                        bounds: Bounds(w: Float(cell), h: Float(cell)))
                    square.visualStyle = VisualStyle(backgroundColor: Color(1, 0, 0, 1))
                    transaction.created.append(square)
                    transaction.inserted.append(
                        LayerInserted(nodeId: id, parentId: 0, index: UInt32(index)))
                } else {
                    var move = LayerPropertyUpdate(nodeId: id)
                    move.position = position
                    transaction.propertyUpdates.append(move)
                }
            }
            guard case .success = store.ingest(transaction) else {
                throw VulkanLaneTestFailure.requirement("the scene change was rejected")
            }
            var captured: WritebackFrame??
            try requireTrue(
                presenter.captureNextScannedOutFrame(outputID: output.id) {
                    captured = .some($0)
                }, "no writeback")
            #expect(try show(output.id, of: store, on: presenter).outcome == .submitted)
            serve { captured != nil }
            let image = try requireValue(captured ?? nil, "frame \(step) was not written back")
            let squares = cells(step)
            var wrong: [String] = []
            for row in 0..<rows {
                for column in 0..<columns {
                    let isSquare = squares.contains { $0.column == column && $0.row == row }
                    let pixel = image.rgb(
                        x: UInt32(column * cell + cell / 2), y: UInt32(row * cell + cell / 2))
                    if pixel != (isSquare ? 0xFF0000 : 0) {
                        wrong.append("(\(column), \(row)): \(String(pixel, radix: 16))")
                    }
                }
            }
            #expect(wrong.isEmpty, "frame \(step) shows \(wrong)")
        }
        await shutDown(presenter)
    }

    @Test func gpuDRM_framesRenderedOnTheGPUScanOutOnAVirtualDisplay() async throws {
        let (presenter, store, output) = try await virtualDisplay()
        let id = output.id
        let width = Float(output.preferredMode.pixelWidth)
        let height = Float(output.preferredMode.pixelHeight)
        // A green output with a red square: two colors, placed, so a frame
        // that is blank, stale, offset, or swizzled does not match.
        var background = LayerCreated(
            nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: width, h: height))
        background.visualStyle = VisualStyle(backgroundColor: Color(0, 1, 0, 1))
        var square = LayerCreated(
            nodeId: 2, kind: .container, position: Point2D(x: 100, y: 120),
            anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 64, h: 64))
        square.visualStyle = VisualStyle(backgroundColor: Color(1, 0, 0, 1))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [background, square]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
        ]
        guard case .success = store.ingest(transaction) else {
            throw VulkanLaneTestFailure.requirement("the scene was rejected")
        }

        // The output scans out a first frame, then a capture rides a later
        // flip, as a capture of a running output does.
        var presented = 0
        presenter.onOutputFlipped = { _ in presented += 1 }
        let first = try show(id, of: store, on: presenter)
        try #require(first.outcome == .submitted, "the first frame did not submit")
        serve { presented > 0 }
        try requireTrue(presented == 1, "the first frame never flipped")

        // Reject two recordings before the next real commit. Both must
        // get the spare slot, including its copy's destination.
        let generation = try requireValue(presenter.outputs[id], "missing binding").generation
        let cancel: @Sendable (ScanoutRenderer) throws -> UInt32 = { frames in
            _ = try requireValue(frames.acquireTarget(id), "no spare target")
            defer { frames.discardAcquiredTarget(id) }
            let frame = try requireValue(frames.swapchains[id]?.recording, "no recording")
            return frame.reservation.buffer.fbId
        }
        let spare = try await presenter.onRenderer(cancel)
        #expect(try await presenter.onRenderer(cancel) == spare)

        // Locking and unlocking before recording must still revoke the
        // earlier plan, even when the final filter looks identical. The store
        // has room for a few publications at a time, so none outlives its use.
        do {
            let published = try requireValue(store.publishScene(), "no room for the scene")
            let locked = try requireValue(
                store.publishScene(lockComposition: [:], lockGeneration: 1),
                "no room for the locked scene")
            let reopened = try requireValue(
                store.publishScene(lockComposition: nil, lockGeneration: 2),
                "no room for the unlocked scene")
            let revoked = try await presenter.onRenderer { frames in
                let core = frames.renderer.core
                core.adopt(published)
                let plan = try requireValue(
                    core.prepareFrame(outputID: id, adopted: published, isWhole: true),
                    "no initial plan")
                core.adopt(locked)
                core.adopt(reopened)
                let target = try requireValue(
                    frames.acquireTarget(id), "no target for stale plan")
                defer { frames.discardAcquiredTarget(id) }
                return core.recordFrame(plan, target: target) == nil
            }
            #expect(revoked)
        }

        // Withdraw the binding's authority after the GPU work and its copy were
        // submitted.
        do {
            let current = try requireValue(store.publishScene(), "no room for the scene")
            let wanted = Self.request(for: id, generation)
            do {
                let offer = try await draw(wanted, of: current, on: presenter)
                let answer = try await commit(offer, on: presenter) {
                    $0.bindings[id]?.isStale = true
                }
                guard case .refused(let refusal) = answer else {
                    throw VulkanLaneTestFailure.requirement("a stale binding took a frame")
                }
                #expect(refusal.reason == "authorization")
                try await presenter.onDisplay { $0.bindings[id]?.isStale = false }
            }
            #expect(
                try await presenter.onRenderer { frames in
                    frames.renderer.waitForGpuIdle()
                    frames.retireCompletedFrames()
                    let swapchain = try requireValue(frames.swapchains[id], "missing buffers")
                    return swapchain.recording == nil && swapchain.undecided == nil
                })
            #expect(try await presenter.onRenderer(cancel) == spare)

            // There is no flip to retire such a frame. Even if the GPU has
            // already signaled, the renderer must observe completion first.
            #expect(
                try await presenter.onRenderer { frames in
                    do {
                        let drawing = frames.draw(wanted, of: current, colorAdjustment: .init())
                        frames.settle(
                            try requireValue(drawing.offer, "the renderer offered no frame"),
                            accepted: false)
                    }
                    let swapchain = try requireValue(frames.swapchains[id], "missing buffers")
                    guard swapchain.slots.reserve() == nil else { return false }
                    frames.renderer.waitForGpuIdle()
                    frames.retireCompletedFrames()
                    return try cancel(frames) == spare
                })
        }
        #expect(presented == 1)

        var captured: WritebackFrame??
        try requireTrue(
            presenter.captureNextScannedOutFrame(outputID: id) { captured = .some($0) },
            "the virtual display has no writeback connector")
        let captures = try show(id, of: store, on: presenter)
        try #require(captures.outcome == .submitted, "the frame did not submit")
        serve { captured != nil }
        let flipped = try requireValue(captured, "the frame never flipped")
        let frame = try requireValue(flipped, "the display controller wrote nothing back")
        #expect(
            frame.width == output.preferredMode.pixelWidth
                && frame.height == output.preferredMode.pixelHeight)
        #expect(frame.rgb(x: 10, y: 10) == 0x00FF00, "the background scans out green")
        #expect(
            frame.rgb(x: 132, y: 152) == 0xFF0000, "the square scans out red where it was drawn")
        #expect(frame.rgb(x: 99, y: 152) == 0x00FF00, "the square ends where it was drawn")
        #expect(frame.rgb(x: 132, y: 184) == 0x00FF00, "the square ends where it was drawn")

        try await checkComposedCursor(presenter, of: store, output: id)
        let (next, change) = try await replacement(of: id, on: presenter)
        let before = presented
        let buffers: @Sendable (ScanoutRenderer) -> UInt64? = { $0.swapchains[id]?.generation }
        let binding: @Sendable (DRMDisplayDevice) -> UInt64? = { $0.bindings[id]?.generation }
        #expect(await presenter.configure(change, testing: true) == .complete)
        #expect(presenter.outputs[id]?.generation == generation)
        #expect(try await presenter.onDisplay(binding) == generation)
        #expect(try await presenter.onRenderer(buffers) == generation)
        let applied = await presenter.configure(change, testing: false)
        try requireTrue(applied == .complete, "the staged modeset did not apply")
        presenter.commitTopology(generation: next, appliedOutputIDs: [id])
        let replaced = try requireValue(presenter.outputs[id], "the output lost its binding")
        #expect(replaced.generation != generation)
        #expect(try await presenter.onDisplay(binding) == replaced.generation)
        #expect(try await presenter.onRenderer(buffers) == replaced.generation)
        #expect(
            try await presenter.onDisplay { $0.bindings[id]?.drm.lifecycleState == .active })
        #expect(presented == before)
        #expect(await presenter.configure(change, testing: false) == .failed)
        #expect(try show(id, of: store, on: presenter).outcome == .submitted)
        await shutDown(presenter)
    }

    /// Discover the outputs anew and replace `id`'s binding with one like it.
    /// Returns the proposal's generation and the change.
    private func replacement(
        of id: UInt64, on presenter: DRMScanoutPresenter
    ) async throws -> (generation: UInt64, change: OutputDeviceChanges) {
        let proposed = await presenter.proposeTopology()
        let proposal = try requireValue(proposed, "no inventory")
        let output = try requireValue(
            proposal.outputs.first { $0.id == id }, "the display disappeared")
        var change = OutputDeviceChanges(generation: proposal.generation)
        change.replace = [.init(output, Self.attachment(of: output))]
        return (proposal.generation, change)
    }

    /// A frame for the binding `generation` of `id` that is drawn though the
    /// scene shows nothing new.
    private static func request(for id: UInt64, _ generation: UInt64) -> ScanoutFrameRequest {
        ScanoutFrameRequest(
            outputID: id, generation: generation, requestID: 2, targetNs: 0,
            cursor: CursorComposition(previous: nil, image: nil), wantsPresent: true,
            candidate: nil)
    }

    /// Draw `request`'s frame of `publication` without showing it.
    private func draw(
        _ request: ScanoutFrameRequest, of publication: ScenePublication,
        on presenter: DRMScanoutPresenter
    ) async throws -> ScanoutOffer {
        let drawing = try await presenter.onRenderer {
            $0.draw(request, of: publication, colorAdjustment: .init())
        }
        #expect(drawing.outcome == .offered)
        return try requireValue(drawing.offer, "the renderer offered no frame")
    }

    /// Retire the output and end both threads, so the device closes with the
    /// presenter and the next test can drive it.
    func shutDown(_ presenter: DRMScanoutPresenter) async {
        #expect(suspend(presenter) == .complete, "the virtual display's output did not retire")
        await presenter.end()
    }

    /// Pause `presenter`'s display and wait until it says that it did.
    private func suspend(_ presenter: DRMScanoutPresenter) -> RendererRetirementResult? {
        var result: RendererRetirementResult?
        presenter.suspend { result = $0 }
        serve { result != nil }
        return result
    }

    /// An output takes one frame at a time. One that comes to nothing lets
    /// the one refused meanwhile ask again; where nobody asked, nobody hears.
    @Test func gpuDRM_anOutputTakesOneFrameAtATime() async throws {
        let (presenter, store, output) = try await virtualDisplay()
        var flips = 0
        var ready = 0
        presenter.onOutputFlipped = { _ in flips += 1 }
        presenter.onOutputReady = { _, _ in ready += 1 }
        #expect(try show(output.id, of: store, on: presenter).outcome == .submitted)
        serve { flips == 1 }
        #expect(flips == 1)

        // The scene stays as it is, so a frame of it shows nothing new.
        ready = 0
        #expect(try show(output.id, of: store, on: presenter).outcome == .unchanged)
        #expect(ready == 0)
        var first: OutputRenderResult?
        var second: OutputRenderResult?
        try presenter.renderOutput(output.id, of: store) { first = $0 }
        try presenter.renderOutput(output.id, of: store) { second = $0 }
        #expect(first == nil)
        #expect(second?.outcome == .blocked, "the output took two frames")
        #expect(ready == 0)
        serve { ready > 0 }
        #expect(first?.outcome == .unchanged)
        #expect(ready == 1)

        // A frame's flip says that its output is ready, and its reply does not.
        var captured: WritebackFrame??
        try requireTrue(
            presenter.captureNextScannedOutFrame(outputID: output.id) { captured = .some($0) },
            "the virtual display has no writeback connector")
        ready = 0
        var readyAtReply: Int?
        try presenter.renderOutput(output.id, of: store) { result in
            #expect(result.outcome == .submitted)
            readyAtReply = ready
        }
        // The controller finishes writing the frame back after the flip.
        serve { captured != nil }
        #expect(readyAtReply == 0)
        #expect(flips == 2)
        #expect(ready == 1)
        await shutDown(presenter)
    }

    /// An output that waits for its flip takes no frame, and holds up none of
    /// another output's.
    @Test func gpuDRM_anOutputAwaitingItsFlipHoldsUpNoOther() async throws {
        let displayNode = try requireValue(
            ProcessInfo.processInfo.environment["NUCLEUS_TEST_DRM_DISPLAY_NODE"],
            "the lane provisions no virtual display")
        let (presenter, store) = try await makePresenter(on: [displayNode])
        let ids = try await attachOutputs(of: presenter).map(\.id)
        try #require(ids.count == 2, "the lane's display has no second output")
        var flips: [UInt64: ScanoutFlip] = [:]
        presenter.onOutputFlipped = { flips[$0.outputID] = $0 }
        var overlapped = false
        // Frames asked for right before a refresh flip one after the other, so
        // ask until two were outstanding together.
        for round in 0..<64 where !overlapped {
            flips = [:]
            var accepted: [UInt64: AcceptedOutputFrame] = [:]
            try Self.addSquare(UInt64(1_000 + round), to: store)
            for id in ids {
                try presenter.renderOutput(id, of: store) { accepted[id] = $0.accepted }
            }
            serve { flips.count == 2 }
            try requireTrue(accepted.count == 2 && flips.count == 2, "an output showed no frame")
            for id in ids {
                #expect(flips[id]?.submissionID == accepted[id]?.submissionID)
            }
            let lastAccepted = accepted.values.map(\.acceptedNs).max()
            // A receipt can follow both acceptances even if the kernel
            // already flipped one output. Require event times on both.
            guard flips.values.allSatisfy({ $0.time.isVblank }) else { continue }
            let firstFlipped = flips.values.map { $0.time.timestampNs }.min()
            overlapped = try #require(lastAccepted) < #require(firstFlipped)
        }
        #expect(overlapped, "one output took no frame while the other awaited its flip")
        await shutDown(presenter)
    }

    /// The display moves the cursor on its plane by itself. While the
    /// renderer is held with a frame to draw, every move the desktop
    /// authorizes flips the plane alone, one commit for each vblank. The
    /// frame then shows the newest cursor, and the plane commits nothing more
    /// for it.
    @Test func gpuDRM_theCursorMovesWhileTheRendererIsHeld() async throws {
        let (presenter, store, output) = try await virtualDisplay()
        let id = output.id
        var flips = 0
        var cursorFlips = 0
        presenter.onOutputFlipped = { _ in flips += 1 }
        presenter.onCursorFlipped = { flipped, _, _, _ in if flipped == id { cursorFlips += 1 } }
        func cursor(_ x: Int32) -> OutputCursor {
            OutputCursor(
                pixels: [0, 0, 255, 255], width: 1, height: 1, x: x, y: 0, generation: 1)
        }
        #expect(try show(id, of: store, on: presenter, cursor: cursor(0)).outcome == .submitted)
        serve { flips == 1 }

        let release = DispatchSemaphore(value: 0)
        presenter.renderer(at: 0).owner.post { _ in release.wait() }
        try Self.addSquare(1, to: store)
        var held: OutputRenderResult?
        try presenter.renderOutput(id, of: store, cursor: cursor(0)) { held = $0 }
        for step in 1...3 {
            let before = cursorFlips
            #expect(
                !presenter.authorizeCursor(
                    cursor(Int32(step) * 10), withFrame: false, outputID: id))
            serve { cursorFlips > before }
            #expect(cursorFlips == before + 1, "the cursor waited for the renderer")
        }
        #expect(held == nil && flips == 1)
        // A move of the cursor the frame waits behind.
        #expect(!presenter.authorizeCursor(cursor(40), withFrame: false, outputID: id))
        release.signal()
        serve { held != nil && flips == 2 }
        #expect(held?.outcome == .submitted)
        let settled = cursorFlips
        let end = ContinuousClock.now.advanced(by: .milliseconds(100))
        serve { ContinuousClock.now >= end }
        #expect(cursorFlips == settled, "the plane committed a cursor the frame showed")
        let shown = try await presenter.onDisplay { device in
            device.bindings[id].map { ($0.cursor.shown?.x, $0.cursor.due == nil) }
        }
        #expect(shown?.0 == 40 && shown?.1 == true)
        await shutDown(presenter)
    }

    /// Where nothing predicts a refresh, the cursor plane waits for the frame
    /// the desktop asked for with the cursor. A frame that turns out to show
    /// nothing new lets it go at once.
    @Test func gpuDRM_theCursorGoesAloneOnceItsFrameShowsNothingNew() async throws {
        let (presenter, store, output) = try await virtualDisplay()
        let id = output.id
        var flips = 0
        var cursorFlips = 0
        presenter.onOutputFlipped = { _ in flips += 1 }
        presenter.onCursorFlipped = { flipped, _, _, _ in if flipped == id { cursorFlips += 1 } }
        func cursor(_ x: Int32) -> OutputCursor {
            OutputCursor(
                pixels: [0, 0, 255, 255], width: 1, height: 1, x: x, y: 0, generation: 1)
        }
        #expect(try show(id, of: store, on: presenter, cursor: cursor(0)).outcome == .submitted)
        serve { flips == 1 }

        // A period far longer than the test keeps the wait from ending by itself.
        let waits = try await presenter.onDisplay { device in
            guard let binding = device.bindings[id], let shown = binding.cursor.authorized
            else { return false }
            binding.beginTimeline()
            binding.cursor.authorize(
                .init(plan: shown, withFrame: true), nowNs: rendererMonotonicNowNs(),
                refreshNs: 600_000_000_000)
            return true
        }
        #expect(waits)
        #expect(!presenter.authorizeCursor(cursor(10), withFrame: false, outputID: id))
        let due = try await presenter.onDisplay { $0.bindings[id]?.cursor.due != nil }
        #expect(due && cursorFlips == 0)

        #expect(try show(id, of: store, on: presenter, cursor: cursor(10)).outcome == .unchanged)
        serve { cursorFlips > 0 }
        #expect(cursorFlips == 1 && flips == 1)
        await shutDown(presenter)
    }

    enum FrameHold: CaseIterable, Sendable { case draw, lock, timestamp }

    /// The cursor moves on its plane while the GPU still draws the frame the
    /// display is to show. Every move flips the plane alone. Once the GPU
    /// finishes, the frame commits with the newest cursor, and the plane
    /// commits nothing more for it. A lock that hides the cursor meanwhile
    /// has the frame commit without it.
    @Test(arguments: FrameHold.allCases)
    func gpuDRM_theCursorMovesWhileTheGPUHoldsAFrame(hold: FrameHold) async throws {
        let locks = hold == .lock
        let (presenter, store, output) = try await virtualDisplay()
        let id = output.id
        var flips = 0
        var cursorFlips = 0
        presenter.onOutputFlipped = { _ in flips += 1 }
        presenter.onCursorFlipped = { flipped, _, _, _ in if flipped == id { cursorFlips += 1 } }
        func cursor(_ x: Int32) -> OutputCursor {
            OutputCursor(
                pixels: [0, 0, 255, 255], width: 1, height: 1, x: x, y: 0, generation: 1)
        }
        #expect(try show(id, of: store, on: presenter, cursor: cursor(0)).outcome == .submitted)
        serve { flips == 1 }

        // The display takes the frame and the fence that replaces its own in
        // one turn, before it looks at either.
        let work = try HeldFence()
        let taken = DispatchSemaphore(value: 0)
        let display = try requireValue(presenter.displays[0]?.display, "no display device is open")
        display.post { _ in taken.wait() }
        try Self.addSquare(1, to: store)
        var result: OutputRenderResult?
        try presenter.renderOutput(id, of: store, cursor: cursor(0)) { result = $0 }
        // The display hears of the frame from the renderer once it is drawn.
        while try await presenter.onRenderer({ $0.core.preparesFrame }) { sched_yield() }
        display.post { device in
            guard let binding = device.bindings[id], let waiting = binding.waiting,
                case .composed(let reservation, let drawn) = waiting.offer.image
            else { return }
            work.hold(drawn)
            let offer = waiting.offer
            binding.waiting = .init(
                offer: ScanoutOffer(
                    frame: offer.frame, generation: offer.generation, requestID: offer.requestID,
                    image: .composed(reservation, fence: work.fence),
                    planeColor: offer.planeColor, contributions: offer.contributions),
                commit: waiting.commit, earliestNs: hold == .timestamp ? .max : waiting.earliestNs,
                offeredNs: waiting.offeredNs, answer: waiting.answer)
        }
        taken.signal()

        for step in 1...3 {
            let before = cursorFlips
            #expect(
                !presenter.authorizeCursor(
                    cursor(Int32(step) * 10), withFrame: false, outputID: id))
            serve { cursorFlips > before }
            #expect(cursorFlips == before + 1, "the cursor waited for the GPU")
        }
        #expect(work.isHeld && result == nil && flips == 1)
        if hold == .timestamp {
            try work.release()
            // An unsatisfied time must leave the plane available after
            // drawing finishes. Retirement cancels the outstanding offer.
            let before = cursorFlips
            #expect(!presenter.authorizeCursor(cursor(40), withFrame: false, outputID: id))
            serve { cursorFlips > before }
            #expect(cursorFlips == before + 1 && result == nil && flips == 1)
            #expect(suspend(presenter) == .complete)
            serve { result != nil }
            #expect(result?.outcome == .rejected && flips == 1)
            #expect(try await presenter.onDisplay { $0.bindings.isEmpty })
            await presenter.end()
            return
        }
        #expect(!presenter.authorizeCursor(cursor(40), withFrame: false, outputID: id))
        if locks {
            #expect(!presenter.authorizeCursor(nil, withFrame: false, outputID: id))
        }
        try work.release()
        serve { result != nil && flips == 2 }
        #expect(result?.outcome == .submitted && flips == 2)
        let settled = cursorFlips
        let end = ContinuousClock.now.advanced(by: .milliseconds(100))
        serve { ContinuousClock.now >= end }
        #expect(cursorFlips == settled, "the plane committed a cursor the frame showed")
        let shown = try await presenter.onDisplay { device in
            device.bindings[id].map { ($0.cursor.shown?.x, $0.cursor.due == nil) }
        }
        #expect(shown?.0 == (locks ? nil : 40) && shown?.1 == true)
        await shutDown(presenter)
    }

    /// Drawing can outlast the binding it was for. The display neither shows
    /// such a frame nor lets it disturb the binding that replaced it.
    @Test func gpuDRM_aFrameForAReplacedBindingIsNotShown() async throws {
        let (presenter, store, output) = try await virtualDisplay()
        let id = output.id
        var flips: [ScanoutFlip] = []
        presenter.onOutputFlipped = { flips.append($0) }
        #expect(try show(id, of: store, on: presenter).outcome == .submitted)
        serve { flips.count == 1 }

        let outlived = try requireValue(presenter.outputs[id], "missing binding").generation
        let scene = try requireValue(store.publishScene(), "no room for the scene")
        let late = try await draw(Self.request(for: id, outlived), of: scene, on: presenter)
        let (next, change) = try await replacement(of: id, on: presenter)
        #expect(await presenter.configure(change, testing: false) == .complete)
        presenter.commitTopology(generation: next, appliedOutputIDs: [id])
        let current = try requireValue(presenter.outputs[id], "missing binding").generation
        #expect(current != outlived)

        var captured: WritebackFrame??
        try requireTrue(
            presenter.captureNextScannedOutFrame(outputID: id) { captured = .some($0) },
            "the virtual display has no writeback connector")
        guard case .refused(let refusal) = try await commit(late, on: presenter) else {
            throw VulkanLaneTestFailure.requirement("a frame for a replaced binding was shown")
        }
        #expect(refusal.reason == "binding")
        answers.deliver()
        #expect(captured == nil)

        let shown = try show(id, of: store, on: presenter)
        let accepted = try requireValue(shown.accepted, "the new binding's frame was refused")
        serve { captured != nil }
        #expect(flips.count == 2)
        #expect(flips.last?.submissionID == accepted.submissionID)
        #expect(flips.last?.outputGeneration == current)
        #expect((captured ?? nil) != nil)
        await shutDown(presenter)
    }

    /// The display takes a frame that was asked for before a change of its
    /// output, and the change waits for its flip.
    @Test func gpuDRM_aChangeWaitsForTheFrameAskedForBefore() async throws {
        let (presenter, store, output) = try await virtualDisplay()
        let id = output.id
        var flips: [ScanoutFlip] = []
        presenter.onOutputFlipped = { flips.append($0) }
        let generation = try requireValue(presenter.outputs[id], "missing binding").generation
        let (next, change) = try await replacement(of: id, on: presenter)
        var last: OutputRenderResult?
        try presenter.renderOutput(id, of: store) { last = $0 }
        var applied = await presenter.configure(change, testing: false)
        if applied == .draining {
            #expect(presenter.outputs[id]?.generation == generation)
            serve { flips.count == 1 }
            applied = await presenter.configure(change, testing: false)
        }
        #expect(applied == .complete)
        presenter.commitTopology(generation: next, appliedOutputIDs: [id])
        serve { flips.count == 1 }
        #expect(last?.outcome == .submitted)
        #expect(flips.map(\.outputGeneration) == [generation])
        #expect(presenter.outputs[id]?.pipeline == .idle)
        #expect(try show(id, of: store, on: presenter).outcome == .submitted)
        await shutDown(presenter)
    }

    /// Before a switch to another session the displays keep their last frame
    /// and take no other. When the switch does not come, they take the next.
    @Test func gpuDRM_displaysShowAgainAfterASwitchThatDidNotCome() async throws {
        let (presenter, store, output) = try await virtualDisplay()
        let id = output.id
        var flips = 0
        presenter.onOutputFlipped = { _ in flips += 1 }
        #expect(try show(id, of: store, on: presenter).outcome == .submitted)
        var cleared = false
        presenter.clearColor { cleared = true }
        serve { cleared }
        #expect(cleared)
        #expect(flips == 1, "the frame flipped before the colors were cleared")
        #expect(try show(id, of: store, on: presenter).outcome != .submitted)
        #expect(try await presenter.onDisplay { $0.bindings[id]?.drm.lifecycleState == .active })

        presenter.showAgain()
        #expect(try show(id, of: store, on: presenter).outcome == .submitted)
        serve { flips == 2 }
        #expect(flips == 2)
        await shutDown(presenter)
    }

    /// A pause takes no frame more, waits for the last one, and leaves the
    /// outputs dark. Afterwards they attach as new ones.
    @Test func gpuDRM_aPauseEndsWithTheLastFrameAndTheOutputsAttachAgain() async throws {
        let (presenter, store, output) = try await virtualDisplay()
        let id = output.id
        var flips = 0
        presenter.onOutputFlipped = { _ in flips += 1 }
        var last: OutputRenderResult?
        try presenter.renderOutput(id, of: store) { last = $0 }
        var paused: RendererRetirementResult?
        presenter.suspend { paused = $0 }
        #expect(paused == nil)
        var refused: OutputRenderResult?
        try presenter.renderOutput(id, of: store) { refused = $0 }
        #expect(refused?.outcome == .blocked)
        // The display took the last frame if it was drawn before the pause.
        // The pause does not wait for a slower one, which finds its display or
        // its buffers gone.
        serve { paused != nil && last != nil }
        #expect(paused == .complete)
        let outcome = try requireValue(last, "the last frame had no reply").outcome
        #expect([.submitted, .rejected, .failed(.unavailable)].contains(outcome))
        #expect(flips == (outcome == .submitted ? 1 : 0))
        #expect(presenter.outputs.isEmpty)
        #expect(try await presenter.onDisplay { $0.bindings.isEmpty })
        #expect(try await presenter.onRenderer { $0.swapchains.isEmpty })
        #expect(await presenter.proposeTopology() == nil)
        // A session that ends while it is paused has nothing left to wait for.
        #expect(suspend(presenter) == .complete)

        #expect(presenter.resumeSession())
        let again = try await attachOutput(of: presenter)
        #expect(again.id == id)
        #expect(!again.driven)
        let before = flips
        #expect(try show(id, of: store, on: presenter).outcome == .submitted)
        serve { flips > before }
        #expect(flips == before + 1)
        await shutDown(presenter)
    }

    /// One renderer draws for two display devices, the lane's virtual display
    /// and vkms's default device, each committing on a thread of its own: a
    /// device that holds its frame holds up none of the other's, a pause
    /// disables both devices' outputs together, and a resume restores both
    /// in one pass.
    @Test func gpuDRM_oneRendererDrivesTwoDisplayDevices() async throws {
        let laneNode = try requireValue(
            ProcessInfo.processInfo.environment["NUCLEUS_TEST_DRM_DISPLAY_NODE"],
            "the lane provisions no virtual display")
        let cards =
            (try? FileManager.default.contentsOfDirectory(
                atPath: "/sys/devices/faux/vkms/drm")) ?? []
        let card = try requireValue(
            cards.first { $0.hasPrefix("card") },
            "vkms has no default device; tools/session-testing/install loads it with one")
        let (presenter, store) = try await makePresenter(on: [laneNode, "/dev/dri/\(card)"])
        #expect(presenter.displays.mapValues(\.copiesFrames) == [0: true, 1: true])
        let outputs = try await attachOutputs(of: presenter)
        let lane = try requireValue(
            outputs.first { DeviceConnector(outputID: $0.id).device == 0 },
            "the lane's display attached no output")
        let other = try requireValue(
            outputs.first { DeviceConnector(outputID: $0.id).device == 1 },
            "vkms's default device attached no output")
        #expect(Set(outputs.map(\.id)).count == outputs.count)
        var flips: [UInt64: Int] = [:]
        presenter.onOutputFlipped = { flips[$0.outputID, default: 0] += 1 }
        // Each frame shows a square more.
        var squares: UInt64 = 0
        func change() throws {
            squares += 1
            try Self.addSquare(squares, to: store)
        }
        try change()
        for output in [lane, other] {
            #expect(try show(output.id, of: store, on: presenter).outcome == .submitted)
        }
        serve { flips[lane.id] == 1 && flips[other.id] == 1 }

        // The other device's thread holds its next frame, and the lane's
        // display goes on flipping.
        let release = DispatchSemaphore(value: 0)
        try requireValue(presenter.displays[1], "vkms's default device is not open").display.post {
            _ in release.wait()
        }
        var held: OutputRenderResult?
        try change()
        try presenter.renderOutput(other.id, of: store) { held = $0 }
        for _ in 0..<3 {
            let before = flips[lane.id] ?? 0
            try change()
            #expect(try show(lane.id, of: store, on: presenter).outcome == .submitted)
            serve { (flips[lane.id] ?? 0) > before }
        }
        #expect(flips[lane.id] == 4)
        #expect(held == nil, "the held display answered a frame")
        #expect(flips[other.id] == 1)
        release.signal()
        serve { held != nil && flips[other.id] == 2 }
        #expect(held?.outcome == .submitted)
        #expect(flips[other.id] == 2)

        // A pause disables both devices' outputs together.
        #expect(suspend(presenter) == .complete)
        #expect(presenter.outputs.isEmpty)
        for device in 0..<2 {
            #expect(try await presenter.onDisplay(device: device) { $0.bindings.isEmpty })
        }
        // A resume restores both in one pass.
        #expect(presenter.resumeSession())
        let again = try await attachOutputs(of: presenter)
        #expect(Set(again.map(\.id)) == Set(outputs.map(\.id)))
        #expect(again.allSatisfy { !$0.driven })
        for output in [lane, other] {
            let before = flips[output.id] ?? 0
            #expect(try show(output.id, of: store, on: presenter).outcome == .submitted)
            serve { (flips[output.id] ?? 0) > before }
        }
        await shutDown(presenter)
    }

    /// A translucent pointer distinguishes one blend from two and a
    /// cursor-free copy from a copy of the final scanout image.
    private func checkComposedCursor(
        _ presenter: DRMScanoutPresenter, of store: RetainedTreeStore, output: UInt64
    ) async throws {
        let plane = try requireValue(
            presenter.outputs[output]?.cursor.planeSize, "the virtual display has no cursor plane")
        let width = Int32(plane.width) + 1
        let pixel: [UInt8] = [0, 0, 128, 128]
        let pixels = Array(repeating: pixel, count: Int(width) * 8).flatMap { $0 }
        let image = OutputCursor(pixels: pixels, width: width, height: 8, x: 4, y: 4, generation: 1)
        var copies: [Bool: [UInt8]] = [:]
        let copied: @MainActor (Bool, [UInt8]?) -> Void = { copies[$0] = $1 }
        for draw in [false, true] {
            let accepted = try await presenter.onRenderer { [answers] frames in
                frames.renderer.requestFrameCopy(
                    draw ? 2 : 1,
                    FrameCopyRequest(
                        outputID: output,
                        source: FrameCopyRegion(x: 0, y: 0, width: 16, height: 16),
                        width: 16, height: 16, destination: .pixels,
                        cursor: draw ? image : nil)
                ) { outcome in
                    guard case .copied(let readback) = outcome else { return }
                    let bytes = readback?.bytes()
                    answers.add { copied(draw, bytes) }
                }
            }
            try requireTrue(accepted, "the frame copy was refused")
        }
        func scanout(_ cursor: OutputCursor?) throws -> WritebackFrame {
            var result: WritebackFrame??
            try requireTrue(
                presenter.captureNextScannedOutFrame(outputID: output) {
                    result = .some($0)
                }, "writeback unavailable")
            let shown = try show(output, of: store, on: presenter, cursor: cursor)
            try #require(shown.outcome == .submitted, "cursor did not submit")
            serve { result != nil && copies.count == 2 }
            return try requireValue(result ?? nil, "no cursor writeback")
        }
        let visible = try scanout(image)
        let offset = 4 * (16 * 6 + 6)
        let clean = try requireValue(copies[false], "no clean copy")
        let included = try requireValue(copies[true], "no cursor copy")
        #expect(Array(clean[offset...offset + 2]) == [0, 255, 0])
        let red = Int(included[offset + 2])
        let green = Int(included[offset + 1])
        #expect(red > 0 && green > 0 && abs(red - green) <= 3)
        let scan = visible.rgb(x: 6, y: 6)
        #expect(abs(Int((scan >> 16) & 255) - red) <= 3)
        #expect(abs(Int((scan >> 8) & 255) - green) <= 3)
        // The frame holds the cursor, so only another frame can take it away.
        #expect(presenter.authorizeCursor(nil, withFrame: false, outputID: output))
        let hidden = try scanout(nil)
        #expect(hidden.rgb(x: 6, y: 6) == 0x00FF00)
    }

    /// vkms's default device, whose planes carry color pipelines.
    private static func defaultDevice() throws -> String {
        let cards =
            (try? FileManager.default.contentsOfDirectory(
                atPath: "/sys/devices/faux/vkms/drm")) ?? []
        let card = try requireValue(
            cards.first { $0.hasPrefix("card") },
            "vkms has no default device; tools/session-testing/install loads it with one")
        return "/dev/dri/\(card)"
    }

    /// What `commit` puts on the output `id`, as its display writes it back.
    private func written(
        on id: UInt64, of presenter: DRMScanoutPresenter,
        by commit: @Sendable (DrmOutput, DrmAtomicOutputState.WritebackRequest) -> Int32
    ) async throws -> WritebackFrame {
        var written: WritebackFrame??
        let answer = OwedAnswer<WritebackFrame?>(answers, unanswered: nil) {
            written = .some($0)
        }
        let result = try await presenter.onDisplay { device in
            let binding = try requireValue(device.bindings[id], "the output did not bind")
            let capture = try requireValue(
                WritebackCapture.make(
                    id: 0, gbm: device.gbm, width: binding.drm.width,
                    height: binding.drm.height, answer: answer), "no writeback buffer")
            let result = commit(
                binding.drm,
                DrmAtomicOutputState.WritebackRequest(
                    framebufferID: capture.framebuffer.id,
                    outFencePointer: UInt64(UInt(bitPattern: unsafe capture.outFence))))
            if result == 0 { binding.committedCapture = capture }
            return result
        }
        try requireTrue(result == 0, "the kernel refused the commit: \(result)")
        serve { written != nil }
        return try requireValue(written ?? nil, "the frame was not written back")
    }

    /// A linear video buffer of the display device at `path`, as one a client
    /// attaches: columns of `samples`, side by side.
    private static func video(
        _ format: UInt32, width: Int, height: Int, samples: [YCbCrImageTests.Sample],
        on path: String, for table: GemHandleTable
    ) throws -> ClientFramebuffer {
        // The allocator keeps a handle of its own, so it gets its own file.
        let allocator = try requireValue(
            DrmDeviceLifetime(openingNode: path), "could not open \(path)")
        let bytesPerCode = format == DrmFourcc.p010 ? 2 : 1
        var handle: UInt32 = 0
        var pitch: UInt32 = 0
        var size: UInt64 = 0
        try requireTrue(
            unsafe drmModeCreateDumbBuffer(
                allocator.fileDescriptor, UInt32(width * bytesPerCode), UInt32(height * 3 / 2), 8,
                0, &handle, &pitch, &size) == 0, "no video memory")
        var descriptor: Int32 = -1
        let exported = unsafe drmPrimeHandleToFD(
            allocator.fileDescriptor, handle, UInt32(DRM_CLOEXEC | DRM_RDWR), &descriptor)
        _ = drmModeDestroyDumbBuffer(allocator.fileDescriptor, handle)
        try requireTrue(exported == 0, "could not export video memory")
        defer { close(descriptor) }
        let mapped = unsafe mmap(
            nil, Int(size), PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0)
        try requireTrue(unsafe mapped != MAP_FAILED, "could not map video memory")
        defer { unsafe munmap(mapped, Int(size)) }
        let bytes = unsafe UnsafeMutableRawBufferPointer(start: mapped, count: Int(size))
        for row in 0..<(height * 3 / 2) {
            for column in 0..<width {
                let sample = samples[column * samples.count / width]
                let code =
                    row < height ? sample.y : column.isMultiple(of: 2) ? sample.cb : sample.cr
                let offset = row * Int(pitch) + column * bytesPerCode
                if bytesPerCode == 2 {
                    unsafe bytes.storeBytes(
                        of: UInt16(code) << 8, toByteOffset: offset, as: UInt16.self)
                } else {
                    unsafe bytes[offset] = code
                }
            }
        }
        return try requireValue(
            ClientFramebuffer.retain(
                gemTable: table, fd: descriptor, width: UInt32(width), height: UInt32(height),
                format: format, modifier: drmFormatModLinear,
                planes: [
                    DmaBufPlane(offset: 0, rowPitch: UInt64(pitch)),
                    DmaBufPlane(offset: UInt64(pitch) * UInt64(height), rowPitch: UInt64(pitch)),
                ]), "could not keep the video's planes")
    }

    /// A plane without color pipelines shows a client's video in the colors
    /// composing it gives, for every encoding a client can declare.
    @Test(arguments: [DrmFourcc.nv12, DrmFourcc.p010])
    func gpuDRM_aPlaneDecodesVideoAsItsClientDeclares(_ format: UInt32) async throws {
        let path = try requireValue(
            ProcessInfo.processInfo.environment["NUCLEUS_TEST_DRM_DISPLAY_NODE"],
            "the lane provisions no virtual display")
        let (presenter, store) = try await makePresenter(on: [path])
        let output = try await attachOutput(of: presenter)
        let id = output.id
        let (width, height) = (
            Int(output.preferredMode.pixelWidth), Int(output.preferredMode.pixelHeight)
        )
        var first: WritebackFrame??
        try requireTrue(
            presenter.captureNextScannedOutFrame(outputID: id) { first = .some($0) },
            "the virtual display has no writeback connector")
        try #require(try show(id, of: store, on: presenter).outcome == .submitted)
        serve { first != nil }

        // No other buffer here has a handle in the test's own table.
        let (decoding, table) = try await presenter.onDisplay {
            let drm = try requireValue($0.bindings[id], "the output did not bind").drm
            return (
                try requireValue(drm.props.planeDecoding, "vkms's planes decode no video"),
                GemHandleTable(device: drm.device)
            )
        }
        let samples = YCbCrImageTests.patches
        let video = try Self.video(
            format, width: width, height: height, samples: samples, on: path, for: table)
        let framebuffer = video.framebufferId()
        try requireTrue(framebuffer != 0, "vkms takes no such framebuffer")
        for matrix in YCbCrEncoding.Matrix.allCases {
            for range in YCbCrEncoding.Range.allCases {
                let encoding = YCbCrEncoding(matrix: matrix, range: range)
                let content = try requireValue(
                    DrmVideo(format: format, encoding: encoding), "not video")
                let solution = try requireValue(
                    DrmPlaneColorSolution.decoding(
                        content, by: .properties(decoding), then: nil, on: nil),
                    "no plane decodes \(encoding)")
                let shown = try await written(on: id, of: presenter) { drm, writeback in
                    drm.commitScanout(
                        retaining: video, fbId: framebuffer, requestedVrr: false,
                        modeset: false, observe: false, requiresTest: true, writeback: writeback,
                        planeColor: solution)
                }
                for (index, sample) in samples.enumerated() {
                    let want = Array(
                        YCbCrImageTests.decoded(sample, format, encoding).reversed())
                    let x = (2 * index + 1) * width / (2 * samples.count)
                    let sent = Self.channels(shown.rgb(x: UInt32(x), y: UInt32(height / 2)))
                    #expect(
                        zip(sent, want).allSatisfy { abs($0 - $1) <= 2 },
                        "\(sample) as \(encoding) shows \(sent), not \(want)")
                }
            }
        }
        await shutDown(presenter)
    }

    /// vkms's default device, whose planes carry color pipelines, converts a
    /// frame on its primary plane as the final pass would: a frame of known
    /// sRGB colors, committed again with the solved night-light conversion,
    /// writes back the composed values within one code. The renderer gives
    /// the device eight-bit frames, too shallow for it to convert the
    /// renderer's compositions itself, so the test commits the solution.
    @Test func gpuDRM_aPlaneColorPipelineConvertsAsTheFinalPassDoes() async throws {
        let (presenter, store) = try await makePresenter(on: [Self.defaultDevice()])
        let output = try await attachOutput(of: presenter)
        let id = output.id
        let width = Float(output.preferredMode.pixelWidth)
        let height = Float(output.preferredMode.pixelHeight)
        let slotCount = try await presenter.onRenderer {
            try requireValue($0.swapchains[id], "the output has no buffers").slots.count
        }
        let pipelines = try await presenter.onDisplay {
            try requireValue(
                $0.bindings[id]?.drm.colorPipelines,
                "vkms's default device lists no color pipelines")
        }

        // White, an orange, and a dark blue: each channel high, middle, and low.
        let colors: [(Float, Float, Float)] = [(1, 1, 1), (0.88, 0.56, 0.19), (0.1, 0.2, 0.45)]
        var transaction = Transaction(contextId: compositorContextId)
        for (index, color) in colors.enumerated() {
            var layer = LayerCreated(
                nodeId: UInt64(index + 1), kind: .container,
                position: Point2D(x: Float(index) * width / 3, y: 0),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: width / 3, h: height))
            layer.visualStyle = VisualStyle(
                backgroundColor: Color(color.0, color.1, color.2, 1))
            transaction.created.append(layer)
            transaction.inserted.append(
                LayerInserted(nodeId: UInt64(index + 1), parentId: 0, index: UInt32(index)))
        }
        guard case .success = store.ingest(transaction) else {
            throw VulkanLaneTestFailure.requirement("the scene was rejected")
        }

        // Every slot of the ring holds the frame, read back unconverted.
        var plain: WritebackFrame?
        for _ in 0..<slotCount {
            var captured: WritebackFrame??
            try requireTrue(
                presenter.captureNextScannedOutFrame(outputID: id) { captured = .some($0) },
                "the virtual display has no writeback connector")
            let shown = try show(id, of: store, on: presenter)
            try #require(shown.outcome == .submitted, "the frame did not submit")
            serve { captured != nil }
            plain = try requireValue(captured ?? nil, "a frame was not written back")
        }

        // The same frame through the plane's pipeline, warmed by night light.
        let nightLight = OutputColorPipeline(
            color: .sRGBDefault, nightLightKelvin: 3000, targetBits: 8)
        let conversion = try requireValue(
            PlaneColorConversion(from: .sRGB, to: nightLight), "night light takes no plane")
        let solution = try requireValue(
            DrmColorSolver.solve(conversion, on: pipelines), "no pipeline takes night light")
        let overlaySolution = try await presenter.onDisplay {
            let overlay = try requireValue(
                $0.bindings[id]?.drm.overlayPlane, "vkms's default device has no overlay plane")
            return try requireValue(
                overlay.colorPipelines.flatMap { DrmColorSolver.solve(conversion, on: $0) },
                "no overlay pipeline takes night light")
        }
        let unconverted = try requireValue(plain, "no plain frame")
        // Part of every color, at no edge of one.
        let area = RegionRect(
            x: Int32(width / 9), y: Int32(height / 8), width: Int32(width * 7 / 9),
            height: Int32(height / 4))
        let slot = try await presenter.onRenderer {
            try requireValue(
                $0.swapchains[id]?.slots.reserve(), "no retired frame for conversion")
        }

        /// Commit the frame again, and check which of two rows of it, the
        /// first of them in `area`, the display converts.
        func check(
            _ planeColor: DrmPlaneColorSolution?, overlay: Bool, converts: (Bool, Bool)
        ) async throws {
            let shown = try await written(on: id, of: presenter) { drm, writeback in
                drm.commitScanout(
                    retaining: slot, fbId: slot.buffer.fbId, requestedVrr: false, modeset: false,
                    observe: false, writeback: writeback, planeColor: planeColor,
                    overlay: overlay
                        ? .init(
                            framebufferID: slot.buffer.fbId, area: area,
                            planeColor: overlaySolution) : nil)
            }
            for (y, isConverted) in [
                (UInt32(height / 4), converts.0), (UInt32(height * 3 / 4), converts.1),
            ] {
                for index in colors.indices {
                    let x = UInt32((Float(index) + 0.5) * width / 3)
                    let source = Self.channels(unconverted.rgb(x: x, y: y))
                    let composed = conversion.composed(
                        SIMD3(Double(source[0]), Double(source[1]), Double(source[2])) / 255)
                    let want =
                        isConverted
                        ? [composed.x, composed.y, composed.z].map { Int(($0 * 255).rounded()) }
                        : source
                    let sent = Self.channels(shown.rgb(x: x, y: y))
                    #expect(
                        zip(sent, want).allSatisfy { abs($0 - $1) <= 1 },
                        "row \(y) shows \(sent) for \(source), not \(want)")
                }
            }
        }
        // The overlay covers its own area alone, and goes with the next frame.
        try await check(nil, overlay: true, converts: (true, false))
        try await check(solution, overlay: false, converts: (true, true))

        // The kernel keeps the pipeline until something clears it.
        let (held, kept) = try await presenter.onDisplay { device in
            let drm = try requireValue(device.bindings[id], "the output did not bind").drm
            func pipeline() -> UInt64? {
                DrmProperties.findValue(
                    fd: drm.deviceFd, objectId: drm.planeId, kind: .plane, name: "COLOR_PIPELINE")
            }
            let held = pipeline()
            try requireTrue(
                DrmColorReset.clear(fd: drm.deviceFd) == 1, "the pipeline was not cleared")
            return (held, pipeline())
        }
        #expect(held == solution.pipeline)
        #expect(kept == 0)
        await shutDown(presenter)
    }

    private static func channels(_ rgb: UInt32) -> [Int] {
        [Int(rgb >> 16 & 0xFF), Int(rgb >> 8 & 0xFF), Int(rgb & 0xFF)]
    }
}
