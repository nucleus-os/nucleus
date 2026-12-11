import Foundation
import Glibc
import NucleusRenderModel
import NucleusTypes
import Testing

@testable import NucleusCompositorRendererLinux
@testable import NucleusRenderer

// The renderer draws on the GPU's render node and a virtual display on the
// test seat scans its frames out: the two are different devices, so each
// scanout buffer is a linear dma-buf the GPU renders and vkms imports. The
// display controller's writeback is the proof: it holds the pixels the CRTC
// composed, not what the renderer meant to draw.
@MainActor
@Suite(.serialized) struct VirtualDisplayTests {
    @Test func gpuDRM_framesRenderedOnTheGPUScanOutOnAVirtualDisplay() throws {
        let renderNode = try requireProvisionedDrmRenderNode()
        let displayNode = try requireValue(
            ProcessInfo.processInfo.environment["NUCLEUS_TEST_DRM_DISPLAY_NODE"],
            "the lane provisions no virtual display")
        let resourceHost = SwiftResourceHost()
        let renderer = try requireValue(
            CompositorRenderer.create(
                renderNode: renderNode, enableValidation: true,
                store: RetainedTreeStore(resourceHost: resourceHost),
                resourceHost: resourceHost, asyncRenderWakeSink: RendererTestWakeSink()),
            "no renderer on \(renderNode)")
        let displayFd = displayNode.withCString { unsafe open($0, O_RDWR | O_CLOEXEC) }
        try requireTrue(displayFd >= 0, "could not open \(displayNode)")
        let presenter = try DRMScanoutPresenter.create(
            renderer: renderer, renderPath: renderNode, displayFd: displayFd,
            displayPath: displayNode, close: { _ = Glibc.close($0) })
        #expect(presenter.scanoutAllocation.crossesDevices, "vkms is not the GPU's own display")

        let proposal = try requireValue(
            presenter.proposeConnectedOutputTopology(), "the virtual display proposed no topology")
        let output = try requireValue(proposal.outputs.first, "the virtual display has no output")
        let width = Float(output.preferredMode.pixelWidth)
        let height = Float(output.preferredMode.pixelHeight)
        try presenter.applyProposedOutput(
            output, mode: .listed(output.preferredMode), logicalX: 0, logicalY: 0,
            logicalWidth: Double(width),
            logicalHeight: Double(height), fractionalScale: 1, color: .sRGBDefault)
        presenter.commitProposedTopology(
            generation: proposal.generation, appliedOutputIDs: [output.id])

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
        guard case .success = renderer.store.ingest(transaction) else {
            throw VulkanLaneTestFailure.requirement("the scene was rejected")
        }

        // The output scans out a first frame, then a capture rides a later
        // flip, as a capture of a running output does.
        var presented = 0
        presenter.onOutputPresented = { _, _, _, _, _, _, _, _ in presented += 1 }
        try requireTrue(
            presenter.renderReadyOutputs(outputIDs: [output.id]), "the first frame did not submit")
        let firstDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while presented == 0, ContinuousClock.now < firstDeadline {
            presenter.handleDrmEvents()
            usleep(1_000)
        }
        try requireTrue(presented == 1, "the first frame never flipped")

        var captured: WritebackFrame??
        try requireTrue(
            presenter.captureNextScannedOutFrame(outputID: output.id) { captured = .some($0) },
            "the virtual display has no writeback connector")
        try requireTrue(
            presenter.renderReadyOutputs(outputIDs: [output.id]), "the frame did not submit")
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

        var retired = presenter.prepareShutdown()
        let shutdownDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while retired == .draining, ContinuousClock.now < shutdownDeadline {
            presenter.handleDrmEvents()
            usleep(1_000)
            retired = presenter.prepareShutdown()
        }
        #expect(retired == .complete, "the virtual display's output did not retire")
    }
}
