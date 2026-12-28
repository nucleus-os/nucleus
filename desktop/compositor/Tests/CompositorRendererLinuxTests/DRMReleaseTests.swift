import Drm
import Glibc
import CompositorDrmC
import RenderModel
import Testing
import Vulkan

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

// Every DRM and GBM object retains the device it was made on, so the render
// node closes after the last of them, from whatever state releasing starts.
// Each case brings a renderer up on the provisioned render node with the
// Khronos validation layer, stops at one stage, and releases what it built in
// one order. The process's descriptors must return to where they started, the
// node's owner must be gone, and the layer must report no error — including
// one for a Vulkan object left alive at device destruction.
@MainActor
@Suite(.serialized) struct DRMReleaseTests {
    /// How far a case brings the renderer up before releasing it.
    enum Stage: Sendable, Codable, CaseIterable {
        /// The renderer alone.
        case renderer
        /// A presenter with its GBM device, no outputs.
        case presenter
        /// An output whose render target is allocated and imported.
        case attachedOutput
        /// A frame rendered into the output and left in flight.
        case frameInFlight
    }

    /// Which owner releases first: the presenter retains the renderer.
    enum Order: Sendable, Codable, CaseIterable {
        case presenterFirst
        case rendererFirst
    }

    // NVIDIA's driver (620.73) stops listing its GPU after about eleven
    // Vulkan instances in a process without an X display, and the suites of
    // a lane share one process. Each case runs in its own, which also gives
    // it a clean descriptor table.
    @Test(
        arguments: Stage.allCases,
        Composing.allCases.flatMap { composing in Order.allCases.map { (composing, $0) } })
    func gpuDRM_releasesFromEveryStage(
        _ stage: Stage, _ how: (composing: Composing, order: Order)
    ) async throws {
        let renderPath = try requireProvisionedDrmRenderNode()
        let (composing, order) = how
        await #expect(processExitsWith: .success) {
            [
                renderPath = renderPath as String, stage = stage as Stage,
                composing = composing as Composing, order = order as Order
            ] in
            try await MainActor.run {
                try Self.releaseCase(
                    renderPath: renderPath, composing, stage: stage, order: order)
            }
        }
    }

    private static func releaseCase(
        renderPath: String, _ composing: Composing, stage: Stage, order: Order
    ) throws {
        // The driver opens process-wide descriptors the first time it is
        // loaded; count from after one bring-up.
        try release(bringUp(renderPath, composing, to: .renderer), in: .presenterFirst)
        let before = openDescriptorCount()

        let built = try bringUp(renderPath, composing, to: stage)
        weak let renderer = built.renderer
        weak let vulkan = built.renderer?.core.gpu.device
        weak let instance = built.renderer?.core.gpu.device.instance
        weak let drm = built.renderer?.device
        let report = try requireValue(
            built.renderer?.core.gpu.device.instance.validation,
            "the validation layer is not reporting")
        release(built, in: order)

        #expect(renderer == nil, "the renderer ends with its last owner")
        #expect(vulkan == nil, "the Vulkan device ends with the last object using it")
        #expect(instance == nil, "the Vulkan instance ends with its device")
        #expect(drm == nil, "the render node's owner ends with the last object using it")
        #expect(openDescriptorCount() == before, "every descriptor is closed")
        #expect(report.errorCount == 0, "the validation layer reports no error")
    }

    /// What a case built, each held once, so releasing a field releases it.
    final class Built {
        var renderer: CompositorRenderer?
        var presenter: OffscreenPresenter?
        init() {}
    }

    private static func bringUp(
        _ renderPath: String, _ composing: Composing, to stage: Stage
    ) throws -> Built {
        let built = Built()
        let resourceHost = SwiftResourceHost()
        let renderer = try requireValue(
            CompositorRenderer.create(
                renderNode: renderPath, enableValidation: true,
                resourceHost: resourceHost, asyncRenderWakeSink: RendererTestWakeSink(),
                makeComposer: composing.maker),
            "no renderer on the provisioned render node")
        built.renderer = renderer
        if stage == .renderer { return built }

        let presenter = try requireValue(
            OffscreenPresenter.create(renderer: renderer), "no GBM device on the render node")
        built.presenter = presenter
        if stage == .presenter { return built }

        try requireTrue(
            presenter.attach(
                outputID: 1, pixelWidth: 64, pixelHeight: 64, logicalX: 0, logicalY: 0,
                logicalWidth: 64, logicalHeight: 64, fractionalScale: 1, color: .sRGBDefault),
            "could not attach a render target")
        if stage == .attachedOutput { return built }

        presenter.forcePresent(outputID: 1)
        let scene = ScenePublisher(
            store: RetainedTreeStore(resourceHost: resourceHost), core: renderer.core,
            wake: RendererTestWakeSink())
        _ = presenter.renderOutput(
            1, adopted: try requireValue(scene.publish(), "the store had no room for the scene"),
            targetNs: 0, cursor: nil)
        return built
    }

    private static func release(_ built: Built, in order: Order) {
        switch order {
        case .presenterFirst:
            built.presenter = nil
            built.renderer = nil
        case .rendererFirst:
            built.renderer = nil
            built.presenter = nil
        }
    }

    private static func openDescriptorCount() -> Int {
        guard let directory = unsafe opendir("/proc/self/fd") else { return -1 }
        defer { unsafe closedir(directory) }
        var count = 0
        while unsafe readdir(directory) != nil { count += 1 }
        return count
    }
}
