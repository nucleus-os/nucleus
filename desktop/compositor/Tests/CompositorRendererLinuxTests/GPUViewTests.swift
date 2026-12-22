internal import DmaBufLayout
import Drm
import Foundation
import NucleusComposition
import NucleusGPUView
import NucleusGraphics
import RenderModel
import Testing
import VulkanC
import WindowClientRender

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

/// Fills its image with one color, spending `work` iterations on each pixel.
private struct FillRenderer: GPUViewRenderer, ~Copyable {
    struct Content: Equatable {
        /// Straight, linear color and coverage.
        var color: SIMD4<Float>
        var work: UInt32 = 0
    }

    /// The shader's uniform block.
    struct Uniforms: BitwiseCopyable {
        var color: SIMD4<Float>
        var work: SIMD4<UInt32>
    }

    final class Targets {
        let size: GPUViewSize
        let uniforms: GPUBuffer
        init(size: GPUViewSize, device: inout GPUViewDevice) throws {
            self.size = size
            uniforms = try device.makeBuffer(BufferDescriptor("fill", size: 256))
        }
    }

    static let shaders = GPUViewShaders(
        modules: GPUViewShaderModules.spirv, uniformBuffers: [0: MemoryLayout<Uniforms>.size])

    let pipeline: RenderPipeline

    init(device: inout GPUViewDevice) throws {
        pipeline = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "fill", vertexEntry: "fillVertex", fragmentEntry: "fillFragment",
                colorFormats: [.bgra8UnormSrgb]))
    }

    func makeTargets(size: GPUViewSize, device: inout GPUViewDevice) throws -> Targets {
        try Targets(size: size, device: &device)
    }

    func draw(
        _ content: Content, targets: Targets, output: borrowing GPUTexture,
        device: inout GPUViewDevice
    ) throws {
        let uniforms = [Uniforms(color: content.color, work: SIMD4(content.work, 0, 0, 0))]
        device.write(uniforms.span, to: targets.uniforms, offset: 0)
        let table = ArgumentTable().buffer(targets.uniforms.handle, at: 0)
        let pass = RenderPassDescriptor(
            width: targets.size.width, height: targets.size.height,
            colors: [ColorAttachment(output.handle, load: .clear(.zero))])
        let fill = pipeline.handle
        device.frame { frame in
            frame.render("fill", pass) { encoder in
                encoder.draw(fill, geometry: table, fragment: table, vertexCount: 3)
            }
        }
    }
}

private let red = FillRenderer.Content(color: SIMD4(1, 0, 0, 1))
private let green = FillRenderer.Content(color: SIMD4(0, 1, 0, 1))
private let white = FillRenderer.Content(color: SIMD4(1, 1, 1, 1))

/// A `GPUView` in a window whose frames a real render core composites over
/// blue, on the provisioned GPU.
@MainActor
private final class Harness {
    let node: ExternalImageDmaBufTests.NodeCore
    let images: WindowClientExternalImages
    let output: ScanoutBuffer
    let window: NucleusGPUView.Window
    let scene: WindowScene
    let view: GPUView<FillRenderer>

    private(set) var isAwake = false
    private(set) var opportunities = 0
    private(set) var submitted: [FillRenderer.Content] = []
    var supply: (Int) -> GPUViewUpdate<FillRenderer.Content>? = { _ in
        GPUViewUpdate(red, continues: false)
    }
    private var now: UInt64 = 1_000_000_000
    /// The view's last composed frame.
    private var composition: (frame: ExternalLayerFrame, image: RenderCorePixelCapture)?

    init(shaders: GPUViewShaders = FillRenderer.shaders) throws {
        node = try ExternalImageDmaBufTests.NodeCore(applicationName: "GPUViewTests")
        let core = node.core
        let images = WindowClientExternalImages(core: core, renderDevice: node.renderDevice)
        self.images = images
        core.onSurfaceReleaseSync = { [weak images] in images?.surfaceReleased($0) }
        output = try requireValue(
            ScanoutBuffer.allocate(
                gbm: node.gbm, drmFormat: DrmFourcc.argb8888, width: 64, height: 64,
                modifiers: node.renderableAdvertisedModifiers(images), usage: .renderableOnly,
                device: core.gpu.device, keepDmaBufFdForKms: false),
            "could not allocate the composition's target")

        let context = UIContext(
            services: UIHostServices(
                textSystem: TextSystem(), pasteboard: UIHostServices.inMemory().pasteboard,
                imageSourceResolver: .directResourcesOnly, requiresTextBackend: false,
                externalImages: images, diagnosticSink: { _ in }),
            runtimeHost: .inMemory())
        (view, window, scene) = Application.withUIContext(context) {
            let view = GPUView(shaders: shaders) { try FillRenderer(device: &$0) }
            view.frame = Rect(x: 4, y: 4, width: 24, height: 24)
            let root = View()
            root.frame = Rect(x: 0, y: 0, width: 32, height: 32)
            root.addSubview(view)
            let window = Window(title: "GPU view")
            window.setContentView(root)
            window.orderFront()
            window.setSurfaceAssociation(
                WindowSurfaceAssociation(
                    surfaceID: PresentationSurfaceID(rawValue: 1),
                    transform: WindowSurfaceTransform(
                        windowOriginInSurface: Point(x: 0, y: 0),
                        surfaceOriginInOutput: Point(x: 0, y: 0),
                        backingScaleFactor: BackingScaleFactor(2.0))))
            return (view, window, WindowScene(inMemoryWindows: [window]))
        }
        scene.setFrameRequestHandler { [weak self] in self?.isAwake = true }
        view.didSubmit = { [weak self] in self?.submitted.append($0) }
        view.update = { [weak self] _ in
            guard let self else { return nil }
            opportunities += 1
            return supply(opportunities)
        }
    }

