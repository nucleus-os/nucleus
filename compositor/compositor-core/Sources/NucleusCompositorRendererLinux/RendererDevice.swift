import Glibc
package import NucleusAppHostProtocols
import NucleusDiagnostics
package import NucleusRenderModel
internal import NucleusRenderer
internal import NucleusRendererVulkan
internal import Vulkan
internal import VulkanC

/// One connected output's hardware facts, as an output backend proposes it.
package struct ConnectedOutput: Sendable, Equatable {
    package var topologyGeneration: UInt64
    package var id: UInt64
    /// The kernel's connector name: `DP-1`, `HDMI-A-1`, `eDP-1`.
    package var name: String
    package var make: String
    package var model: String
    package var serial: String
    package var pixelWidth: UInt32
    package var pixelHeight: UInt32
    package var refreshMhz: Int32
    package var physicalWidthMM: Int32
    package var physicalHeightMM: Int32
    package var adaptiveSyncCapable: Bool
    package var crtcID: UInt32
    package var primaryPlaneID: UInt32
    package var cursorPlaneID: UInt32
    /// Whether the backend drives the output now under its last attachment.
    /// False once a session pause retired it or a resume left its kernel
    /// state unknown, so the output attaches again.
    package var driven: Bool

    package init(
        topologyGeneration: UInt64, id: UInt64, name: String, make: String = "",
        model: String = "", serial: String = "", pixelWidth: UInt32, pixelHeight: UInt32,
        refreshMhz: Int32, physicalWidthMM: Int32, physicalHeightMM: Int32,
        adaptiveSyncCapable: Bool, crtcID: UInt32, primaryPlaneID: UInt32,
        cursorPlaneID: UInt32, driven: Bool
    ) {
        self.topologyGeneration = topologyGeneration
        self.id = id
        self.name = name
        self.make = make
        self.model = model
        self.serial = serial
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshMhz = refreshMhz
        self.physicalWidthMM = physicalWidthMM
        self.physicalHeightMM = physicalHeightMM
        self.adaptiveSyncCapable = adaptiveSyncCapable
        self.crtcID = crtcID
        self.primaryPlaneID = primaryPlaneID
        self.cursorPlaneID = cursorPlaneID
        self.driven = driven
    }
}

/// Every connected output, discovered without changing what is applied.
package struct OutputTopologyProposal: Sendable, Equatable {
    package let generation: UInt64
    package let outputs: [ConnectedOutput]

    package init(generation: UInt64, outputs: [ConnectedOutput]) {
        self.generation = generation
        self.outputs = outputs
    }
}

/// Why an output could not attach.
package enum OutputAttachFailure: Error, Sendable, Equatable, CustomStringConvertible {
    /// The session is paused or the device failed.
    case backendInactive
    /// The output is not part of the current topology proposal.
    case staleProposal
    /// The kernel refused the mode.
    case modeRejected
    /// The connector or CRTC lacks an atomic property presentation needs.
    case missingAtomicProperties
    /// The primary plane cannot wait on a render fence.
    case missingRenderFence
    /// No buffer layout is both scanned out by the plane and rendered to.
    case noScanoutFormat
    /// A scanout buffer could not be allocated.
    case scanoutAllocationFailed
    /// A previous binding's flip has not retired yet.
    case priorFlipPending

    package var description: String {
        switch self {
        case .backendInactive: "the output backend is not active"
        case .staleProposal: "the output is not in the current topology proposal"
        case .modeRejected: "the kernel refused the mode"
        case .missingAtomicProperties: "required atomic properties are unavailable"
        case .missingRenderFence: "the primary plane lacks IN_FENCE_FD"
        case .noScanoutFormat: "no scanout format is also a render target"
        case .scanoutAllocationFailed: "scanout buffer allocation failed"
        case .priorFlipPending: "the previous binding's flip has not retired"
        }
    }
}

/// Result of a nonblocking KMS lifetime transition. Draining is not an error:
/// the compositor keeps the DRM fd in its reactor and retries after the kernel
/// retires the outstanding presentation state. This covers both an explicitly
/// tracked page flip and an atomic disable rejected with `EBUSY`.
package enum RendererRetirementResult: Sendable, Equatable {
    case complete
    case draining
    case failed
}

enum DrmBackendState {
    case resuming
    case active(OutputTopologySnapshot)
    case pausing
    case inactive
    case failed(String)

    var admitsPresentation: Bool {
        if case .active = self { return true }
        return false
    }
}

package struct CompositeFenceTelemetry:
    Sendable, Equatable
{
    package var clientAcquireFenceCount: UInt64 = 0
    package var latestClientAcquireSignalNs: UInt64?
    package var renderCompleteNs: UInt64?
    package var gpuElapsedNs: UInt64?

    package init() {}
}

