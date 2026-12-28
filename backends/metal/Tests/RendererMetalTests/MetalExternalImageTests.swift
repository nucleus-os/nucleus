#if canImport(Metal)
import FramePlanning
import FramePlanningTestSupport
import Metal
import NucleusGraphics
import NucleusRendering
@testable import PaintingMetal
import RenderModel
@testable import Renderer
import RendererMetal
import RendererMetalTestSupport
import Testing

private struct IgnoredWakeSink: AsyncRenderWakeSink {
    nonisolated func signalRenderWork() {}
}

/// A producer outside the renderer: its own Metal 4 queue on the renderer's
/// device, rendering into textures it owns and signalling a shared event.
@MainActor
private final class Producer {
    let device: any MTLDevice
    let queue: any MTL4CommandQueue
    let allocator: any MTL4CommandAllocator
    let residency: any MTLResidencySet
    let event: any MTLSharedEvent

    init(device: any MTLDevice) throws {
        self.device = device
        queue = try #require(device.makeMTL4CommandQueue())
        allocator = try #require(device.makeCommandAllocator())
        residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
        queue.addResidencySet(residency)
        event = try #require(device.makeSharedEvent())
    }

    func makeTexture(
        width: Int, height: Int, format: MTLPixelFormat = .bgra8Unorm
    ) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        residency.addAllocation(texture)
        residency.commit()
        return texture
    }

    /// Clear `texture` to `color` on the producer's queue and signal `ready`,
    /// first waiting until `gate` reaches `gateValue` when one is given.
    func clear(
        _ texture: any MTLTexture, to color: MTLClearColor, signalling ready: UInt64,
        after gate: (event: any MTLSharedEvent, value: UInt64)? = nil
    ) throws {
        let commandBuffer = try #require(device.makeCommandBuffer())
        commandBuffer.beginCommandBuffer(allocator: allocator)
        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = color
        let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
        encoder.endEncoding()
        commandBuffer.endCommandBuffer()
        if let gate { queue.waitForEvent(gate.event, value: gate.value) }
        queue.commit([commandBuffer])
        queue.signalEvent(event, value: ready)
    }

    /// Fill `texture` from the CPU and mark it ready at once.
    func upload(_ pixels: [UInt8], to texture: any MTLTexture, signalling ready: UInt64) {
        pixels.withUnsafeBytes {
            unsafe texture.replace(
                region: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0,
                withBytes: $0.baseAddress!, bytesPerRow: 4 * texture.width)
        }
        event.signaledValue = ready
    }

    func waitForEvent(reaching value: UInt64) -> Bool {
        event.wait(untilSignaledValue: value, timeoutMS: 10_000)
    }
}

/// External client frames composited by the Metal render core: ordering
/// against siblings, the GPU wait on the producer's ready value, the release
/// back to the producer, exact pixels, and a resize.
@MainActor
@Suite struct MetalExternalImageTests {
    static let outputID: UInt64 = 1
    static let size = 64

    let scene: ScenePublisher<MetalRenderGPU>
    let core: RenderCore<MetalRenderGPU>
    let presenter: MetalOffscreenPresenter
    fileprivate let producer: Producer
    let surfaceID: UInt64

