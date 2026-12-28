internal import DmaBufLayout
import Drm
import Gbm
import Glibc
import NucleusGraphics
internal import NucleusRendering
import RenderModel
import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import CompositionVulkan
@testable import FrameExecution
@testable import FramePlanning
@testable import RendererVulkan

/// Frames the native renderer draws with buffers that others hold in between:
/// a client's, a display's and those a capture is taken into.
@MainActor
@Suite struct NativeTargetTests {
    private static func arrow(_ x: Int32, _ y: Int32) -> OutputCursor {
        OutputCursor(
            pixels: [[UInt8]](repeating: [16, 96, 32, 128], count: 12 * 12).flatMap { $0 },
            width: 12, height: 12, x: x, y: y, generation: 1)
    }

    /// A buffer two users of it import apart, as two processes do: one draws
    /// into it, and the other samples it.
    @MainActor private final class LentBuffer {
        static let undrawn = ImageUse.lent(until: .colorAttachmentOutputBit)
        static let unread = ImageUse.lent(until: .fragmentShaderBit)

        let drawn: CompositionImage
        let sampled: CompositionImage

        init(_ frames: NativeFrames, _ gbm: GbmDevice, side: UInt32, modifiers: [UInt64]) throws {
            let buffer = try requireValue(
                GbmRenderTarget(
                    device: frames.gpu, gbm: gbm, width: side, height: side,
                    drmFormat: DrmFourcc.argb8888, modifiers: modifiers), "no buffer")
            guard
                let imported = importDmaBufImage(
                    device: frames.gpu,
                    descriptor: DmaBufImageDescriptor(
                        fd: dup(buffer.fileDescriptor), width: side, height: side,
                        drmFormat: buffer.drmFormat, modifier: buffer.modifier,
                        planes: buffer.planes, use: .sampled))
            else { throw VulkanLaneTestFailure.requirement("the buffer did not import") }
            let image = VkOwnedImageBox(consuming: imported)
            drawn = try frames.composer.adopt(
                buffer.copySource.borrowed, of: buffer, width: Int32(side), height: Int32(side),
                format: VK_FORMAT_B8G8R8A8_UNORM, use: .untouched, home: Self.undrawn,
                isSampled: false)
            sampled = try frames.composer.adopt(
                image.borrowed, of: image, width: Int32(side), height: Int32(side),
                format: VK_FORMAT_B8G8R8A8_UNORM, use: Self.unread, home: Self.unread,
                isSampled: true)
        }
    }

    /// The signal for one submission, and the fence it leaves.
    private func signal(
        _ gpu: VulkanDeviceLifetime
    ) throws -> (point: Composer.SemaphorePoint, fence: () throws -> Int32) {
        let done = try requireValue(RenderCompletionSemaphore(device: gpu), "no semaphore")
        return (
            .init(done.semaphore.handle, stages: .allCommandsBit, of: done),
            { try requireValue(done.exportSyncFile(), "the fence did not export") }
        )
    }

