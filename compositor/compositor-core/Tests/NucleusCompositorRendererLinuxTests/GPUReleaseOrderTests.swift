import Glibc
import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import NucleusCompositorRendererLinux
@testable import NucleusRenderer
@testable import NucleusRendererVulkan

// Every object built on a Vulkan device retains it, so no order of releases
// reaches a destroyed device. Each case builds a render core on a device with
// the Khronos validation layer, leaves Graphite work in flight, and releases
// the core, Graphite's recorder, surface, upload texture, and snapshot image,
// and a device fence in one order; on a hardware GPU, also an exportable
// render semaphore and the acquire semaphore imported from its sync_file,
// which Mesa's software driver cannot export. The layer must report no error,
// and the device and instance must end with the last of them.
@MainActor
@Suite(.serialized) struct GPUReleaseOrderTests {
    /// The objects each case builds, by index, as the orders name them.
    enum Held: Int, CaseIterable, Sendable {
        case core, recorder, surface, uploadTexture, image, fence, renderSync, acquire
    }

    nonisolated static let orders: [[Held]] = [
        // The GPU's owner first, then the rest in each direction.
        [.core, .recorder, .surface, .uploadTexture, .image, .fence, .renderSync, .acquire],
        [.core, .acquire, .renderSync, .fence, .image, .uploadTexture, .surface, .recorder],
        // The GPU's owner last.
        [.recorder, .surface, .uploadTexture, .image, .fence, .renderSync, .acquire, .core],
        [.acquire, .renderSync, .fence, .image, .uploadTexture, .surface, .recorder, .core],
        // Interleaved.
        [.image, .core, .fence, .recorder, .acquire, .surface, .renderSync, .uploadTexture],
        [.surface, .acquire, .core, .uploadTexture, .renderSync, .recorder, .image, .fence],
    ]

    /// Retains a C++ value so it releases when its slot does.
    @safe private final class Box<Value> {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    @safe private final class OwnedFence {
        let fence: VkOwned<VkFence>
        init(_ fence: consuming VkOwned<VkFence>) { unsafe self.fence = fence }
    }

    @Test(arguments: orders)
    func gpuHeadless_releasesInAnyOrderWithoutValidationErrors(_ order: [Held]) throws {
        try Self.release(in: order, syncFiles: false)
    }

    @Test(arguments: orders)
    func gpuDRM_releasesInAnyOrderWithoutValidationErrors(_ order: [Held]) throws {
        _ = try requireProvisionedDrmRenderNode()
        try Self.release(in: order, syncFiles: true)
    }

    /// A failed submission makes the core replace its Graphite context while
    /// objects of the old one may live on; they keep the device alive.
    @Test(arguments: [orders[0], orders[3]])
    func gpuHeadless_releasesAfterTheCoreReplacesItsContext(_ order: [Held]) throws {
        try Self.release(in: order, syncFiles: false, replacingContext: true)
    }

    /// The report the release cases read counts what the layer finds: a
    /// call the layer rejects is an error in it.
    @Test func gpuHeadless_validationCountsTheLayersErrors() throws {
        try withExclusiveVulkan {
            let bootstrap = try requireValue(
                VulkanBootstrap.create(
                    applicationName: "GPUReleaseOrderTests", pipelineCache: nil,
                    presentation: .headless, enableValidation: true),
                "could not create a Vulkan instance with the validation layer")
            let instance = bootstrap.instance
            let validation = try requireValue(
                instance.validation, "the validation layer is not reporting")
            #expect(validation.errorCount == 0)
            // A null count is a parameter error the layer reports and then
            // does not pass down to the driver.
            _ = unsafe instance.dispatch.vkEnumeratePhysicalDevices?(instance.handle, nil, nil)
            #expect(validation.errorCount == 1)
        }
    }

    private static func release(
        in order: [Held], syncFiles: Bool, replacingContext: Bool = false
    ) throws {
        let order = syncFiles ? order : order.filter { $0 != .renderSync && $0 != .acquire }
        try withExclusiveVulkan {
            weak var instance: VulkanInstanceLifetime?
            weak var device: VulkanDeviceLifetime?
            var report: VulkanValidationReport?
            do {
                var slots = try build(
                    syncFiles: syncFiles, instance: &instance, device: &device, report: &report)
                if replacingContext,
                    let core = slots[Held.core.rawValue] as? RenderCore<VulkanRenderGPU>
                {
                    #expect(core.recreateGraphiteRenderer(), "the core replaces its context")
                }
                for held in order {
                    slots[held.rawValue] = nil
                    if held != order.last {
                        #expect(device != nil, "the device outlives \(held)")
                    }
                }
            }
            let validation = try requireValue(report, "the validation layer is not reporting")
            #expect(validation.errorCount == 0, "validation errors releasing in \(order)")
            #expect(device == nil, "the device ends with its last object")
            #expect(instance == nil, "the instance ends with its device")
        }
    }