    init() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let gpu = try #require(MetalRenderGPU(device: device))
        let resourceHost = SwiftResourceHost()
        core = try #require(
            RenderCore(
                gpu: gpu, resourceHost: resourceHost, asyncRenderWakeSink: IgnoredWakeSink(),
                makeComposer: { MetalFrameComposer($0, $1) }))
        scene = ScenePublisher(
            store: RetainedTreeStore(resourceHost: resourceHost), core: core,
            wake: IgnoredWakeSink())
        presenter = try #require(
            MetalOffscreenPresenter(
                gpu: gpu, outputID: Self.outputID, width: Self.size, height: Self.size))
        producer = try Producer(device: device)
        surfaceID = UInt64(core.allocSurfaceId())
    }

    private func attachOutput(scale: Double) {
        let logical = Double(Self.size) / scale
        core.attachOutputGeometry(
            outputID: Self.outputID, logicalX: 0, logicalY: 0,
            logicalWidth: logical, logicalHeight: logical,
            pixelWidth: UInt32(Self.size), pixelHeight: UInt32(Self.size),
            fractionalScale: scale)
    }

    /// A blue background, the external surface at `frame`, and a red square
    /// above it at (40, 40, 16, 16), all in logical points.
    private func commitTree(
        external frame: (x: Float, y: Float, w: Float, h: Float), painted: Bool = false
    ) throws {
        var background = LayerCreated(
            nodeId: 1, kind: .container,
            position: Point2D(x: 0, y: 0), anchorPoint: Point2D(x: 0, y: 0),
            bounds: Bounds(w: Float(Self.size), h: Float(Self.size)))
        background.visualStyle = VisualStyle(backgroundColor: Color(0, 0, 1, 1))
        var external = LayerCreated(
            nodeId: 2, kind: .container,
            position: Point2D(x: frame.x, y: frame.y), anchorPoint: Point2D(x: 0, y: 0),
            bounds: Bounds(w: frame.w, h: frame.h))
        external.initialContent = .external(ClientSurfaceID(raw: UInt32(surfaceID)))
        var above = LayerCreated(
            nodeId: 3, kind: .container,
            position: Point2D(x: 40, y: 40), anchorPoint: Point2D(x: 0, y: 0),
            bounds: Bounds(w: 16, h: 16))
        if painted {
            let red = PaintCommand(kind: .rect, x: 0, y: 0, w: 16, h: 16, color: Color(1, 0, 0, 1))
            above.initialContent = .paint(
                core.resourceHost.paintContents.register(
                    Array(repeating: red, count: DirectPainting.maximumCommands + 1),
                    width: 16, height: 16))
        } else {
            above.visualStyle = VisualStyle(backgroundColor: Color(1, 0, 0, 1))
        }
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [background, external, above]
        transaction.inserted = [
            LayerInserted(nodeId: 1, parentId: 0, index: 0),
            LayerInserted(nodeId: 2, parentId: 1, index: 0),
            LayerInserted(nodeId: 3, parentId: 1, index: 1),
        ]
        guard case .success = scene.store.ingest(transaction) else {
            throw ExternalImageTestFailure.treeRejected
        }
    }

    /// Damage the external layer, as a view's new frame does.
    private func damageExternalLayer() throws {
        var transaction = Transaction(contextId: compositorContextId)
        var update = LayerPropertyUpdate(nodeId: 2)
        update.content = .external(ClientSurfaceID(raw: UInt32(surfaceID)))
        update.contentDamage = [RenderRect(x: 0, y: 0, w: Float(Self.size), h: Float(Self.size))]
        transaction.propertyUpdates = [update]
        guard case .success = scene.store.ingest(transaction) else {
            throw ExternalImageTestFailure.treeRejected
        }
    }

    private func present(
        _ texture: any MTLTexture, ready: UInt64, release: UInt64
    ) -> Bool {
        guard
            let image = MetalClientImage(
                texture: texture, event: producer.event,
                readyValue: ready, releaseValue: release)
        else { return false }
        return core.registerClientSurfaceImage(
            clientSurfaceID: surfaceID, image: image,
            width: UInt32(texture.width), height: UInt32(texture.height),
            contentGeneration: core.freshContentGeneration())
    }

    private func renderAndWait() throws -> any MTLTexture {
        try #require(scene.renderReady(backend: presenter))
        presenter.waitForPresentation()
        return try #require(presenter.presentedTexture)
    }

    private static let blue: [UInt8] = [255, 0, 0, 255]
    private static let red: [UInt8] = [0, 0, 255, 255]
    private static let green: [UInt8] = [0, 255, 0, 255]
    private static let magenta: [UInt8] = [255, 0, 255, 255]

    @Test func theFrameCompositesBetweenItsSiblings() throws {
        attachOutput(scale: 1)
        let texture = try producer.makeTexture(width: 32, height: 32)
        try producer.clear(
            texture, to: MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1), signalling: 1)
        try #require(present(texture, ready: 1, release: 2))
        try commitTree(external: (16, 16, 32, 32))

        let output = try renderAndWait()
        #expect(bgraPixel(output, x: 4, y: 4) == Self.blue, "the sibling below shows around it")
        #expect(bgraPixel(output, x: 20, y: 20) == Self.green, "the frame covers what is below")
        #expect(bgraPixel(output, x: 44, y: 44) == Self.red, "the sibling above covers the frame")
        #expect(bgraPixel(output, x: 50, y: 50) == Self.red)
        #expect(bgraPixel(output, x: 52, y: 20) == Self.blue)
    }

    /// A frame shows the values its producer stored. Metal encodes the half
    /// that an sRGB texture is cleared to.
    @Test(arguments: [
        (MTLPixelFormat.bgra8Unorm, 128), (.rgba8Unorm, 128), (.bgr10a2Unorm, 128),
        (.rgb10a2Unorm, 128), (.rgba16Float, 128), (.bgra8Unorm_srgb, 188),
        (.rgba8Unorm_srgb, 188),
    ])
    func everyFormatShowsWhatItStores(_ format: MTLPixelFormat, stored: Int) throws {
        attachOutput(scale: 1)
        let texture = try producer.makeTexture(width: 32, height: 32, format: format)
        try producer.clear(
            texture, to: MTLClearColor(red: 0.5, green: 0, blue: 1, alpha: 1), signalling: 1)
        try #require(present(texture, ready: 1, release: 2))
        try commitTree(external: (16, 16, 32, 32))

        let output = channels(of: try renderAndWait())
        let shown = output[((20 * Self.size + 20) * 4)...].prefix(4).map {
            Int(($0 * 255).rounded())
        }
        #expect(shown[1...] == [0, 255, 255], "\(shown)")
        #expect(abs(shown[0] - stored) <= 1, "\(shown)")
    }

    @Test func aTextureThatCannotBeSampledIsRefused() throws {
        let wrongFormat = try producer.makeTexture(width: 32, height: 32, format: .rg16Float)
        #expect(!present(wrongFormat, ready: 1, release: 2))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 32, height: 32, mipmapped: false)
        descriptor.usage = .renderTarget
        let unreadable = try #require(producer.device.makeTexture(descriptor: descriptor))
        #expect(!present(unreadable, ready: 1, release: 2))
    }

    @Test func compositionWaitsForTheReadyValue() throws {
        attachOutput(scale: 1)
        // Keep cold pipeline compilation outside the GPU wait. The gate
        // should cover only submission and the check of the ready value.
        core.finishPipelineWarmup()
        let texture = try producer.makeTexture(width: 32, height: 32)
        try producer.clear(
            texture, to: MTLClearColor(red: 1, green: 0, blue: 1, alpha: 1), signalling: 1)
        #expect(producer.waitForEvent(reaching: 1))

        // The second render is held behind a gate the CPU opens only after the
        // composition is submitted: sampling before the wait would see magenta.
        let gate = try #require(producer.device.makeSharedEvent())
        defer { gate.signaledValue = 1 }
        try producer.clear(
            texture, to: MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1), signalling: 2,
            after: (gate, 1))
        try #require(present(texture, ready: 2, release: 3))
        try commitTree(external: (16, 16, 32, 32))
        try #require(scene.renderReady(backend: presenter))
        // Keep control of the gate on this actor through submission. Suspending here
        // lets another test block the actor on GPU work queued behind this wait.
        #expect(producer.event.signaledValue == 1, "the producer is still held at the gate")
        #expect(
            core.pollCompletedSubmissionSerial() < core.lastSubmittedSerial,
            "the composition waits for the frame's ready value")
        gate.signaledValue = 1
        presenter.waitForPresentation()

        let output = try #require(presenter.presentedTexture)
        #expect(bgraPixel(output, x: 20, y: 20) == Self.green)
    }

    @Test func paintCompletionCannotReleaseAnImageWhileCompositionWaits() throws {
        let composer = try #require(core.composer as? MetalFrameComposer)
        attachOutput(scale: 1)
        core.finishPipelineWarmup()
        let first = try producer.makeTexture(width: 32, height: 32)
        let second = try producer.makeTexture(width: 32, height: 32)
        let gate = try #require(producer.device.makeSharedEvent())
        defer { gate.signaledValue = 1 }
        producer.upload(Array(repeating: 255, count: 32 * 32 * 4), to: first, signalling: 1)
        try producer.clear(
            first, to: MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1), signalling: 2,
            after: (gate, 1))
        try #require(present(first, ready: 2, release: 10))
        try commitTree(external: (16, 16, 32, 32), painted: true)
        try #require(scene.renderReady(backend: presenter))
        let serial = core.lastSubmittedSerial
        #expect(serial > 0 && composer.painted == serial && composer.composed == serial)
        try #require(present(second, ready: 11, release: 20))
        // Even if Graphite already reports this serial, the native reader
        // still has to wait for the producer and sample the first image.
        #expect(composer.finished(through: serial) < serial)
        core.releaseRetiredGpuResources()
        #expect(producer.event.signaledValue == 1)
        #expect(core.gpu.hasRetiredClientImages)
        gate.signaledValue = 1
        presenter.waitForPresentation()
        let output = try #require(presenter.presentedTexture)
        #expect(bgraPixel(output, x: 20, y: 20) == Self.green)
        #expect(bgraPixel(output, x: 44, y: 44) == Self.red)
        core.releaseRetiredGpuResources()
        #expect(producer.event.signaledValue == 10)
        #expect(!core.gpu.hasRetiredClientImages)
        producer.event.signaledValue = 11
    }

    @Test func aReplacedFrameIsReleasedOnceItsCompositionCompletes() throws {
        attachOutput(scale: 1)
        let first = try producer.makeTexture(width: 32, height: 32)
        let second = try producer.makeTexture(width: 32, height: 32)
        try producer.clear(
            first, to: MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1), signalling: 1)
        try #require(present(first, ready: 1, release: 10))
        try commitTree(external: (16, 16, 32, 32))
        _ = try renderAndWait()
        core.releaseRetiredGpuResources()
        #expect(producer.event.signaledValue < 10, "a displayed frame is not released")

        try producer.clear(
            second, to: MTLClearColor(red: 1, green: 0, blue: 1, alpha: 1), signalling: 11)
        try #require(present(second, ready: 11, release: 20))
        #expect(core.gpu.hasRetiredClientImages)
        try damageExternalLayer()
        let output = try renderAndWait()
        #expect(bgraPixel(output, x: 20, y: 20) == Self.magenta)
        core.releaseRetiredGpuResources()
        #expect(producer.event.signaledValue == 11, "the second frame is still displayed")
        #expect(!core.gpu.hasRetiredClientImages)

        // Returning the surface releases the frame it still displayed.
        core.releaseSurfaceTexture(clientSurfaceID: surfaceID)
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        #expect(producer.event.signaledValue == 20)
    }

    @Test func theFirstReleaseWaitsForTheCompositionThatSampledIt() throws {
        attachOutput(scale: 1)
        let first = try producer.makeTexture(width: 32, height: 32)
        let second = try producer.makeTexture(width: 32, height: 32)
        try producer.clear(
            first, to: MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1), signalling: 1)
        try #require(present(first, ready: 1, release: 10))
        try commitTree(external: (16, 16, 32, 32))
        // Submitted but deliberately not awaited: the composition that samples
        // the first frame may still be running when it is replaced.
        try #require(scene.renderReady(backend: presenter))
        // Reserve the second frame without advancing the first frame's timeline.
        try #require(present(second, ready: 11, release: 20))
        core.releaseRetiredGpuResources(completedSubmissionSerial: 0)
        #expect(producer.event.signaledValue < 10, "nothing completed yet releases nothing")

        presenter.waitForPresentation()
        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        #expect(producer.event.signaledValue == 10)
        #expect(!core.gpu.hasRetiredClientImages)
        producer.event.signaledValue = 11
    }

    @Test(arguments: [true, false]) func contextReplacementReturnsOutstandingImportsOnce(
        retireFirst: Bool
    ) throws {
        attachOutput(scale: 1)
        let texture = try producer.makeTexture(width: 32, height: 32)
        try producer.clear(
            texture, to: MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1), signalling: 1)
        try #require(present(texture, ready: 1, release: 2))
        try commitTree(external: (16, 16, 32, 32))
        var returned: [UInt64] = []
        core.onSurfaceReleaseSync = { returned.append($0) }
        try #require(scene.renderReady(backend: presenter))
        if retireFirst { core.releaseSurfaceTexture(clientSurfaceID: surfaceID) }
        core.releaseRetiredGpuResources(completedSubmissionSerial: 0)
        #expect(returned.isEmpty)
        // Exercise the path used when a submission reports an unusable context.
        // It returns what was retired and keeps what is still shown.
        try #require(core.recreateGraphiteRenderer())
        #expect(returned == (retireFirst ? [surfaceID] : []))
        #expect((producer.event.signaledValue == 2) == retireFirst)
        core.releaseRetiredGpuResources()
        // Nothing draws on the new context, and the image still comes back.
        core.releaseSurfaceTexture(clientSurfaceID: surfaceID)
        core.releaseRetiredGpuResources()
        #expect(producer.event.signaledValue == 2)
        #expect(returned == [surfaceID])
        #expect(!core.gpu.hasRetiredClientImages)
        presenter.waitForPresentation()
    }

    @Test func pixelsArriveExactlyAtAnIntegerBackingScale() throws {
        attachOutput(scale: 2)
        // 16 logical points at scale 2 is 32 backing pixels.
        let width = 32
        let texture = try producer.makeTexture(width: width, height: width)
        let pixels = Self.pattern(width: width, height: width)
        producer.upload(pixels, to: texture, signalling: 1)
        try #require(present(texture, ready: 1, release: 2))
        try commitTree(external: (4, 4, 16, 16))

        let output = try renderAndWait()
        var mismatches = 0
        for y in 0..<width {
            for x in 0..<width {
                let offset = 4 * (y * width + x)
                let expected = Array(pixels[offset..<offset + 4])
                if bgraPixel(output, x: 8 + x, y: 8 + y) != expected { mismatches += 1 }
            }
        }
        #expect(mismatches == 0, "every backing pixel is the producer's pixel")
    }

    /// A client's colors look as the standards define them, whatever space and
    /// alpha it declares for them, shown at their size, enlarged and shrunk.
    @Test(arguments: SurfaceAlpha.allCases)
    func aClientsColorsLookAsItDeclaresThem(_ alpha: SurfaceAlpha) throws {
        let patches = ColorPatches(alpha)
        try show(patches)
        let spaces: [(name: String, space: SurfaceColorSpace)] = [
            ("sRGB", .sRGB),
            ("Display P3", .parametric(primaries: .displayP3, transfer: .curve(.sRGB))),
            ("linear", .parametric(primaries: .bt2020, transfer: .curve(.linear))),
            (
                "PQ",
                .parametric(
                    primaries: .bt2020, transfer: .perceptualQuantizer(referenceWhite: 203))
            ),
            (
                "HLG",
                .parametric(
                    primaries: .bt2020,
                    transfer: .hybridLogGamma(referenceWhite: 203, peak: 1000, systemGamma: 1.2))
            ),
        ]
        for side: Float in [32, 48, 24] {
            var update = LayerPropertyUpdate(nodeId: 2)
            update.bounds = Bounds(w: side, h: side)
            var transaction = Transaction(contextId: compositorContextId)
            transaction.propertyUpdates = [update]
            try scene.store.ingest(transaction).get()
            var seen: [[Float]] = []
            for (name, space) in spaces {
                core.setClientSurfaceColor(
                    clientSurfaceID: surfaceID, SurfaceColor(space: space, alpha: alpha))
                try damageExternalLayer()
                let shown = channels(of: try renderAndWait())
                expect(shown, toShow: patches, as: space, side: Int(side), "\(name) at \(side)")
                #expect(!seen.contains(shown), "\(name) changed nothing at \(side)")
                seen.append(shown)
            }
        }
    }

    /// Checks the middle of each patch where the output shows the client's
    /// image, `side` pixels wide.
    private func expect(
        _ shown: [Float], toShow patches: ColorPatches, as space: SurfaceColorSpace, side: Int,
        _ what: String
    ) {
        var (compared, wrong, first) = (0, 0, "")
        for row in 0..<ColorPatches.count {
            for column in 0..<ColorPatches.count {
                let x = 6 + (2 * column + 1) * side / (2 * ColorPatches.count)
                let y = 6 + (2 * row + 1) * side / (2 * ColorPatches.count)
                // The red square covers the rest.
                if x >= 40, y >= 40 { continue }
                let color = patches.shown(column: column, row: row, as: space)
                let expected = color + SIMD4(0, 0, 1, 1) * (1 - color.w)
                let at = (y * Self.size + x) * 4
                compared += 1
                // Two steps of 255, or as large a part of what is brighter than
                // white.
                let isRight = (0..<4).allSatisfy {
                    abs(Double(shown[at + $0]) - expected[$0])
                        <= 2 / 255 * max(abs(expected[$0]), 1)
                }
                guard !isRight else { continue }
                if wrong == 0 {
                    first =
                        "color \(row), alpha \(column): \(shown[at..<at + 4]), expected \(expected)"
                }
                wrong += 1
            }
        }
        #expect(wrong == 0, "\(what): \(wrong) of \(compared) patches are wrong: \(first)")
    }

    /// What is taken of an output looks as the output does: its next frame, the
    /// one it shows, some of its layers over nothing, what its client shows,
    /// and the snapshot that stands in for the client afterwards. The second
    /// client is brighter and more saturated than the pixels taken can say.
    @Test(arguments: [
        SurfaceColorSpace.sRGB,
        .parametric(primaries: .bt2020, transfer: .perceptualQuantizer(referenceWhite: 203)),
    ])
    func whatIsTakenLooksAsTheOutputDoes(_ space: SurfaceColorSpace) throws {
        let patches = ColorPatches(.premultiplied)
        try show(patches)
        core.setClientSurfaceColor(
            clientSurfaceID: surfaceID, SurfaceColor(space: space, alpha: .premultiplied))
        var update = LayerPropertyUpdate(nodeId: 2)
        update.bounds = Bounds(w: 40, h: 40)
        var resized = Transaction(contextId: compositorContextId)
        resized.propertyUpdates = [update]
        try scene.store.ingest(resized).get()
        try damageExternalLayer()
        let output = channels(of: try renderAndWait())
        expect(output, toShow: patches, as: space, side: 40, "the output")

        // Several from one frame: whole, a part enlarged, and shrunk.
        let requests: [FrameCopyRequest<MetalFrameTarget>] = [
            .init(outputID: Self.outputID, width: 64, height: 64, destination: .pixels),
            .init(
                outputID: Self.outputID,
                source: FrameCopyRegion(x: 28, y: 28, width: 36, height: 36),
                width: 54, height: 54, destination: .pixels),
            .init(outputID: Self.outputID, width: 32, height: 32, destination: .pixels),
        ]
        // Blue first, and what they have no room for cut off.
        let bytes = stride(from: 0, to: output.count, by: 4).flatMap { at in
            [2, 1, 0, 3].map { UInt8((min(max(output[at + $0], 0), 1) * 255).rounded()) }
        }
        let reference = CopyReference(bytes, width: Self.size)
        func check(_ copies: [[UInt8]], _ what: String) {
            for (copy, request) in zip(copies, requests) {
                let (width, height) = (Int(request.width), Int(request.height))
                let result = reference.check(
                    copy, width: width, height: height, of: request.source)
                #expect(result.wrong == 0, "\(what), \(width) wide: \(result)")
                #expect(result.compared * 5 > width * height, "\(what), \(width) wide: \(result)")
            }
        }
        for step in 0..<3 {
            try damageExternalLayer()
            let next = try taken(requests.count) { id, done in
                core.requestFrameCopy(id, requests[Int(id)], completion: done)
            } then: {
                _ = try renderAndWait()
            }
            check(next, "the next frame, step \(step)")
        }
        let shown = try taken(requests.count) { id, done in
            core.copyShownFrame(id, requests[Int(id)], completion: done)
        }
        check(shown, "the shown frame")

        /// Checks the middle of each patch in `pixels`, the first of which
        /// starts at `start`, where they have room for its color.
        func check(_ pixels: [UInt8], width: Int, from start: Double, side: Double, _ what: String)
        {
            var (compared, wrong, first) = (0, 0, "")
            for row in 0..<ColorPatches.count {
                for column in 0..<ColorPatches.count {
                    let color = patches.shown(column: column, row: row, as: space)
                    guard (0..<3).allSatisfy({ (0...color.w).contains(color[$0]) }) else {
                        continue
                    }
                    compared += 1
                    let x = Int(start + (Double(column) + 0.5) * side)
                    let y = Int(start + (Double(row) + 0.5) * side)
                    let pixel = Array(pixels[(y * width + x) * 4..<(y * width + x + 1) * 4])
                    let expected = [color.z, color.y, color.x, color.w].map {
                        Int(($0 * 255).rounded())
                    }
                    let isRight = zip(pixel, expected).allSatisfy { abs(Int($0) - $1) <= 2 }
                    guard !isRight else { continue }
                    if wrong == 0 {
                        first = "color \(row), alpha \(column): \(pixel), expected \(expected)"
                    }
                    wrong += 1
                }
            }
            #expect(wrong == 0, "\(what): \(wrong) of \(compared) patches are wrong: \(first)")
            #expect(compared >= 16, "\(what): only \(compared) patches compared")
        }
        let publication = try #require(scene.publish())
        let alone = try taken(1) { id, done in
            core.copyLayers(
                id,
                LayerCopyRequest(
                    contextID: compositorContextId.raw, rootLayerID: 2, outputID: Self.outputID,
                    logicalX: 0, logicalY: 0, scale: 1.5, width: 80, height: 80,
                    destination: .pixels), adopted: publication, completion: done)
        }
        // At 6 points, and 40 wide.
        check(alone[0], width: 80, from: 9, side: 7.5, "the client over nothing")
        #expect(Array(alone[0].prefix(4)) == [0, 0, 0, 0])
        var read: RenderCorePixelCapture?
        try #require(
            core.beginReadSurfaceTextureBGRA(9, clientSurfaceID: surfaceID) { read = $0 })
        try poll { !core.hasPendingCaptureWork }
        try check(
            #require(read).pixels, width: ColorPatches.side, from: 0,
            side: Double(ColorPatches.size), "the client")

        // The client goes once it is in the snapshot, which keeps what is
        // brighter than white.
        let snapshot = core.resourceHost.snapshots.reserve()
        try #require(core.captureSurfaceSnapshot(snapshot, of: surfaceID))
        var frozen = LayerPropertyUpdate(nodeId: 2)
        frozen.content = .snapshot(snapshot)
        var transaction = Transaction(contextId: compositorContextId)
        transaction.propertyUpdates = [frozen]
        try scene.store.ingest(transaction).get()
        core.releaseSurfaceTexture(clientSurfaceID: surfaceID)
        let after = channels(of: try renderAndWait())
        expect(after, toShow: patches, as: space, side: 40, "the snapshot")
        #expect(after.contains { $0 > 2 } == !space.isSRGB)
    }

    /// The pixels of `count` copies that `ask` asks for, each by its number,
    /// once `then` has run.
    private func taken(
        _ count: Int, _ ask: (UInt64, @escaping (FrameCopyOutcome) -> Void) -> Bool,
        then: () throws -> Void = {}
    ) throws -> [[UInt8]] {
        var ended = [FrameCopyOutcome?](repeating: nil, count: count)
        for index in 0..<count {
            let isTaken = ask(UInt64(index)) { ended[index] = $0 }
            try #require(isTaken, "copy \(index) was refused")
        }
        try then()
        try poll { !ended.contains { $0 == nil } }
        return try ended.map { outcome in
            guard case .copied(let pixels?) = outcome else {
                throw ExternalImageTestFailure.noPixels
            }
            return try #require(pixels.bytes())
        }
    }

    private func poll(until isDone: () -> Bool) throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !isDone(), ContinuousClock.now < deadline { core.pollWork() }
        try #require(isDone())
    }

    /// Show a client's image of `patches` from (6, 6).
    private func show(_ patches: ColorPatches) throws {
        attachOutput(scale: 1)
        let side = ColorPatches.side
        let texture = try producer.makeTexture(width: side, height: side)
        producer.upload(patches.pixels, to: texture, signalling: 1)
        try #require(present(texture, ready: 1, release: 2))
        try commitTree(external: (6, 6, Float(side), Float(side)))
        _ = try renderAndWait()
    }

    @Test func aResizedViewCompositesTheResizedFrame() throws {
        attachOutput(scale: 1)
        let small = try producer.makeTexture(width: 16, height: 16)
        try producer.clear(
            small, to: MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1), signalling: 1)
        try #require(present(small, ready: 1, release: 2))
        try commitTree(external: (8, 8, 16, 16))
        var output = try renderAndWait()
        #expect(bgraPixel(output, x: 20, y: 20) == Self.green)
        #expect(bgraPixel(output, x: 30, y: 30) == Self.blue)

        let large = try producer.makeTexture(width: 32, height: 32)
        try producer.clear(
            large, to: MTLClearColor(red: 1, green: 0, blue: 1, alpha: 1), signalling: 3)
        try #require(present(large, ready: 3, release: 4))
        var transaction = Transaction(contextId: compositorContextId)
        var update = LayerPropertyUpdate(nodeId: 2)
        update.bounds = Bounds(w: 32, h: 32)
        update.content = .external(ClientSurfaceID(raw: UInt32(surfaceID)))
        transaction.propertyUpdates = [update]
        guard case .success = scene.store.ingest(transaction) else {
            throw ExternalImageTestFailure.treeRejected
        }
        output = try renderAndWait()
        #expect(bgraPixel(output, x: 30, y: 30) == Self.magenta)
        #expect(bgraPixel(output, x: 38, y: 38) == Self.magenta)
        #expect(bgraPixel(output, x: 42, y: 42) == Self.red, "the sibling above still covers it")
    }

    /// Opaque pixels that differ in every channel from their neighbours, so a
    /// resampled or shifted copy cannot match.
    private static func pattern(width: Int, height: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(4 * width * height)
        for y in 0..<height {
            for x in 0..<width {
                bytes += [
                    UInt8(truncatingIfNeeded: x &* 7 &+ y &* 3),
                    UInt8(truncatingIfNeeded: x &* 13 &+ y &* 29),
                    UInt8(truncatingIfNeeded: (x ^ y) &* 17),
                    255,
                ]
            }
        }
        return bytes
    }

    private func bgraPixel(_ texture: any MTLTexture, x: Int, y: Int) -> [UInt8] {
        var bytes: [UInt8] = [0, 0, 0, 0]
        bytes.withUnsafeMutableBytes {
            unsafe texture.getBytes(
                $0.baseAddress!, bytesPerRow: 4 * texture.width,
                from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        }
        return bytes
    }
}

private enum ExternalImageTestFailure: Error {
    case treeRejected, noPixels
}
#endif
