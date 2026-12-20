internal import NucleusRendering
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
    /// What the renderer says unasked, heard in `serve`.
    let answers = RenderAnswers(wake: {})

    func virtualDisplay() async throws -> (
        DRMScanoutPresenter, RetainedTreeStore, ConnectedOutput
    ) {
        let displayNode = try requireValue(
            ProcessInfo.processInfo.environment["NUCLEUS_TEST_DRM_DISPLAY_NODE"],
            "the lane provisions no virtual display")
        let (presenter, store) = try await makePresenter(on: displayNode)
        #expect(presenter.copiesFrames, "vkms is not the GPU's own display")
        return (presenter, store, try await attachOutput(of: presenter))
    }

    /// Present what a renderer draws, on a thread of its own, on the display
    /// device `displayNode`.
    private func makePresenter(
        on displayNode: String
    ) async throws -> (DRMScanoutPresenter, RetainedTreeStore) {
        let renderNode = try requireProvisionedDrmRenderNode()
        let resourceHost = SwiftResourceHost()
        let displayFd = displayNode.withCString { unsafe open($0, O_RDWR | O_CLOEXEC) }
        try requireTrue(displayFd >= 0, "could not open \(displayNode)")
        let presenter = try await DRMScanoutPresenter.create(
            renderPath: renderNode, enableValidation: true, resourceHost: resourceHost,
            asyncRenderWakeSink: RendererTestWakeSink(), answers: answers,
            displayPath: displayNode, displayFd: displayFd, close: { _ = Glibc.close($0) })
        return (presenter, RetainedTreeStore(resourceHost: resourceHost))
    }

    /// Hear the display's events and the renderer's answers until `done`, as
    /// the session's loop does.
    func serve(_ presenter: DRMScanoutPresenter, until done: () -> Bool) {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !done(), ContinuousClock.now < deadline {
            presenter.display.handleEvents()
            answers.deliver()
            usleep(1_000)
        }
    }

    /// Attach the device's first output at its preferred mode.
    private func attachOutput(of presenter: DRMScanoutPresenter) async throws -> ConnectedOutput {
        let display = presenter.display
        let proposal = try requireValue(
            display.proposeTopology(), "the virtual display proposed no topology")
        let output = try requireValue(proposal.outputs.first, "the virtual display has no output")
        try await presenter.attach(output, Self.attachment(of: output))
        display.commitTopology(generation: proposal.generation, appliedOutputIDs: [output.id])
        return output
    }

    /// `output` alone at its preferred mode, a point for each pixel.
    private static func attachment(of output: ConnectedOutput) -> OutputAttachment {
        OutputAttachment(
            mode: .listed(output.preferredMode), logicalX: 0, logicalY: 0,
            logicalWidth: Double(output.preferredMode.pixelWidth),
            logicalHeight: Double(output.preferredMode.pixelHeight),
            fractionalScale: 1, adaptiveSync: nil, color: .sRGBDefault)
    }

    @Test func gpuDRM_shadowReusePreservesDisplayedPixels() async throws {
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
                presenter.display.captureNextScannedOutFrame(outputID: output.id) {
                    captured = .some($0)
                }, "no writeback")
            let result = try await presenter.renderOutput(output.id, of: store)
            let sample = try requireValue(result.telemetry, "no composition")
            #expect(sample.shadowRepaintCount == (step == 0 || step == 3 ? 1 : 0))
            serve(presenter) { captured != nil }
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

    @Test func gpuDRM_framesRenderedOnTheGPUScanOutOnAVirtualDisplay() async throws {
        let (presenter, store, output) = try await virtualDisplay()
        let display = presenter.display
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
        let first = try await presenter.renderOutput(id, of: store)
        try #require(first.outcome == .submitted, "the first frame did not submit")
        serve(presenter) { presented > 0 }
        try requireTrue(presented == 1, "the first frame never flipped")

        // Reject two recordings before the next real commit. Both must
        // get the spare slot, including its PRIME destination.
        let binding = try requireValue(display.bindings[id], "missing binding")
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
                    core.planFrame(outputID: id, adopted: published, forceFullDamage: true),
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

        // Withdraw authority after the GPU and PRIME copy were submitted.
        do {
            let current = try requireValue(store.publishScene(), "no room for the scene")
            let request = try requireValue(
                display.beginFrame(outputID: id, requestID: 2, cursor: nil, candidate: nil),
                "the output takes no frame")
            let wanted = ScanoutFrameRequest(
                outputID: id, generation: request.generation, requestID: request.requestID,
                cursor: request.cursor, wantsPresent: true, candidate: nil)
            do {
                defer { display.finishFrame(request) }
                let drawing = try await presenter.onRenderer {
                    $0.draw(wanted, of: current, colorAdjustment: .init())
                }
                #expect(drawing.outcome == .offered)
                let offer = try requireValue(drawing.offer, "the renderer offered no frame")
                let active = display.state
                display.state = .pausing
                guard case .refused = display.show(offer) else {
                    throw VulkanLaneTestFailure.requirement("a paused display took a frame")
                }
                display.state = active
                presenter.renderer.post { $0.settle(offer, accepted: false) }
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
            display.captureNextScannedOutFrame(outputID: id) { captured = .some($0) },
            "the virtual display has no writeback connector")
        let captures = try await presenter.renderOutput(id, of: store)
        try #require(captures.outcome == .submitted, "the frame did not submit")
        serve(presenter) { captured != nil }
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
        let next = try requireValue(display.proposeTopology(), "no inventory")
        let replacement = try requireValue(next.outputs.first, "display disappeared")
        var change = OutputDeviceChanges(generation: next.generation)
        change.replace = [.init(replacement, Self.attachment(of: replacement))]
        let before = presented
        let buffers: @Sendable (ScanoutRenderer) -> UInt64? = { $0.swapchains[id]?.generation }
        #expect(await presenter.configure(change, testing: true) == .complete)
        #expect(display.bindings[id] === binding)
        #expect(try await presenter.onRenderer(buffers) == binding.generation)
        let applied = await presenter.configure(change, testing: false)
        try requireTrue(applied == .complete, "the staged modeset did not apply")
        display.commitTopology(generation: next.generation, appliedOutputIDs: [id])
        let replaced = try requireValue(display.bindings[id], "the output lost its binding")
        #expect(replaced !== binding)
        #expect(replaced.generation != binding.generation)
        #expect(try await presenter.onRenderer(buffers) == replaced.generation)
        #expect(replaced.drm.lifecycleState == .active)
        #expect(presented == before)
        #expect(await presenter.configure(change, testing: false) == .failed)
        #expect(try await presenter.renderOutput(id, of: store).outcome == .submitted)
        await shutDown(presenter)
    }

    /// Retire the output and end the renderer, so the device closes with the
    /// presenter and the next test can drive it.
    func shutDown(_ presenter: DRMScanoutPresenter) async {
        var retired = presenter.prepareShutdown()
        serve(presenter) {
            if retired == .draining { retired = presenter.prepareShutdown() }
            return retired != .draining
        }
        #expect(retired == .complete, "the virtual display's output did not retire")
        await presenter.end()
    }

    /// Drawing can outlast the binding it was for. The display neither shows
    /// such a frame nor lets it disturb the one drawn for the binding that
    /// replaced it, and a binding takes one frame at a time.
    @Test func gpuDRM_aFrameForAReplacedBindingIsNotShown() async throws {
        let (presenter, store, output) = try await virtualDisplay()
        let display = presenter.display
        var flips: [ScanoutFlip] = []
        var ready = 0
        presenter.onOutputFlipped = { flips.append($0) }
        presenter.onOutputReady = { _, _ in ready += 1 }
        func begin(_ requestID: UInt64) -> ScanoutFrameRequest? {
            display.beginFrame(
                outputID: output.id, requestID: requestID, cursor: nil, candidate: nil)
        }
        // The scene stays as it is, so each frame is drawn because it is asked
        // for.
        func draw(_ request: ScanoutFrameRequest) async throws -> ScanoutOffer {
            let publication = try requireValue(store.publishScene(), "no room for the scene")
            let wanted = ScanoutFrameRequest(
                outputID: request.outputID, generation: request.generation,
                requestID: request.requestID, cursor: request.cursor, wantsPresent: true,
                candidate: nil)
            let drawing = try await presenter.onRenderer {
                $0.draw(wanted, of: publication, colorAdjustment: .init())
            }
            #expect(drawing.outcome == .offered)
            return try requireValue(drawing.offer, "the renderer offered no frame")
        }
        #expect(try await presenter.renderOutput(output.id, of: store).outcome == .submitted)
        serve(presenter) { flips.count == 1 }
        #expect(flips.count == 1)

        // A frame that comes to nothing lets the one refused meanwhile ask
        // again; without one, nobody waits to hear of it.
        ready = 0
        let idle = try requireValue(begin(2), "the output takes no frame")
        display.finishFrame(idle)
        #expect(ready == 0)
        let first = try requireValue(begin(3), "the output takes no second frame")
        #expect(begin(4) == nil)
        #expect(ready == 0)
        display.finishFrame(first)
        #expect(ready == 1)

        // Replace the binding while its frame is drawn.
        let outlived = try requireValue(begin(5), "the output takes no frame")
        let late = try await draw(outlived)
        let next = try requireValue(display.proposeTopology(), "no inventory")
        let replacement = try requireValue(next.outputs.first, "display disappeared")
        var change = OutputDeviceChanges(generation: next.generation)
        change.replace = [.init(replacement, Self.attachment(of: replacement))]
        #expect(await presenter.configure(change, testing: false) == .complete)
        display.commitTopology(generation: next.generation, appliedOutputIDs: [output.id])

        var captured: WritebackFrame??
        try requireTrue(
            display.captureNextScannedOutFrame(outputID: output.id) { captured = .some($0) },
            "the virtual display has no writeback connector")
        let current = try requireValue(begin(6), "the new binding takes no frame")
        #expect(current.generation != outlived.generation)
        guard case .refused(let reason) = display.show(late) else {
            throw VulkanLaneTestFailure.requirement("a frame for a replaced binding was shown")
        }
        #expect(reason == "binding")
        presenter.renderer.post { $0.settle(late, accepted: false) }
        display.finishFrame(outlived)
        #expect(captured == nil)
        #expect(begin(7) == nil, "the new binding lost its frame")

        let offer = try await draw(current)
        guard case .accepted(let accepted) = display.show(offer) else {
            throw VulkanLaneTestFailure.requirement("the new binding's frame was refused")
        }
        presenter.renderer.post { $0.settle(offer, accepted: true) }
        ready = 0
        display.finishFrame(current)
        #expect(ready == 0, "a committed frame's flip says that its output is ready")
        // The controller finishes writing the frame back after the flip.
        serve(presenter) { flips.count == 2 && captured != nil }
        #expect(flips.count == 2)
        #expect(flips.last?.submissionID == accepted.submissionID)
        #expect(flips.last?.outputGeneration == current.generation)
        #expect(ready > 0)
        #expect((captured ?? nil) != nil)
        await shutDown(presenter)
    }

    /// A translucent pointer distinguishes one blend from two and a
    /// cursor-free copy from a copy of the final scanout image.
    private func checkComposedCursor(
        _ presenter: DRMScanoutPresenter, of store: RetainedTreeStore, output: UInt64
    ) async throws {
        let width = Int32(presenter.display.cursorPlaneSize.width) + 1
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
        func scanout(_ cursor: OutputCursor?) async throws -> WritebackFrame {
            var result: WritebackFrame??
            try requireTrue(
                presenter.display.captureNextScannedOutFrame(outputID: output) {
                    result = .some($0)
                }, "writeback unavailable")
            let shown = try await presenter.renderOutput(output, of: store, cursor: cursor)
            try #require(shown.outcome == .submitted, "cursor did not submit")
            serve(presenter) { result != nil && copies.count == 2 }
            return try requireValue(result ?? nil, "no cursor writeback")
        }
        let visible = try await scanout(image)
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
        #expect(!presenter.display.showsCursorOnPlane(nil, outputID: output))
        let hidden = try await scanout(nil)
        #expect(hidden.rgb(x: 6, y: 6) == 0x00FF00)
    }

    /// vkms's default device, whose planes carry color pipelines, converts a
    /// frame on its primary plane as the final pass would: a frame of known
    /// sRGB colors, committed again with the solved night-light conversion,
    /// writes back the composed values within one code. The renderer gives
    /// the device eight-bit frames, too shallow for it to convert the
    /// renderer's compositions itself, so the test commits the solution.
    @Test func gpuDRM_aPlaneColorPipelineConvertsAsTheFinalPassDoes() async throws {
        let cards =
            (try? FileManager.default.contentsOfDirectory(
                atPath: "/sys/devices/faux/vkms/drm")) ?? []
        let card = try requireValue(
            cards.first { $0.hasPrefix("card") },
            "vkms has no default device; tools/session-testing/install loads it with one")
        let (presenter, store) = try await makePresenter(on: "/dev/dri/\(card)")
        let display = presenter.display
        let output = try await attachOutput(of: presenter)
        let id = output.id
        let width = Float(output.preferredMode.pixelWidth)
        let height = Float(output.preferredMode.pixelHeight)
        let binding = try requireValue(display.bindings[id], "the output did not bind")
        let slotCount = try await presenter.onRenderer {
            try requireValue($0.swapchains[id], "the output has no buffers").slots.count
        }
        let pipelines = try requireValue(
            binding.drm.colorPipelines, "vkms's default device lists no color pipelines")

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
                display.captureNextScannedOutFrame(outputID: id) { captured = .some($0) },
                "the virtual display has no writeback connector")
            let shown = try await presenter.renderOutput(id, of: store)
            try #require(shown.outcome == .submitted, "the frame did not submit")
            serve(presenter) { captured != nil }
            plain = try requireValue(captured ?? nil, "a frame was not written back")
        }
        serve(presenter) { binding.drm.lifecycleState == .active }

        // The same frame through the plane's pipeline, warmed by night light.
        let nightLight = OutputColorPipeline(
            color: .sRGBDefault, nightLightKelvin: 3000, targetBits: 8)
        let conversion = try requireValue(
            PlaneColorConversion(from: .sRGB, to: nightLight), "night light takes no plane")
        let solution = try requireValue(
            DrmColorSolver.solve(conversion, on: pipelines), "no pipeline takes night light")
        var written: WritebackFrame??
        let capture = try requireValue(
            WritebackCapture.make(
                gbm: display.gbm, device: display.device, width: binding.drm.width,
                height: binding.drm.height
            ) { written = .some($0) }, "no writeback buffer")
        let slot = try await presenter.onRenderer {
            try requireValue(
                $0.swapchains[id]?.slots.reserve(), "no retired frame for conversion")
        }
        let result = binding.drm.commitScanout(
            retaining: slot, fbId: slot.buffer.fbId, requestedVrr: false, modeset: false,
            writeback: DrmAtomicOutputState.WritebackRequest(
                framebufferID: capture.framebuffer.id,
                outFencePointer: UInt64(UInt(bitPattern: unsafe capture.outFence))),
            planeColor: solution, authorized: { display.bindings[id] === binding })
        try requireTrue(result == 0, "the kernel refused the pipeline: \(result)")
        serve(presenter) { capture.finishIfWritten() }
        let converted = try requireValue(written ?? nil, "the converted frame was not written back")
        let unconverted = try requireValue(plain, "no plain frame")

        for (index, _) in colors.enumerated() {
            let x = UInt32((Float(index) + 0.5) * width / 3)
            let y = UInt32(height / 2)
            let source = Self.channels(unconverted.rgb(x: x, y: y))
            let expected = conversion.composed(
                SIMD3(Double(source[0]), Double(source[1]), Double(source[2])) / 255)
            let sent = Self.channels(converted.rgb(x: x, y: y))
            let want = [expected.x, expected.y, expected.z].map { Int(($0 * 255).rounded()) }
            #expect(
                zip(sent, want).allSatisfy { abs($0 - $1) <= 1 },
                "the plane sent \(sent) for \(source), the final pass \(want)")
        }

        serve(presenter) { binding.drm.lifecycleState == .active }
        await shutDown(presenter)
    }

    private static func channels(_ rgb: UInt32) -> [Int] {
        [Int(rgb >> 16 & 0xFF), Int(rgb >> 8 & 0xFF), Int(rgb & 0xFF)]
    }
}