    /// Bring up a validated render core and every object a case releases.
    private static func build(
        syncFiles: Bool,
        instance: inout VulkanInstanceLifetime?, device: inout VulkanDeviceLifetime?,
        report: inout VulkanValidationReport?
    ) throws -> [AnyObject?] {
        let bootstrap = try requireValue(
            VulkanBootstrap.create(
                applicationName: "GPUReleaseOrderTests", pipelineCache: nil,
                // The compositor's contract imports and exports sync_files.
                presentation: syncFiles ? .platformDefault : .headless,
                enableValidation: true),
            "could not create a Vulkan instance with the validation layer")
        let resourceHost = SwiftResourceHost()
        let core = try requireValue(
            RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap, qualification: .none,
                store: RetainedTreeStore(resourceHost: resourceHost),
                resourceHost: resourceHost, asyncRenderWakeSink: RendererTestWakeSink()),
            "could not bring up the render core")
        let gpu = core.gpu
        instance = gpu.device.instance
        device = gpu.device
        report = gpu.device.instance.validation

        // A render semaphore the queue signals, and the acquire semaphore
        // imported from its sync_file, as a client's would be.
        var syncObjects: (DrmRenderSync, ClientAcquireSemaphore)?
        if syncFiles {
            let renderSync = try requireValue(
                DrmRenderSync(device: gpu.device), "could not create a render semaphore")
            var signal: VkSemaphore? = unsafe renderSync.semaphore
            let submitted = withUnsafePointer(to: &signal) { signalPointer in
                var info = unsafe VkSubmitInfo()
                unsafe info.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO
                unsafe info.signalSemaphoreCount = 1
                unsafe info.pSignalSemaphores = signalPointer
                return unsafe gpu.device.dispatch.vkQueueSubmit?(
                    gpu.device.graphicsQueue, 1, &info, nil) == VK_SUCCESS
            }
            defer { gpu.waitForIdle() }
            try requireTrue(submitted, "could not signal the render semaphore")
            try requireTrue(renderSync.exportSyncFd(), "could not export the render sync_file")
            let acquire = try requireValue(
                gpu.importClientAcquire(consumingSyncFd: dup(renderSync.syncFd)),
                "could not import the acquire semaphore")
            syncObjects = (renderSync, acquire)
        }

        // Graphite objects, with a recording still in flight on the queue.
        let recorder = unsafe gpu.graphiteContext.makeRecorder()
        try requireTrue(unsafe recorder.isValid(), "could not create a recorder")
        let surface = unsafe recorder.makeOffscreenSurface(64, 64, .standard)
        try requireTrue(unsafe surface.isValid(), "could not create a surface")
        unsafe surface.getCanvas().clear(nucleus.skia.Color(r: 0, g: 0.5, b: 1, a: 1))
        let image = unsafe surface.snapshotImage()
        try requireTrue(unsafe image.isValid(), "could not snapshot the surface")
        let uploadTexture = unsafe recorder.makeUploadTextureBGRA(16, 16, false)
        try requireTrue(unsafe uploadTexture.isValid(), "could not create an upload texture")
        let recording = unsafe recorder.snapRecording()
        let result = unsafe gpu.submitOffscreen(
            recording, waitingOnClientSurfaces: [], submissionSerial: 1)
        try requireTrue(result.isOk(), "could not submit the recording")

        guard let created = unsafe gpu.device.createFence() else {
            throw VulkanLaneTestFailure.requirement("could not create a fence")
        }
        let fence = unsafe OwnedFence(created)

        var slots = [AnyObject?](repeating: nil, count: Held.allCases.count)
        slots[Held.core.rawValue] = core
        slots[Held.recorder.rawValue] = unsafe Box(recorder)
        slots[Held.surface.rawValue] = unsafe Box(surface)
        slots[Held.uploadTexture.rawValue] = unsafe Box(uploadTexture)
        slots[Held.image.rawValue] = unsafe Box(image)
        slots[Held.fence.rawValue] = fence
        slots[Held.renderSync.rawValue] = syncObjects?.0
        slots[Held.acquire.rawValue] = syncObjects?.1
        return slots
    }
}