    /// Release the view, then what it lent the window.
    isolated deinit {
        view.removeFromSuperview()
        node.core.waitForGpuIdle()
        node.core.shutdownRenderResources()
        images.invalidate()
    }

    func frame() throws {
        isAwake = false
        now += 16_000_000
        _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: now))
    }

    /// Run the frames the view asks for until it rests, composing each so the
    /// window returns its images, and give a worker time to prepare.
    func settle() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        var resting = false
        while !resting {
            try requireTrue(ContinuousClock.now < deadline, "the view never came to rest")
            if isAwake {
                try frame()
                if !submitted.isEmpty { _ = try compose() }
                continue
            }
            switch view.state {
            case .ready, .failed: resting = true
            case .waiting, .preparing: try await Task.sleep(for: .milliseconds(1))
            }
        }
    }

    /// Composite the view's newest frame over blue and read it back.
    func compose() throws -> RenderCorePixelCapture {
        let viewport = try requireValue(
            view.subviews.first as? ExternalImageView, "the view has no viewport")
        let surface = try requireValue(viewport.externalLayerFrame, "nothing was presented")
        // The renderer submits nothing for a scene that has not changed.
        if let composition, composition.frame == surface { return composition.image }
        var transaction = Transaction(contextId: compositorContextId)
        let content = ClientSurfaceID(raw: UInt32(surface.surfaceID))
        let size = view.bounds.size
        let bounds = Bounds(w: Float(size.width), h: Float(size.height))
        if composition != nil {
            var update = LayerPropertyUpdate(nodeId: 2)
            update.bounds = bounds
            update.content = .external(content)
            update.contentDamage = RenderRect(x: 0, y: 0, w: bounds.w, h: bounds.h)
            transaction.propertyUpdates = [update]
        } else {
            node.core.attachOutputGeometry(
                outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: 32, logicalHeight: 32,
                pixelWidth: 64, pixelHeight: 64, fractionalScale: 2)
            var backdrop = LayerCreated(
                nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 32, h: 32))
            backdrop.visualStyle = VisualStyle(backgroundColor: Color(0, 0, 1, 1))
            var external = LayerCreated(
                nodeId: 2, kind: .container, position: Point2D(x: 4, y: 4),
                anchorPoint: Point2D(x: 0, y: 0), bounds: bounds)
            external.initialContent = .external(content)
            transaction.created = [backdrop, external]
            transaction.inserted = [
                LayerInserted(nodeId: 1, parentId: 0, index: 0),
                LayerInserted(nodeId: 2, parentId: 1, index: 0),
            ]
        }
        guard case .success = node.scene.store.ingest(transaction) else {
            throw VulkanLaneTestFailure.requirement("the view's layer tree was rejected")
        }
        let target = VulkanFrameTarget(
            image: output.imageHandle, width: 64, height: 64,
            format: vulkanFormatForDrm(output.drmFormat),
            tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: node.core.gpu.device.graphicsQueueFamily, hasAlpha: true,
            kind: .clientBackingStore)
        let image = try ExternalImageDmaBufTests().captureComposition(
            scene: node.scene, target: target)
        node.core.waitForGpuIdle()
        node.core.releaseRetiredGpuResources()
        composition = (surface, image)
        return image
    }

    /// The BGRA bytes at a pixel of the composed window.
    func pixel(_ x: Int, _ y: Int) throws -> [UInt8] {
        ExternalImageDmaBufTests().pixel(try compose(), x: x, y: y)
    }
}

/// `GPUView` on a real GPU: its renderer draws through the public interface,
/// and the pixels are read back from the window renderer's composition.
@MainActor
@Suite(.serialized) struct GPUViewTests {
    @Test func gpuDRM_aViewDrawsOnceFollowsItsSizeAndRests() async throws {
        let harness = try Harness()
        try await harness.settle()
        #expect(harness.submitted == [red])
        #expect(try harness.pixel(12, 12) == [0, 0, 255, 255])
        #expect(try harness.pixel(54, 54) == [0, 0, 255, 255], "the image fills the view")
        #expect(try harness.pixel(60, 60) == [255, 0, 0, 255], "outside the view")

        harness.supply = { _ in GPUViewUpdate(green, continues: false) }
        harness.view.frame = Rect(x: 4, y: 4, width: 12, height: 16)
        try await harness.settle()
        #expect(harness.submitted == [red, green])
        #expect(try harness.pixel(12, 12) == [0, 255, 0, 255])
        #expect(try harness.pixel(40, 12) == [255, 0, 0, 255], "the view is narrower")

        harness.view.superview?.setNeedsLayout()
        try await harness.settle()
        #expect(harness.submitted.count == 2, "layout at the same size draws nothing")
    }

