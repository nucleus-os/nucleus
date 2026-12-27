import Dispatch
internal import DmaBufLayout
import Drm
import FrameExecution
import Glibc
import NucleusGraphics
internal import NucleusRendering
internal import NucleusSynchronization
import RenderModel
import Testing
import Vulkan
import VulkanC

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

/// Whoever creates a renderer owns it, on any thread. The rest of the program
/// hands it publications and client images, and lets go of its snapshots,
/// from threads of its own.
@Suite struct RenderOwnerTests {
    private static let side = 64
    private static let surface: UInt64 = 42
    /// Little-endian BGRA magenta, which composing leaves as it is.
    private static let color: [UInt8] = [255, 0, 255, 255]

    /// What one renderer did from its creation to its release.
    private struct Outcome: Sendable {
        var center: [UInt8] = []
        var upload = ClientUploadReceipt.State.pending
        /// The upload of a surface the frame did not draw, after the frame and
        /// after the surface went.
        var hidden: [ClientUploadReceipt.State] = []
        var leaseReturned = false
        var snapshotResolved = false
        /// Textures the renderer held with the snapshot alive, after another
        /// thread let go of it, and after the renderer released it.
        var textures: [Int] = []
        var released = false
    }

    private struct Scene {
        let resourceHost = SwiftResourceHost()
        let publication: ScenePublication

        /// One client surface over the whole output.
        @MainActor init() throws {
            let store = RetainedTreeStore(resourceHost: resourceHost)
            var layer = LayerCreated(
                nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
                anchorPoint: Point2D(x: 0, y: 0),
                bounds: Bounds(w: Float(side), h: Float(side)))
            layer.initialContent = .external(ClientSurfaceID(raw: UInt32(surface)))
            var transaction = Transaction(contextId: compositorContextId)
            transaction.created = [layer]
            transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
            guard case .success = store.ingest(transaction) else {
                throw VulkanLaneTestFailure.requirement("the scene was rejected")
            }
            publication = try requireValue(
                store.publishScene(), "the store had no room for the scene")
        }
    }

