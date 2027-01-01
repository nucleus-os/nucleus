internal import DmaBufLayout
import Drm
import Foundation
import Glibc
import PaintingVulkan
import RenderModel
import SkiaGraphiteBridge
internal import BitmeadowSynchronization
import Testing
import Vulkan
import VulkanC

@testable import Renderer
@testable import RendererVulkan

/// The process Vulkan loader and installed ICDs are shared by every suite in this
/// test product. Swift Testing runs suites concurrently, but concurrent loader
/// initialization has crashed inside `vkGetInstanceProcAddr`/ICD discovery on the
/// mandatory Linux lane. Keep each complete instance → device → Graphite lifetime
/// exclusive so teardown finishes before another suite initializes the loader.
private let requiredVulkanGraphiteGate = VulkanGraphiteTestGate()

private final class VulkanGraphiteTestGate: Sendable {
    /// The gate carries no state; it serializes the lifetimes themselves.
    private let mutex = Lock<Void>(())

    func withLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        try mutex.withLock { _ in try body() }
    }
}

/// Run `body` while no other suite in this product initializes the Vulkan
/// loader or holds a device.
func withExclusiveVulkan<Result>(_ body: () throws -> Result) rethrows -> Result {
    try requiredVulkanGraphiteGate.withLock(body)
}

enum VulkanLaneTestFailure: Error, CustomStringConvertible {
    case instance(VkRequirements.PresentationMode)
    case physicalDevice(VkRequirements.PresentationMode)
    case logicalDevice(VkRequirements.PresentationMode)
    case graphiteContext
    case graphiteRecorder
    case requirement(String)

    var description: String {
        switch self {
        case .instance(let mode):
            "could not create the required \(mode) Vulkan instance"
        case .physicalDevice(let mode):
            "no physical device satisfies the required \(mode) Vulkan contract"
        case .logicalDevice(let mode):
            "could not create the required \(mode) Vulkan device"
        case .graphiteContext:
            "Skia Graphite rejected the required Vulkan device"
        case .graphiteRecorder:
            "Skia Graphite could not create a recorder"
        case .requirement(let message):
            message
        }
    }
}

/// The DRM render node Collider provisions for the mandatory GPU+GBM lane.
///
/// An absent variable means this run is not the provisioned lane — the case is
/// cancelled rather than recorded as a failure. Everything downstream of this gate
/// stays a hard requirement: once Collider names a node, the lane must work.
func requireProvisionedDrmRenderNode() throws -> String {
    guard
        let path = ProcessInfo.processInfo.environment[
            "BITMEADOW_TEST_DRM_RENDER_NODE"],
        !path.isEmpty
    else {
        try Test.cancel(
            "BITMEADOW_TEST_DRM_RENDER_NODE is not provisioned; the DRM lane runs only under Collider on a machine with a render node"
        )
    }
    return path
}

func requireValue<T>(
    _ value: @autoclosure () -> T?,
    _ message: @autoclosure () -> String
) throws -> T {
    guard let value = value() else {
        throw VulkanLaneTestFailure.requirement(message())
    }
    return value
}

func requireTrue(
    _ condition: @autoclosure () -> Bool,
    _ message: @autoclosure () -> String
) throws {
    guard condition() else {
        throw VulkanLaneTestFailure.requirement(message())
    }
}

func keepAlive<T: ~Copyable>(_ value: borrowing T) {}

/// What brings up the GPU whose render node `drm` opened.
func makeBootstrap(
    on drm: DrmDeviceLifetime, applicationName: String, enableValidation: Bool = false
) throws -> (VulkanBootstrap, VulkanPresentationQualification) {
    let identity = try ScanoutBufferTests.renderNodeIdentity(drm.fileDescriptor)
    let bootstrap = try requireValue(
        VulkanBootstrap.create(
            applicationName: applicationName, pipelineCache: nil, presentation: .dmaBuf,
            enableValidation: enableValidation),
        "Vulkan bootstrap failed")
    return (
        bootstrap,
        unsafe .platformProbe { getProperties, physicalDevice, _ in
            unsafe ScanoutBufferTests.physicalDevice(
                physicalDevice, belongsToRenderNode: identity, getProperties: getProperties)
        }
    )
}

/// A render core on the GPU whose render node `drm` opened. The caller owns it.
func makeRenderCore(
    on drm: DrmDeviceLifetime, applicationName: String, enableValidation: Bool = false,
    resourceHost: SwiftResourceHost,
    makeComposer: @escaping RenderCore<VulkanRenderGPU>.ComposerMaker = {
        VulkanFrameComposer($0, $1)
    }
) throws -> RenderCore<VulkanRenderGPU> {
    let (bootstrap, qualification) = try makeBootstrap(
        on: drm, applicationName: applicationName, enableValidation: enableValidation)
    return try requireValue(
        RenderCore<VulkanRenderGPU>.create(
            bootstrap: bootstrap, qualification: qualification, resourceHost: resourceHost,
            asyncRenderWakeSink: RendererTestWakeSink(), makeComposer: makeComposer),
        "no Vulkan render core on the provisioned render node")
}

extension VulkanDeviceLifetime {
    /// The DMA-BUF formats and modifiers the device imports for `use`.
    func dmaBufFormats(_ use: DmaBufImageUse) -> [DmaBufFormatModifier] {
        unsafe queryDmaBufFormats(
            physicalDevice: physicalDevice, instanceDispatch: instance.dispatch, use: use)
    }
}

/// Bring up the required Vulkan device and a Graphite context and recorder
/// over it, and run `body` with them. The context and recorder retain the
/// device; each lane's whole lifetime is exclusive.
func withRequiredVulkanGraphite<Result>(
    presentation: VkRequirements.PresentationMode,
    applicationName: String,
    labelPasses: Bool = false,
    queueFamilyQualification: VulkanQueuePresentationProbe? = nil,
    _ body: (
        VulkanDeviceLifetime,
        bitmeadow.skia.GraphiteContext,
        bitmeadow.skia.Recorder
    ) throws -> Result
) throws -> Result {
    try requiredVulkanGraphiteGate.withLock {
        let contract = VkRequirements.contract(for: presentation)
        guard
            let instance = unsafe VulkanInstanceLifetime.create(
                base: VK.loadBaseDispatch(),
                applicationName: applicationName,
                contract: contract,
                enableValidation: VulkanFrameCapture.enabled || labelPasses
            )
        else {
            throw VulkanLaneTestFailure.instance(presentation)
        }
        guard
            let selection = unsafe VulkanDeviceLifetime.selectPhysicalDevice(
                instance: instance,
                contract: contract,
                queueFamilyPresentationSupport: queueFamilyQualification
            )
        else {
            throw VulkanLaneTestFailure.physicalDevice(presentation)
        }
        guard
            let device = unsafe VulkanDeviceLifetime.create(
                selection: selection)
        else {
            throw VulkanLaneTestFailure.logicalDevice(presentation)
        }
        let context = unsafe device.makeGraphiteContext(
            contract: selection.contract, pipelineCachePath: nil)
        guard unsafe context.isValid() else {
            throw VulkanLaneTestFailure.graphiteContext
        }
        if VulkanFrameCapture.enabled || labelPasses {
            try requireTrue(unsafe context.labelRenderPasses(), "no Vulkan capture labels")
        }
        let recorder = unsafe context.makeRecorder()
        guard unsafe recorder.isValid() else {
            throw VulkanLaneTestFailure.graphiteRecorder
        }
        return try unsafe body(device, context, recorder)
    }
}