    @Test func gpuDRM_anAnimationEndsOnItsLastFrame() async throws {
        let harness = try Harness()
        harness.supply = { count in
            GPUViewUpdate(count < 12 ? red : white, continues: count < 12)
        }
        try await harness.settle()
        #expect(harness.submitted.last == white)
        #expect(harness.opportunities == 12)
        #expect(try harness.pixel(12, 12) == [255, 255, 255, 255])
        #expect(!harness.isAwake)
    }

    /// Half-covered pixels must match the window's own blending, which mixes
    /// encoded values: not the lighter result of returning linear color.
    @Test(arguments: [0.25, 0.5, 0.75] as [Float])
    func gpuDRM_softEdgesBlendAsTheWindowDoes(coverage: Float) async throws {
        let harness = try Harness()
        let linear = SIMD3<Float>(1, 0.2140411, 0)  // Encodes to 1, 0.5 and 0.
        harness.supply = { _ in
            GPUViewUpdate(
                FillRenderer.Content(color: SIMD4(linear, coverage)), continues: false)
        }
        try await harness.settle()
        let expected = [1 - coverage, 0.5 * coverage, coverage, 1].map { $0 * 255 }
        for (actual, wanted) in zip(try harness.pixel(12, 12), expected) {
            #expect(abs(Float(actual) - wanted) <= 2, "\(actual) is not \(wanted)")
        }
    }

    /// The window shows nothing, so no image comes back, while each frame
    /// takes the GPU long. The UI actor keeps running frames regardless.
    @Test func gpuDRM_aBusyGPUNeverHoldsUpTheUIActor() async throws {
        let harness = try Harness()
        harness.supply = { count in
            GPUViewUpdate(
                FillRenderer.Content(color: white.color, work: 1_000_000), continues: count < 30)
        }
        while harness.opportunities == 0 {
            if harness.isAwake { try harness.frame() } else { await Task.yield() }
        }
        let started = ContinuousClock.now
        while harness.opportunities < 30 { try harness.frame() }
        let running = ContinuousClock.now - started
        #expect(harness.submitted.count == 3, "one image shown, one waiting and one drawn")
        let drainStarted = ContinuousClock.now
        #expect(try harness.pixel(12, 12) == [255, 255, 255, 255])
        let draining = ContinuousClock.now - drainStarted
        #expect(running < draining, "the frames waited \(running), the GPU ran \(draining)")
    }

    @Test func gpuDRM_theDeviceSaysWhenAFrameWouldWait() throws {
        let node = try ExternalImageDmaBufTests.NodeCore(applicationName: "GPUViewTests")
        var device = try GPUViewDevice(
            renderDevice: node.renderDevice, shaders: GPUViewShaderModules.spirv,
            uniformBuffers: [0: MemoryLayout<FillRenderer.Uniforms>.size], storageBuffers: [])
        let renderer = try FillRenderer(device: &device)
        let size = GPUViewSize(width: 48, height: 48)
        let targets = try renderer.makeTargets(size: size, device: &device)
        let texture = try device.makeTexture(
            TextureDescriptor(
                "busy", width: 48, height: 48, format: .bgra8UnormSrgb, usage: .renderTarget))
        let untouched = device.hasCompletedWork(on: texture)
        #expect(untouched, "nothing has drawn it")
        for _ in 0..<3 {
            let ready = device.canBeginFrameWithoutWaiting
            #expect(ready)
            try renderer.draw(
                FillRenderer.Content(color: white.color, work: 1_000_000), targets: targets,
                output: texture, device: &device)
        }
        let busy = (device.canBeginFrameWithoutWaiting, device.hasCompletedWork(on: texture))
        #expect(busy == (false, false))
        device.waitIdle()
        let idle = (device.canBeginFrameWithoutWaiting, device.hasCompletedWork(on: texture))
        #expect(idle == (true, true))
    }

    @Test func gpuDRM_missingShadersFailOncePerAttempt() async throws {
        let harness = try Harness(
            shaders: GPUViewShaders(directory: URL(fileURLWithPath: "/nonexistent")))
        var failures = 0
        harness.view.stateDidChange = { if case .failed = $0 { failures += 1 } }
        try await harness.settle()
        #expect(failures == 1)
        harness.view.setNeedsDraw()
        try await harness.settle()
        #expect(failures == 1, "a failed view does not try again by itself")

        harness.view.retry()
        try await harness.settle()
        #expect(failures == 2)
        #expect(harness.submitted.isEmpty)
    }
}
