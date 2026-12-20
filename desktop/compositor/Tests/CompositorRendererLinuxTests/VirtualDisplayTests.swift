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
    func virtualDisplay() async throws -> (
        DRMScanoutPresenter, ScenePublisher<VulkanRenderGPU>, ConnectedOutput
    ) {
        let renderNode = try requireProvisionedDrmRenderNode()
        let displayNode = try requireValue(
            ProcessInfo.processInfo.environment["NUCLEUS_TEST_DRM_DISPLAY_NODE"],
            "the lane provisions no virtual display")
        let resourceHost = SwiftResourceHost()
        let renderer = try requireValue(
            CompositorRenderer.create(
                renderNode: renderNode, enableValidation: true,
                resourceHost: resourceHost, asyncRenderWakeSink: RendererTestWakeSink()),
            "no renderer on \(renderNode)")
        let scene = ScenePublisher(
            store: RetainedTreeStore(resourceHost: resourceHost), core: renderer.core,
            wake: RendererTestWakeSink())
        let displayFd = displayNode.withCString { unsafe open($0, O_RDWR | O_CLOEXEC) }
        try requireTrue(displayFd >= 0, "could not open \(displayNode)")
        let presenter = try DRMScanoutPresenter.create(
            renderer: renderer, renderPath: renderNode, displayFd: displayFd,
            displayPath: displayNode, close: { _ = Glibc.close($0) })
        #expect(presenter.frames.allocation.crossesDevices, "vkms is not the GPU's own display")
        return (presenter, scene, try await attachOutput(of: presenter))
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
        let (presenter, scene, output) = try await virtualDisplay()
        let store = scene.store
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
            let result = try presenter.renderOutput(output.id, of: scene)
            let sample = try requireValue(result.telemetry, "no composition")
            #expect(sample.shadowRepaintCount == (step == 0 || step == 3 ? 1 : 0))
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while captured == nil, ContinuousClock.now < deadline {
                presenter.handleDrmEvents()
                usleep(1_000)
            }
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
        #expect(presenter.prepareShutdown() == .complete)
    }

    @Test func gpuDRM_framesRenderedOnTheGPUScanOutOnAVirtualDisplay() async throws {
        let (presenter, scene, output) = try await virtualDisplay()
        let renderer = presenter.renderer
        let display = presenter.display
        let frames = presenter.frames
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
        guard case .success = scene.store.ingest(transaction) else {
            throw VulkanLaneTestFailure.requirement("the scene was rejected")
        }

        // The output scans out a first frame, then a capture rides a later
        // flip, as a capture of a running output does.
        var presented = 0
        presenter.onOutputFlipped = { _, _ in presented += 1 }
        try #require(
            try presenter.renderOutput(output.id, of: scene).outcome == .submitted,
            "the first frame did not submit")
        let firstDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while presented == 0, ContinuousClock.now < firstDeadline {
            presenter.handleDrmEvents()
            usleep(1_000)
        }
        try requireTrue(presented == 1, "the first frame never flipped")

        // Reject two recordings before the next real commit. Both must
        // get the spare slot, including its PRIME destination.
        let binding = try requireValue(display.bindings[output.id], "missing binding")
        let swapchain = try requireValue(frames.swapchains[output.id], "missing buffers")
        func cancel() throws -> UInt32 {
            _ = try requireValue(frames.acquireTarget(output.id), "no spare target")
            defer { frames.discardAcquiredTarget(output.id) }
            let frame = try requireValue(swapchain.recording, "no recording")
            return frame.reservation.buffer.fbId
        }
        let spare = try cancel()
        #expect(try cancel() == spare)

        // Locking and unlocking before recording must still revoke the
        // earlier plan, even when the final filter looks identical.
        let published = try requireValue(scene.publish(), "no room for the scene")
        let unlocked = try requireValue(
            renderer.core.planFrame(
                outputID: output.id, adopted: published, forceFullDamage: true), "no initial plan")
        for (generation, lock) in [(1, [:]), (2, nil)] as [(UInt64, [UInt64: Set<ContextID>]?)] {
            renderer.core.adopt(
                try requireValue(
                    scene.store.publishScene(lockComposition: lock, lockGeneration: generation),
                    "no room for the scene"))
        }
        let revoked = try requireValue(
            frames.acquireTarget(output.id), "no target for stale plan")
        #expect(renderer.core.recordFrame(unlocked, target: revoked) == nil)
        frames.discardAcquiredTarget(output.id)

        // Withdraw authority after the GPU and PRIME copy were submitted.
        // There is no flip to retire this frame. Even if the GPU has
        // already signaled, the renderer must observe completion first.
        let current = try requireValue(scene.publish(), "no room for the scene")
        do {
            let request = try requireValue(
                display.beginFrame(outputID: output.id, cursor: nil, candidate: nil),
                "the output takes no frame")
            defer { display.finishFrame(outputID: output.id) }
            let drawing = frames.draw(
                ScanoutFrameRequest(
                    outputID: request.outputID, cursor: request.cursor, wantsPresent: true,
                    candidate: nil),
                adopted: current)
            #expect(drawing.outcome == .offered)
            let offer = try requireValue(drawing.offer, "the renderer offered no frame")
            let active = display.state
            display.state = .pausing
            guard case .refused = display.show(offer) else {
                throw VulkanLaneTestFailure.requirement("a paused display took a frame")
            }
            display.state = active
            frames.settle(offer, accepted: false)
        }
        #expect(swapchain.recording == nil && swapchain.undecided == nil)
        #expect(swapchain.slots.reserve() == nil)
        renderer.waitForGpuIdle()
        presenter.handleDrmEvents()
        #expect(try cancel() == spare)
        #expect(presented == 1)

        var captured: WritebackFrame??
        try requireTrue(
            display.captureNextScannedOutFrame(outputID: output.id) { captured = .some($0) },
            "the virtual display has no writeback connector")
        try #require(
            try presenter.renderOutput(output.id, of: scene).outcome == .submitted,
            "the frame did not submit")
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while captured == nil, ContinuousClock.now < deadline {
            presenter.handleDrmEvents()
            usleep(1_000)
        }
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

        try checkComposedCursor(presenter, of: scene, output: output.id)
        let next = try requireValue(display.proposeTopology(), "no inventory")
        let replacement = try requireValue(next.outputs.first, "display disappeared")
        var change = OutputDeviceChanges(generation: next.generation)
        change.replace = [.init(replacement, Self.attachment(of: replacement))]
        let before = presented
        #expect(await presenter.configure(change, testing: true) == .complete)
        #expect(display.bindings[output.id] === binding)
        #expect(frames.swapchains[output.id] === swapchain)
        let applied = await presenter.configure(change, testing: false)
        try requireTrue(applied == .complete, "the staged modeset did not apply")
        display.commitTopology(generation: next.generation, appliedOutputIDs: [output.id])
        #expect(display.bindings[output.id] !== binding)
        #expect(frames.swapchains[output.id] !== swapchain)
        #expect(display.bindings[output.id]?.drm.lifecycleState == .active)
        #expect(presented == before)
        #expect(await presenter.configure(change, testing: false) == .failed)
        #expect(try presenter.renderOutput(output.id, of: scene).outcome == .submitted)

        var retired = presenter.prepareShutdown()
        let shutdownDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while retired == .draining, ContinuousClock.now < shutdownDeadline {
            presenter.handleDrmEvents()
            usleep(1_000)
            retired = presenter.prepareShutdown()
        }
        #expect(retired == .complete, "the virtual display's output did not retire")
    }

    /// A translucent pointer distinguishes one blend from two and a
    /// cursor-free copy from a copy of the final scanout image.
    private func checkComposedCursor(
        _ presenter: DRMScanoutPresenter, of scene: ScenePublisher<VulkanRenderGPU>,
        output: UInt64
    ) throws {
        let core = presenter.renderer.core
        let width = Int32(presenter.display.cursorPlaneSize.width) + 1
        let pixel: [UInt8] = [0, 0, 128, 128]
        let pixels = Array(repeating: pixel, count: Int(width) * 8).flatMap { $0 }
        let image = OutputCursor(pixels: pixels, width: width, height: 8, x: 4, y: 4, generation: 1)
        var copies: [Bool: [UInt8]] = [:]
        for draw in [false, true] {
            let source = FrameCopyRegion(x: 0, y: 0, width: 16, height: 16)
            try requireTrue(
                core.requestFrameCopy(
                    draw ? 2 : 1,
                    FrameCopyRequest(
                        outputID: output, source: source,
                        width: 16, height: 16, destination: .pixels,
                        cursor: draw ? image : nil)
                ) { event in
                    if case .copied(let readback) = event { copies[draw] = readback?.bytes() }
                }, "the frame copy was refused")
        }
        func scanout(_ cursor: OutputCursor?) throws -> WritebackFrame {
            var result: WritebackFrame??
            try requireTrue(
                presenter.display.captureNextScannedOutFrame(outputID: output) {
                    result = .some($0)
                }, "writeback unavailable")
            try #require(
                try presenter.renderOutput(output, of: scene, cursor: cursor).outcome == .submitted,
                "cursor did not submit")
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while (result == nil || copies.count < 2), ContinuousClock.now < deadline {
                presenter.handleDrmEvents()
                core.pollCaptureWork()
                usleep(1_000)
            }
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
        #expect(!presenter.display.showsCursorOnPlane(nil, outputID: output))
        let hidden = try scanout(nil)
        #expect(hidden.rgb(x: 6, y: 6) == 0x00FF00)
    }

    /// vkms's default device, whose planes carry color pipelines, converts a
    /// frame on its primary plane as the final pass would: a frame of known
    /// sRGB colors, committed again with the solved night-light conversion,
    /// writes back the composed values within one code. The renderer gives
    /// the device eight-bit frames, too shallow for it to convert the
    /// renderer's compositions itself, so the test commits the solution.
    @Test func gpuDRM_aPlaneColorPipelineConvertsAsTheFinalPassDoes() async throws {
        let renderNode = try requireProvisionedDrmRenderNode()
        let cards =
            (try? FileManager.default.contentsOfDirectory(
                atPath: "/sys/devices/faux/vkms/drm")) ?? []
        let card = try requireValue(
            cards.first { $0.hasPrefix("card") },
            "vkms has no default device; tools/session-testing/install loads it with one")
        let displayNode = "/dev/dri/\(card)"
        let resourceHost = SwiftResourceHost()
        let renderer = try requireValue(
            CompositorRenderer.create(
                renderNode: renderNode, enableValidation: true,
                resourceHost: resourceHost, asyncRenderWakeSink: RendererTestWakeSink()),
            "no renderer on \(renderNode)")
        let scene = ScenePublisher(
            store: RetainedTreeStore(resourceHost: resourceHost), core: renderer.core,
            wake: RendererTestWakeSink())
        let displayFd = displayNode.withCString { unsafe open($0, O_RDWR | O_CLOEXEC) }
        try requireTrue(displayFd >= 0, "could not open \(displayNode)")
        let presenter = try DRMScanoutPresenter.create(
            renderer: renderer, renderPath: renderNode, displayFd: displayFd,
            displayPath: displayNode, close: { _ = Glibc.close($0) })
        let display = presenter.display
        let output = try await attachOutput(of: presenter)
        let width = Float(output.preferredMode.pixelWidth)
        let height = Float(output.preferredMode.pixelHeight)
        let binding = try requireValue(display.bindings[output.id], "the output did not bind")
        let slots = try requireValue(
            presenter.frames.swapchains[output.id]?.slots, "the output has no buffers")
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
        guard case .success = scene.store.ingest(transaction) else {
            throw VulkanLaneTestFailure.requirement("the scene was rejected")
        }

        // Every slot of the ring holds the frame, read back unconverted.
        func drain(_ until: () -> Bool) {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while !until(), ContinuousClock.now < deadline {
                presenter.handleDrmEvents()
                usleep(1_000)
            }
        }
        var plain: WritebackFrame?
        for _ in 0..<slots.count {
            var captured: WritebackFrame??
            try requireTrue(
                display.captureNextScannedOutFrame(outputID: output.id) {
                    captured = .some($0)
                }, "the virtual display has no writeback connector")
            try #require(
                try presenter.renderOutput(output.id, of: scene).outcome == .submitted,
                "the frame did not submit")
            drain { captured != nil }
            plain = try requireValue(captured ?? nil, "a frame was not written back")
        }
        drain { binding.drm.lifecycleState == .active }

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
        let slot = try requireValue(slots.reserve(), "no retired frame for conversion")
        let result = binding.drm.commitScanout(
            retaining: slot, fbId: slot.buffer.fbId, requestedVrr: false, modeset: false,
            writeback: DrmAtomicOutputState.WritebackRequest(
                framebufferID: capture.framebuffer.id,
                outFencePointer: UInt64(UInt(bitPattern: unsafe capture.outFence))),
            planeColor: solution, authorized: { display.bindings[output.id] === binding })
        try requireTrue(result == 0, "the kernel refused the pipeline: \(result)")
        drain { capture.finishIfWritten() }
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

        drain { binding.drm.lifecycleState == .active }
        var retired = presenter.prepareShutdown()
        let shutdownDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while retired == .draining, ContinuousClock.now < shutdownDeadline {
            presenter.handleDrmEvents()
            usleep(1_000)
            retired = presenter.prepareShutdown()
        }
        #expect(retired == .complete, "the virtual display's output did not retire")
    }

    private static func channels(_ rgb: UInt32) -> [Int] {
        [Int(rgb >> 16 & 0xFF), Int(rgb >> 8 & 0xFF), Int(rgb & 0xFF)]
    }
}
