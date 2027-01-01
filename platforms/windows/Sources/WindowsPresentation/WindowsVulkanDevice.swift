#if os(Windows)
import FrameExecution
import BitmeadowDiagnostics
import BitmeadowRendering
import PaintingVulkan
import RenderModel
import Renderer
import RendererVulkan
import Vulkan
import VulkanC
import WinSDK
import WindowsImages

/// The device every window draws and presents with, and the renderer on it.
final class WindowsVulkanDevice {
    let core: RenderCore<VulkanRenderGPU>
    private var timelines = LentTimelines()
    private var bootstrap: VulkanBootstrap

    /// An instance and how it judges which device presents to windows.
    private static func makeBootstrap() -> (VulkanBootstrap, VulkanPresentationQualification)? {
        let log = BitmeadowLogger(subsystem: "windows-render")
        guard
            let bootstrap = VulkanBootstrap.create(
                applicationName: "Bitmeadow", pipelineCache: .user(), presentation: .swapchain)
        else {
            log.error("no Vulkan 1.3 instance with Win32 presentation")
            return nil
        }
        guard let qualification = bootstrap.win32Presentation() else {
            log.error("the Vulkan instance cannot query Win32 presentation")
            return nil
        }
        return (bootstrap, qualification)
    }

    init?(resourceHost: SwiftResourceHost, wake: any AsyncRenderWakeSink) {
        guard let (bootstrap, qualification) = Self.makeBootstrap() else { return nil }
        guard
            let core = RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap, qualification: qualification,
                resourceHost: resourceHost, asyncRenderWakeSink: wake,
                makeComposer: { VulkanFrameComposer($0, $1) })
        else {
            BitmeadowLogger(subsystem: "windows-render").error(
                "no Vulkan device presents to Win32 windows and draws their frames")
            return nil
        }
        self.bootstrap = bootstrap
        self.core = core
    }

    /// Let go of the lost device and bring up another, once no swapchain is
    /// left on the lost one. False when none comes up. The core stays stopped.
    func replaceLostDevice() -> Bool {
        guard let (replacement, qualification) = Self.makeBootstrap(),
            core.replaceLostDevice(bootstrap: replacement, qualification: qualification)
        else { return false }
        bootstrap = replacement
        timelines = LentTimelines()
        return true
    }

    /// Show `frame` as the content of client surface `surface`. False when the
    /// device did not take it.
    func show(_ frame: SharedImageFrame, on surface: UInt64) -> Bool {
        let image = unsafe VulkanClientImage(
            width: frame.width, height: frame.height, memory: frame.memory,
            timeline: frame.timeline, drawn: frame.drawn, owner: frame.owner,
            timelines: timelines, giveBack: frame.onRelease)
        return core.registerClientSurfaceImage(
            clientSurfaceID: surface, image: image, width: UInt32(image.width),
            height: UInt32(image.height), contentGeneration: core.freshContentGeneration())
    }

    /// A swapchain on the window of `geometry`, which outlives it.
    func makeSwapchain(
        output: UInt64, on geometry: WindowsGeometry, audited: Bool
    ) -> SwapchainPresenter? {
        guard let window = unsafe HWND(bitPattern: geometry.window),
            let instance = unsafe HINSTANCE(bitPattern: geometry.instance)
        else { return nil }
        guard
            let surface = unsafe bootstrap.createSurface(
                over: WindowsWindowReference(window),
                { vulkan, dispatch in
                    guard let create = unsafe dispatch.vkCreateWin32SurfaceKHR else {
                        return nil
                    }
                    var info = unsafe VkWin32SurfaceCreateInfoKHR()
                    unsafe info.sType = VK_STRUCTURE_TYPE_WIN32_SURFACE_CREATE_INFO_KHR
                    unsafe info.hinstance = instance
                    unsafe info.hwnd = window
                    var surface: VkSurfaceKHR?
                    guard unsafe create(vulkan, &info, nil, &surface) == VK_SUCCESS else {
                        return nil
                    }
                    return unsafe surface
                })
        else { return nil }
        return SwapchainPresenter(
            gpu: core.gpu, outputID: output, surface: surface,
            audit: audited ? SwapchainAudit() : nil)
    }
}

/// The window a Vulkan surface presents to. The host destroys the window
/// only after its output, and with it the surface, is released.
@safe private final class WindowsWindowReference {
    let window: HWND

    init(_ window: HWND) {
        unsafe self.window = window
    }
}
#endif