    /// The main actor publishes a scene and then runs nothing until a
    /// renderer on another thread has come up, shown the scene with a client
    /// image a third thread filled, and gone.
    @MainActor
    @Test func gpuDRM_aRendererNeedsOnlyItsOwnThread() throws {
        let renderNode = try requireProvisionedDrmRenderNode()
        let scene = try Scene()
        let publication = scene.publication
        let resourceHost = scene.resourceHost
        let outcome = try withExclusiveVulkan {
            try Self.onAnotherThread {
                try Self.render(publication, resourceHost: resourceHost, renderNode: renderNode)
            }
        }
        #expect(outcome.center == Self.color)
        #expect(outcome.upload == .accepted)
        #expect(
            outcome.hidden == [.pending, .refused],
            "a frame transfers only the images it draws")
        #expect(outcome.leaseReturned, "the transfer keeps the client's lease")
        #expect(outcome.snapshotResolved)
        let held = try #require(outcome.textures.first)
        #expect(
            outcome.textures == [held, held, held - 1],
            "another thread let go of the snapshot, and the renderer released its texture")
        #expect(outcome.released, "the renderer left its device alive")
    }

    /// Bring a renderer up on this thread, use it and release it here.
    private static func render(
        _ publication: ScenePublication, resourceHost: SwiftResourceHost, renderNode: String
    ) throws -> Outcome {
        weak var device: VulkanDeviceLifetime?
        var outcome = Outcome()
        try show(
            publication, resourceHost: resourceHost, renderNode: renderNode, device: &device,
            outcome: &outcome)
        outcome.released = device == nil
        return outcome
    }

    private static func show(
        _ publication: ScenePublication, resourceHost: SwiftResourceHost, renderNode: String,
        device: inout VulkanDeviceLifetime?, outcome: inout Outcome
    ) throws {
        let drm = try requireValue(
            DrmDeviceLifetime(openingNode: renderNode), "could not open \(renderNode)")
        let gbm = try requireValue(GbmDeviceLifetime(drm: drm), "GBM rejected \(renderNode)")
        let core = try makeRenderCore(
            on: drm, applicationName: "RenderOwnerTests", resourceHost: resourceHost)
        device = core.gpu.device
        let target = try outputBuffer(gbm: gbm, core: core)
        defer { core.waitForGpuIdle() }

        let returned = Lock(false)
        let receipt = ClientUploadReceipt()
        try registerClientImage(surface, core: core, receipt: receipt, returned: returned)
        let hidden = ClientUploadReceipt()
        try registerClientImage(
            surface + 1, core: core, receipt: hidden, returned: Lock(false))

        attachOutput(core)
        core.adopt(publication)
        outcome.center = try shownCenter(
            of: publication, core: core, presenter: presenter(target, core: core))
        outcome.upload = receipt.state
        outcome.hidden = [hidden.state]
        core.releaseSurfaceTexture(clientSurfaceID: surface + 1)
        outcome.hidden.append(hidden.state)

        let snapshots = resourceHost.snapshots
        let snapshot = snapshots.reserve()
        let driver = try requireValue(core.frameDriver, "the core has no driver")
        let registry = driver.registry
        try requireTrue(
            core.captureSurfaceSnapshot(snapshot, of: surface), "the snapshot was refused")
        outcome.snapshotResolved =
            snapshots.resolve(snapshot, in: driver.retiredSnapshots) != nil
        outcome.textures = [registry.count]
        try onAnotherThread { snapshots.release(snapshot) }
        outcome.textures.append(registry.count)
        core.releaseRetiredSnapshots()
        outcome.textures.append(registry.count)

        core.waitForGpuIdle()
        core.releaseRetiredGpuResources()
        outcome.leaseReturned = returned.withLock { $0 }
    }

    /// A frame whose client images the queue refuses would show old pixels as
    /// repaired. It is dropped, and the next one shows them. Neither waits for
    /// the image of a surface it does not show.
    @MainActor
    @Test func gpuDRM_aRefusedTransferLeavesItsFrameToRepeat() throws {
        let side = Self.side
        let renderNode = try requireProvisionedDrmRenderNode()
        let scene = try Scene()
        try withExclusiveVulkan {
            let drm = try requireValue(
                DrmDeviceLifetime(openingNode: renderNode), "could not open \(renderNode)")
            let gbm = try requireValue(GbmDeviceLifetime(drm: drm), "GBM rejected \(renderNode)")
            let core = try makeRenderCore(
                on: drm, applicationName: "RenderOwnerTests", resourceHost: scene.resourceHost)
            let target = try Self.outputBuffer(gbm: gbm, core: core)
            defer { core.waitForGpuIdle() }
            let presenter = Self.presenter(target, core: core)
            let receipt = ClientUploadReceipt()
            try Self.registerClientImage(
                Self.surface, core: core, receipt: receipt, returned: Lock(false))
            let unrelated = ClientUploadReceipt()
            try Self.registerClientImage(
                Self.surface + 1, core: core, receipt: unrelated, returned: Lock(false))
            let imageBytes = UInt64(side * side * 4)
            Self.attachOutput(core)
            core.adopt(scene.publication)

            let transfers = try requireValue(core.gpu.clientTransfers, "nothing was staged")
            let reset = unsafe transfers.api.vkResetFences
            unsafe transfers.api.vkResetFences = { _, _, _ in VK_ERROR_OUT_OF_HOST_MEMORY }
            #expect(!core.renderReady(backend: presenter, adopted: scene.publication))
            #expect(receipt.state == .pending)
            #expect(!core.isDeviceLost)
            #expect(core.clientUploadStats.pendingBytes == 2 * imageBytes)

            unsafe transfers.api.vkResetFences = reset
            #expect(
                try Self.shownCenter(
                    of: scene.publication, core: core, presenter: presenter) == Self.color)
            #expect(receipt.state == .accepted)
            #expect(unrelated.state == .pending)
            #expect(core.clientUploadStats.pendingBytes == imageBytes)
        }
    }

    private static func outputBuffer(
        gbm: GbmDeviceLifetime, core: RenderCore<VulkanRenderGPU>
    ) throws -> ScanoutBuffer {
        try requireValue(
            ScanoutBuffer.allocate(
                gbm: gbm, drmFormat: DrmFourcc.argb8888, width: UInt32(side), height: UInt32(side),
                modifiers: core.gpu.renderTargetDmaBufFormats
                    .filter { $0.format == DrmFourcc.argb8888 }.map(\.modifier),
                usage: .renderableOnly, device: core.gpu.device),
            "could not allocate the output's buffer")
    }

    private static func attachOutput(_ core: RenderCore<VulkanRenderGPU>) {
        core.attachOutputGeometry(
            outputID: 1, logicalX: 0, logicalY: 0, logicalWidth: Double(side),
            logicalHeight: Double(side), pixelWidth: UInt32(side), pixelHeight: UInt32(side),
            fractionalScale: 1)
    }

    private static func presenter(
        _ target: ScanoutBuffer, core: RenderCore<VulkanRenderGPU>
    ) -> DmaBufTestPresenter {
        DmaBufTestPresenter(
            target: VulkanFrameTarget(
                image: target.imageHandle, width: Int32(side), height: Int32(side),
                format: vulkanFormatForDrm(target.drmFormat),
                tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
                initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
                usageFlags: DmaBufImageUse.renderTarget.usage,
                queueFamily: core.gpu.device.graphicsQueueFamily, hasAlpha: true,
                kind: .clientBackingStore))
    }

    /// Show `publication` and return the pixel in the middle of the frame.
    private static func shownCenter(
        of publication: ScenePublication, core: RenderCore<VulkanRenderGPU>,
        presenter: DmaBufTestPresenter
    ) throws -> [UInt8] {
        var pixels: [UInt8]?
        var failed = false
        try requireTrue(
            core.requestFrameCopy(
                1,
                FrameCopyRequest(
                    outputID: 1, width: Int32(side), height: Int32(side), destination: .pixels)
            ) { event in
                if case .copied(let copied) = event { pixels = copied?.bytes() }
                if case .failed = event { failed = true }
            }, "could not ask for a frame copy")
        try requireTrue(
            core.renderReady(backend: presenter, adopted: publication), "the frame was refused")
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while pixels == nil, !failed, ContinuousClock.now < deadline {
            core.pollCaptureWork()
            sched_yield()
        }
        let composed = try requireValue(pixels, "the frame copy did not finish")
        let center = (side / 2 * side + side / 2) * 4
        return Array(composed[center..<center + 4])
    }

    /// Have a client on another thread fill storage the renderer makes, and
    /// register what it staged.
    private static func registerClientImage(
        _ surface: UInt64, core: RenderCore<VulkanRenderGPU>, receipt: ClientUploadReceipt,
        returned: Lock<Bool>
    ) throws {
        let staging = try requireValue(
            core.makeClientStaging(byteCount: side * side * 4), "the renderer stages no images")
        let upload = try onAnotherThread {
            let lease = Lease(returned: returned)
            let mapped = unsafe mmap(
                nil, staging.byteCount, PROT_READ | PROT_WRITE, MAP_SHARED, staging.descriptor, 0)
            try requireTrue(unsafe mapped != MAP_FAILED, "could not map the staging")
            let bytes = unsafe UnsafeMutableRawBufferPointer(
                start: mapped, count: staging.byteCount)
            for index in 0..<staging.byteCount {
                unsafe bytes[index] = color[index % 4]
            }
            unsafe munmap(mapped, staging.byteCount)
            return try requireValue(
                ClientUpload(
                    staging: staging, width: side, height: side, stride: side * 4,
                    format: .premultipliedBGRA, rows: nil, lease: lease, receipt: receipt),
                "could not describe the upload")
        }
        try requireTrue(
            core.registerClientUpload(clientSurfaceID: surface, upload: upload),
            "the renderer refused the upload")
    }

    /// What a client wants back once the renderer has read its image.
    private final class Lease: Sendable {
        private let returned: Lock<Bool>
        init(returned: Lock<Bool>) { self.returned = returned }
        deinit { returned.withLock { $0 = true } }
    }

    /// Run `work` on another thread and wait for it here. Work that needs
    /// this thread never finishes, and fails rather than waiting forever.
    private static func onAnotherThread<Value: Sendable>(
        _ work: @escaping @Sendable () throws -> Value
    ) throws -> Value {
        let result = Lock<Result<Value, any Error>?>(nil)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue(label: "RenderOwnerTests").async {
            let value = Result { try work() }
            result.withLock { $0 = value }
            finished.signal()
        }
        try requireTrue(
            finished.wait(timeout: .now() + 60) == .success,
            "the work waited for the thread that asked for it")
        return try requireValue(result.withLock { $0 }, "the work has no result").get()
    }
}
