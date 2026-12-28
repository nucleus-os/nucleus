#if os(Linux) || os(Android)
package import CompositionVulkan
package import FrameExecution
import FramePlanning
import NucleusGraphics
package import Renderer
package import RendererVulkan
import SkiaGraphiteBridge
import Vulkan
import VulkanC

/// Draws a render core's frames on Vulkan itself. Graphite draws what they
/// sample: paintings and pictures. Both keep their images within the one bound
/// of the core's `FrameDriver`.
@safe package final class VulkanFrameComposer: FrameComposer {
    package typealias Target = VulkanFrameTarget

    private let gpu: VulkanRenderGPU
    private let driver: FrameDriver
    private let painter: GraphitePainter
    private let renderer: FrameRenderer
    /// The submissions Graphite and the composer both made as one serial, the
    /// paintings and the frame, that the composer has not seen complete.
    private var shared: [UInt64] = []
    /// How much of its pipelines an earlier run had stored.
    private let cachedBytes: Int

    /// The formats that windows' images have, besides those that frames are
    /// composed in.
    #if os(Android)
    private static let windowFormats = [VK_FORMAT_R8G8B8A8_UNORM]
    #else
    private static let windowFormats: [VkFormat] = []
    #endif

    /// Nil when the device lacks something it needs.
    package init?(_ gpu: VulkanRenderGPU, _ driver: FrameDriver) {
        self.gpu = gpu
        self.driver = driver
        painter = GraphitePainter(driver, on: gpu.device)
        let cached = gpu.pipelineCache?.composerPipelines(for: gpu.deviceIdentity) ?? []
        cachedBytes = cached.count
        guard
            let renderer = try? FrameRenderer(
                gpu.device, painter: painter, storage: driver.storage, cachedPipelines: cached)
        else { return nil }
        renderer.composer.timesPasses = driver.timesPasses
        self.renderer = renderer
    }

    package var kept: any FrameKeeper { renderer.stores }

    /// What it asked of the device since the start.
    package var work: Composer.Work { renderer.composer.work }

    package func warmup() -> @Sendable () -> Int {
        #if os(Linux)
        // A scanout preference may arrive after the first frame. The window
        // host accepts SDR with either curve and encodes it into ARGB8888.
        var windows = renderer.preparation(for: Self.windowFormats)
        windows.includeConversion(.sRGB, hasRamp: false, into: VK_FORMAT_B8G8R8A8_UNORM)
        windows.includeConversion(.gamma, hasRamp: false, into: VK_FORMAT_B8G8R8A8_UNORM)
        let preparation = windows
        #else
        let preparation = renderer.preparation(for: Self.windowFormats)
        #endif
        let (cache, device, cachedBytes) = (gpu.pipelineCache, gpu.deviceIdentity, cachedBytes)
        return {
            let count = preparation.run()
            // A driver only ever adds to what it was given.
            let made = preparation.cacheData()
            if made.count != cachedBytes { cache?.storeComposerPipelines(made, for: device) }
            return count
        }
    }

    // MARK: - Pictures

    package func upload(_ raster: nucleus.skia.RasterImage) -> MadeImage<SampledImage> {
        // Only Graphite applies a gain map.
        guard !raster.hasGainmap() else {
            return unsafe driver.recorder.texture(of: raster).map { unsafe SampledImage($0) }
        }
        return renderer.makePicture(
            width: raster.width(), height: raster.height(),
            // As it was decoded, so that nothing converts its pixels.
            format: raster.isExtendedRange()
                ? VK_FORMAT_R16G16B16A16_SFLOAT : VK_FORMAT_R8G8B8A8_UNORM
        ) { image throws(CompositionError) in try painter.upload(raster, into: image) }
    }

    // MARK: - Frames

    package func render(
        _ frame: PreparedFrame, as serial: UInt64, into target: VulkanFrameTarget,
        history: FinalPassHistory.Target?, showing source: any ComposerSource
    ) throws(ComposerFailure) -> DrawnFrame {
        let clock = ContinuousClock()
        let started = clock.now
        let output = frame.outputID
        painter.sources = driver.paintSources(of: frame.content)
        painter.findPicture = { [unowned source] in source.picture($0, outputID: output) }
        defer {
            painter.sources = PaintSources()
            painter.findPicture = { _ in nil }
        }
        let shortages = driver.storage.shortages
        let drawn: FrameRenderer.Rendered
        do throws(FrameRenderer.Failure) {
            drawn = try renderer.render(
                frame, as: serial, into: try display(target), history: history,
                isTimed: target.measureGPU, inputs: Inputs(self, source, output: output))
        } catch {
            throw failure(error, of: serial, isShort: driver.storage.shortages != shortages)
        }
        if painter.submitted == serial { shared.append(serial) }
        gpu.composerDidAcquire(drawn.clients.acquired, at: serial)
        var timings = drawn.timings
        timings.planNs = frame.planNs
        timings.damageNs = frame.damageNs
        timings.resourceSummaryNs = frame.plan.resourceSummaryConstructionNs
        timings.totalNs = UInt64(max(0, (clock.now - started) / .nanoseconds(1)))
        return DrawnFrame(
            scene: drawn.scene, graph: drawn.graph, clients: drawn.clients,
            written: drawn.written, failedCopies: drawn.failedCopies, timings: timings,
            attachments: driver.timesPasses ? drawn.attachments : nil,
            compiledPipelines: renderer.composer.takeLatePipelines())
    }

    private func failure(
        _ failure: FrameRenderer.Failure, of serial: UInt64, isShort: Bool
    ) -> ComposerFailure {
        let reason: ComposerFailure.Reason =
            switch failure {
            case .unavailable: isShort ? .exhausted : .outdated
            case .unsupported(let content): .unsupported(content.what)
            case .refused(let refusal): .unsupported("\(refusal)")
            case .device(let error): .device("\(error)")
            }
        return ComposerFailure(
            reason, isPainted: painter.submitted == serial,
            isContextUsable: failure != .device(.painterFailed))
    }

    // MARK: - What others share with it

    /// What this composer knows an image that others use too as.
    private final class Adopted {
        let image: CompositionImage
        let home: ImageUse
        /// Another composer has to adopt the image anew.
        weak var composer: Composer?

        init(_ image: CompositionImage, home: ImageUse, by composer: Composer) {
            self.image = image
            self.home = home
            self.composer = composer
        }
    }

    /// `shared` as frames draw into it, or sample it if `isSampled`. `use` was
    /// its last use until now, and every frame leaves it for `home`.
    /// `conversion` is how one of luma and chroma is read, which its client can
    /// declare anew.
    private func adopt(
        _ shared: SharedImage, use: ImageUse, home: ImageUse, isSampled: Bool,
        conversion: VulkanYCbCrConversion? = nil
    ) throws(CompositionError) -> CompositionImage {
        let composer = renderer.composer
        if let known = shared.composed as? Adopted, known.composer === composer,
            known.home == home, known.image.conversion == conversion
        {
            return known.image
        }
        let image = try composer.adopt(
            shared.image, of: shared.owner, width: shared.width, height: shared.height,
            format: shared.format, use: use, home: home, isSampled: isSampled,
            ignoresAlpha: shared.ignoresAlpha, conversion: conversion)
        shared.composed = Adopted(image, home: home, by: composer)
        return image
    }

    /// Where a window's frame goes: a swapchain's image, a buffer that its
    /// compositor takes, or one that a copy then reads on this queue.
    private func display(
        _ target: VulkanFrameTarget
    ) throws(FrameRenderer.Failure) -> FrameRenderer.Target {
        guard target.belongs(to: gpu.device), let backing = target.backing
        else { throw .unsupported(UnsupportedContent("into \(target.kind)")) }
        // What the frame draws waits until the image is free.
        let drawing: VK.PipelineStageFlags2 = .colorAttachmentOutputBit
        let home: ImageUse =
            switch target.kind {
            case .swapchainColor: .presented(until: drawing)
            case .copySource:
                ImageUse(
                    layout: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, stages: .copyBit,
                    access: .transferReadBit)
            case .clientBackingStore, .drmScanout, .offscreen: .lent(until: drawing)
            }
        var last = home
        last.layout = target.initialLayout
        do throws(CompositionError) {
            let image = try adopt(backing.image, use: last, home: home, isSampled: false)
            return FrameRenderer.Target(
                image,
                waits: target.waitSemaphore.map { [.init($0.handle, stages: drawing, of: backing)] }
                    ?? [],
                signals: target.signalSemaphore.map {
                    [.init($0.handle, stages: .allCommandsBit, of: backing)]
                } ?? [])
        } catch { throw error == .outOfMemory ? .unavailable : .device(error) }
    }

    /// Finds the clients' images and the pictures of one frame.
    private final class Inputs: FrameInputs {
        private let composer: VulkanFrameComposer
        private let source: any ComposerSource
        private let output: UInt64

        init(_ composer: VulkanFrameComposer, _ source: any ComposerSource, output: UInt64) {
            self.composer = composer
            self.source = source
            self.output = output
        }

        func image(
            of content: FrameComposition.Content
        ) throws(UnsupportedContent) -> LentImage? {
            switch content {
            case .image(let handle):
                guard let picture = source.picture(handle, outputID: output) else { return nil }
                guard let image = picture.native as? CompositionImage
                else { throw UnsupportedContent("a picture with a gain map") }
                return LentImage(image)
            case .texture(let reference):
                switch reference.role {
                case .content: return try client(reference.handle.raw)
                case .snapshot: throw UnsupportedContent("a snapshot")
                case .paint, .remoteHost, .fill, .shell, .unknown: return nil
                }
            }
        }

        private func client(_ id: UInt64) throws(UnsupportedContent) -> LentImage? {
            let shared: SharedImage
            let home: ImageUse
            var conversion: VulkanYCbCrConversion?
            switch composer.gpu.composerClient(id) {
            case nil: return nil
            case .lent(let image, let video):
                (shared, home, conversion) = (image, .lent(until: .fragmentShaderBit), video)
            case .filled(let image): (shared, home) = (image, .sampled)
            }
            let decoding = source.decoding(ofClientSurface: id, isOpaque: shared.ignoresAlpha)
            do throws(CompositionError) {
                let image = try composer.adopt(
                    shared, use: home, home: home, isSampled: true, conversion: conversion)
                return LentImage(image, decoding: decoding)
            } catch { throw UnsupportedContent("a client's buffer: \(error)") }
        }

        func acquire(ofClientSurfaceID id: UInt64) -> Composer.SemaphorePoint? {
            composer.gpu.composerAcquire(id).map {
                .init($0.semaphore, stages: .fragmentShaderBit, of: $0.owner)
            }
        }
    }

    // MARK: - What it keeps

    package func finished(through graphite: UInt64) -> UInt64 {
        // A device it cannot ask any more is found lost elsewhere.
        try? renderer.retire()
        let completed = renderer.composer.completed
        shared.removeAll { $0 <= completed }
        // Of a serial the two share, Graphite only knows the paintings.
        return max(completed, shared.contains(graphite) ? graphite - 1 : graphite)
    }

    package func takeTime(of serial: UInt64, with graphite: SubmissionTime) -> SubmissionTime {
        // Whoever waited for the whole device has not asked what completed.
        if renderer.composer.completed < serial { try? renderer.retire() }
        // A frame has the times of both its parts or none: one of them must not
        // pass for the whole.
        var time = SubmissionTime()
        guard let drawn = renderer.composer.takeTime(of: serial) else { return time }
        let isPainted = drawn.timing == .afterPaintings
        if let frame = drawn.nanoseconds,
            let paintings = isPainted ? graphite.gpuNanoseconds : 0
        {
            time.gpuNanoseconds = paintings + frame
        }
        guard !drawn.passes.isEmpty, !isPainted || !graphite.passes.isEmpty else { return time }
        time.handoffNanoseconds = drawn.takeover
        if isPainted { time.passes = graphite.passes }
        let context = driver.contextID
        for pass in drawn.passes {
            time.passes.append(
                RenderPassTime(
                    context: context, recording: nil, serial: serial,
                    pass: UInt32(time.passes.count + 1), resource: pass.image,
                    width: UInt32(pass.width), height: UInt32(pass.height),
                    elapsedNs: pass.nanoseconds))
        }
        return time
    }

    package func forget(output: UInt64) { renderer.forget(output) }

    package func relieveMemory() { renderer.relieveMemory() }

    package func shutdown() {
        renderer.stores.removeAll()
        shared.removeAll()
    }
}
#endif