func logRendererDrm(_ message: String) {
    NucleusLogger(subsystem: "renderer-drm").error(message)
}

func rendererErrno() -> Int32 {
    unsafe __errno_location().pointee
}

func rendererMonotonicNowNs() -> UInt64 {
    var timestamp = timespec(tv_sec: 0, tv_nsec: 0)
    unsafe clock_gettime(CLOCK_MONOTONIC, &timestamp)
    return UInt64(timestamp.tv_sec)
        &* 1_000_000_000
        &+ UInt64(timestamp.tv_nsec)
}

func logScanout(_ message: String) {
    NucleusLogger(subsystem: "scanout").debug(message)
}

@MainActor
extension DRMScanoutPresenter {
    package static func create(
        drmDeviceFd: Int32,
        enableValidation: Bool,
        store: RetainedTreeStore,
        resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink
    ) -> DRMScanoutPresenter? {
        var deviceStat = stat()
        guard unsafe fstat(drmDeviceFd, &deviceStat) == 0
        else { return nil }
        let deviceID = UInt64(deviceStat.st_rdev)
        let targetMajor = Int64(
            ((deviceID >> 8) & 0xfff)
                | ((deviceID >> 32) & ~0xfff))
        let targetMinor = Int64(
            (deviceID & 0xff)
                | ((deviceID >> 12) & ~0xff))
        logRendererDrm(
            "selecting Vulkan device matching DRM primary \(targetMajor):\(targetMinor) "
                + "validation=\(enableValidation)")
        guard
            let bootstrap = VulkanBootstrap.create(
                applicationName: "Nucleus Compositor",
                enableValidation: enableValidation)
        else {
            logRendererDrm(
                "Vulkan instance bootstrap failed validation=\(enableValidation)")
            return nil
        }
        guard
            let core = RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap,
                qualification: .platformProbe {
                    instance, physicalDevice, _ in
                    guard
                        let raw = unsafe vkGetInstanceProcAddr(
                            instance.vkInstance,
                            "vkGetPhysicalDeviceProperties2")
                    else { return false }
                    let getProperties = unsafe unsafeBitCast(
                        raw,
                        to: PFN_vkGetPhysicalDeviceProperties2
                            .self)
                    var drm =
                        unsafe VkPhysicalDeviceDrmPropertiesEXT()
                    unsafe drm.sType =
                        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRM_PROPERTIES_EXT
                    var properties =
                        unsafe VkPhysicalDeviceProperties2()
                    unsafe properties.sType =
                        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2
                    withUnsafeMutablePointer(to: &drm) {
                        drmPointer in
                        unsafe properties.pNext =
                            UnsafeMutableRawPointer(drmPointer)
                        unsafe getProperties(
                            physicalDevice.vkPhysicalDevice,
                            &properties)
                    }
                    let hasPrimary = unsafe drm.hasPrimary != 0
                    let primaryMajor = unsafe drm.primaryMajor
                    let primaryMinor = unsafe drm.primaryMinor
                    let hasRender = unsafe drm.hasRender != 0
                    let renderMajor = unsafe drm.renderMajor
                    let renderMinor = unsafe drm.renderMinor
                    let matches =
                        hasPrimary
                        && primaryMajor == targetMajor
                        && primaryMinor == targetMinor
                    logRendererDrm(
                        "Vulkan candidate primary="
                            + "\(hasPrimary ? "\(primaryMajor):\(primaryMinor)" : "none") "
                            + "render=\(hasRender ? "\(renderMajor):\(renderMinor)" : "none") "
                            + "match=\(matches)")
                    return matches
                },
                store: store,
                resourceHost: resourceHost,
                asyncRenderWakeSink: asyncRenderWakeSink)
        else {
            logRendererDrm(
                "no Vulkan device matched the selected DRM primary node")
            return nil
        }
        guard
            let gbm = GbmDevice(
                borrowingFd: drmDeviceFd),
            let gbmHandle = unsafe gbm.handle
        else {
            logRendererDrm(
                "gbm_create_device failed errno=\(rendererErrno())")
            return nil
        }
        let caps = DrmCapabilities.discover(
            fd: drmDeviceFd)
        logRendererDrm(
            "Vulkan and GBM initialized on selected DRM device "
                + "kernel_timestamp_monotonic=\(caps.timestampMonotonic)")
        let drmDevice = DrmDeviceLifetime(
            fileDescriptor: drmDeviceFd)
        return unsafe DRMScanoutPresenter(
            core: core,
            gbm: consume gbm,
            gbmHandle: gbmHandle,
            drmDevice: drmDevice,
            drmCaps: caps)
    }
}