    /// A client draws into a buffer and passes its fence along. A frame waits
    /// for that, samples the buffer, draws only what changed into a buffer that
    /// comes back from the display, and passes on a fence of its own. A frame
    /// that is refused leaves the client's fence for the next, and buffers of
    /// another size replace those that a frame may still draw into.
    @Test func gpuDRM_buffersKeepTheirPixelsAsTheyChangeHands() throws {
        let path = try requireProvisionedDrmRenderNode()
        let node = try requireValue(DrmDeviceLifetime(openingNode: path), "no render node")
        let gbm = try requireValue(GbmDevice(node), "no GBM device")
        let identity = try ScanoutBufferTests.renderNodeIdentity(node.fileDescriptor)
        try unsafe withRequiredVulkanGraphite(
            presentation: .dmaBuf, applicationName: "Native buffers", labelPasses: true,
            queueFamilyQualification: { getProperties, physical, _ in
                unsafe ScanoutBufferTests.physicalDevice(
                    physical, belongsToRenderNode: identity, getProperties: getProperties)
            }
        ) { gpu, context, recorder in
            let report = try requireValue(gpu.instance.validation, "no Vulkan validation")
            let frames = try unsafe NativeFrames(
                gpu, context, recorder, showing: RepairPixelTests.scene(),
                side: RepairPixelTests.side, scale: 1.25)
            try frames.edit(RepairPixelTests.show(false))
            let sampled = Set(gpu.dmaBufFormats(.sampled))
            let modifiers = gpu.dmaBufFormats(.renderTarget)
                .filter { $0.format == DrmFourcc.argb8888 && sampled.contains($0) }.map(\.modifier)
            @MainActor
            func buffers(_ count: Int, _ side: UInt32) throws -> [LentBuffer] {
                try (0..<count).map { _ in
                    try LentBuffer(frames, gbm, side: side, modifiers: modifiers)
                }
            }
            let attached = try buffers(2, 16)
            // Two that the display shows in turn, and one for captures.
            var screens = try buffers(3, RepairPixelTests.side)
            var history = FinalPassHistory()
            var random = RepairPixelTests.Random(state: 5)
            var client = RepairPixelTests.ClientImage()
            // The size each layer was given last, which its damage is said at.
            var sizes: [UInt64: Bounds] = [:]
            var repaired = 0
            for step in 0..<18 {
                let isCommitted = step.isMultiple(of: 3)
                if step > 0 {
                    let edit =
                        isCommitted
                        ? RepairPixelTests.editCells(&client, sizes: sizes, step: step, &random)
                        : RepairPixelTests.edit(
                            step, &random, absent: RepairPixelTests.backdrops, scalesMasks: true)
                    for update in edit.propertyUpdates {
                        if let bounds = update.bounds { sizes[update.nodeId] = bounds }
                    }
                    try frames.edit(edit)
                }
                if step == 9 {
                    frames.resize(to: 200)
                    screens = try buffers(3, 200)
                    history = FinalPassHistory()
                }
                if isCommitted {
                    let buffer = attached[step / 3 % 2]
                    let drawn = try signal(gpu)
                    try frames.draw(
                        frames.composer.makeImage(
                            width: 16, height: 16, format: VK_FORMAT_R8G8B8A8_UNORM,
                            pixels: client.rgba), into: buffer.drawn, signals: [drawn.point])
                    let fence = try drawn.fence()
                    let acquire = try requireValue(
                        ClientAcquireSemaphore(device: gpu, consumingSyncFd: fence),
                        "the client's fence did not import")
                    frames.commit(
                        buffer.sampled,
                        acquire: .init(
                            acquire.semaphore, stages: .fragmentShaderBit, of: acquire))
                }

                let screen = screens[step % 2]
                let captured = screens[2]
                let cursor = Self.arrow(Int32(random.next(140)), Int32(random.next(140)))
                let drawn = try signal(gpu)
                if step == 7 {
                    // An image that no frame can sample stops this one late.
                    let shown = attached[0].sampled
                    frames.commit(
                        try frames.composer.adopt(
                            shown.image, of: shown.owner, width: shown.width,
                            height: shown.height, format: shown.format, use: shown.use,
                            isSampled: false))
                    let before = screen.drawn.use
                    #expect(throws: FrameRenderer.Failure.device(.missingImage)) {
                        try frames.render(
                            frames.prepare(isWhole: true), into: screen.drawn, history: history,
                            signals: [drawn.point])
                    }
                    #expect(screen.drawn.use == before)
                    frames.commit(shown)
                }
                let rendered = try frames.render(
                    frames.prepare(cursor: cursor, isCopied: true), into: screen.drawn,
                    history: history,
                    copies: [
                        .init(
                            .init(
                                id: 1, source: frames.output, width: frames.output.width,
                                height: frames.output.height), into: captured.drawn)
                    ], signals: [drawn.point], named: step == 3 ? "native-lent-buffers" : nil,
                    reading: { $0 === screen.drawn ? screen.sampled : captured.sampled })
                // Each buffer goes back, and one whose pixels are kept is taken
                // first. No pixel shows that on a device that needs neither.
                let keptPixels = rendered.clients.sampled.count + (rendered.written == nil ? 0 : 1)
                #expect(
                    frames.counted["handovers"]
                        == rendered.clients.sampled.count + 2 + keptPixels, "step \(step)")
                #expect(rendered.clients.acquired == (isCommitted ? [5] : []))
                // The submission consumed it.
                frames.inputs.acquires = [:]
                if rendered.written != nil { repaired += 1 }
                frames.answer()
                #expect(screen.drawn.use == LentBuffer.undrawn)
                #expect(captured.drawn.use == LentBuffer.undrawn)
                #expect(attached.allSatisfy { $0.sampled.use == LentBuffer.unread })

                let fence = try drawn.fence()
                var readable = pollfd(fd: fence, events: Int16(POLLIN), revents: 0)
                #expect(unsafe poll(&readable, 1, 5_000) == 1, "the frame never completed")
                close(fence)
                let name = "step \(step)"
                guard
                    try frames.compare(
                        screen.sampled, frames.redraw(with: cursor), "\(name), shown"),
                    try frames.compare(captured.sampled, frames.redraw(), "\(name), captured")
                else { return }
            }
            #expect(repaired > 5, "only \(repaired) frames kept what a buffer held")
            #expect(report.errorCount == 0)
        }
    }
}
