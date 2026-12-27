#if os(Windows)
import Foundation
import FrameExecution
import NucleusApp
import NucleusDiagnostics
import NucleusRendering
import RenderModel
import Renderer
import RendererD3D12
import RendererVulkan
import Vulkan
import VulkanC
import WinSDK

extension WindowsGraphicsRequest {
    func candidates(
        packaged: [WindowsGraphicsPath],
        requested: String? = ProcessInfo.processInfo.environment["NUCLEUS_WINDOWS_GRAPHICS"]
    ) -> [WindowsGraphicsPath] {
        // A launch check must exercise the named API. Never silently override
        // an application's required path or qualify a fallback instead.
        if let requested {
            guard let path = WindowsGraphicsPath(rawValue: requested), packaged.contains(path)
            else { return [] }
            if case .required(let required) = self, required != path { return [] }
            return [path]
        }
        switch self {
        case .required(let path):
            return packaged.contains(path) ? [path] : []
        case .automatic(let preferences):
            var remaining = packaged
            var ordered: [WindowsGraphicsPath] = []
            for path in preferences {
                if let index = remaining.firstIndex(of: path) {
                    ordered.append(remaining.remove(at: index))
                }
            }
            return ordered + remaining
        }
    }
}

/// One window's swapchain, as the render thread drives it.
protocol WindowsSwapchain: PresentationBackend {
    /// Replace the swapchain with one of `width` × `height` pixels.
    func configure(width: Int32, height: Int32, hasAlpha: Bool) -> Bool
    var lastExtentWidth: Int32 { get }
    var lastExtentHeight: Int32 { get }
    /// When the next frame's content is meant to show.
    var targetPresentationNanoseconds: UInt64? { get set }
}

extension SwapchainPresenter: WindowsSwapchain {}
extension D3D12Presenter: WindowsSwapchain {}

/// A graphics path's device and the renderer on it.
protocol WindowsGraphicsDevice: AnyObject {
    associatedtype GPU: RenderDevice & GraphiteDrawing
    associatedtype Swapchain: WindowsSwapchain where Swapchain.DrawingTarget == GPU.FrameTarget

    var core: RenderCore<GPU> { get }
    /// Have submissions report how long the GPU took over them.
    func timeSubmissions()
    /// Let go of the lost device and bring up another, once no swapchain is
    /// left on the lost one. False when none comes up; the core stays stopped.
    func replaceLostDevice() -> Bool
    /// A swapchain on the window of `geometry`, which outlives it.
    func makeSwapchain(output: UInt64, on geometry: WindowsGeometry, audited: Bool) -> Swapchain?

    /// The adapter applications draw their views' images on, or nil when
    /// this device cannot show them.
    var imageAdapter: UInt64? { get }
    /// Show `image` as the content of client surface `surface`. False when
    /// the device did not take it.
    func show(_ image: D3D12ClientImage, on surface: UInt64) -> Bool
    func releaseImages(of surface: UInt64)
}

extension WindowsGraphicsDevice
where GPU: GraphiteImageExchange, GPU.ClientImage == D3D12ClientImage {
    func show(_ image: D3D12ClientImage, on surface: UInt64) -> Bool {
        core.registerClientSurfaceImage(
            clientSurfaceID: surface, image: image, width: UInt32(image.width),
            height: UInt32(image.height), contentGeneration: core.freshContentGeneration())
    }
}

extension WindowsGraphicsDevice where GPU: GraphiteImageExchange {
    func releaseImages(of surface: UInt64) { core.releaseSurfaceTexture(clientSurfaceID: surface) }
}

final class WindowsVulkanDevice: WindowsGraphicsDevice {
    let core: RenderCore<VulkanRenderGPU>
    private var images = VulkanD3D12Images()
    private var bootstrap: VulkanBootstrap

    /// An instance and how it judges which device presents to windows.
    private static func makeBootstrap() -> (VulkanBootstrap, VulkanPresentationQualification)? {
        let log = NucleusLogger(subsystem: "windows-render")
        guard
            let bootstrap = VulkanBootstrap.create(
                applicationName: "Nucleus", pipelineCache: .user(), presentation: .swapchain)
        else {
            log.error("no Vulkan 1.4 instance with Win32 presentation")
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
                resourceHost: resourceHost, asyncRenderWakeSink: wake)
        else {
            NucleusLogger(subsystem: "windows-render").error(
                "no Vulkan device presents to Win32 windows and records with Graphite")
            return nil
        }
        self.bootstrap = bootstrap
        self.core = core
    }

    var imageAdapter: UInt64? { core.gpu.lentImageAdapter }

    func show(_ image: D3D12ClientImage, on surface: UInt64) -> Bool {
        core.registerClientSurfaceImage(
            clientSurfaceID: surface, image: images.client(image), width: UInt32(image.width),
            height: UInt32(image.height), contentGeneration: core.freshContentGeneration())
    }

    /// Vulkan frames always do.
    func timeSubmissions() {}

    func replaceLostDevice() -> Bool {
        guard let (replacement, qualification) = Self.makeBootstrap(),
            core.replaceLostDevice(bootstrap: replacement, qualification: qualification)
        else { return false }
        bootstrap = replacement
        images = VulkanD3D12Images()
        return true
    }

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

final class WindowsDirect3D12Device: WindowsGraphicsDevice {
    let core: RenderCore<D3D12RenderGPU>

    init?(resourceHost: SwiftResourceHost, wake: any AsyncRenderWakeSink) {
        guard let gpu = D3D12RenderGPU(cacheDirectory: PipelineCacheDirectory.user()),
            let core = RenderCore(gpu: gpu, resourceHost: resourceHost, asyncRenderWakeSink: wake)
        else {
            NucleusLogger(subsystem: "windows-render").error(
                "no Direct3D 12 device records with Graphite")
            return nil
        }
        self.core = core
    }

    func timeSubmissions() { core.gpu.timesSubmissions = true }

    var imageAdapter: UInt64? { core.gpu.adapterIdentifier }

    func replaceLostDevice() -> Bool {
        core.gpu.releaseLostDevice()
        guard let gpu = D3D12RenderGPU(cacheDirectory: PipelineCacheDirectory.user()) else {
            return false
        }
        return core.replaceLostDevice(with: gpu)
    }

    func makeSwapchain(
        output: UInt64, on geometry: WindowsGeometry, audited: Bool
    ) -> D3D12Presenter? {
        guard let window = unsafe UnsafeMutableRawPointer(bitPattern: geometry.window) else {
            return nil
        }
        return unsafe D3D12Presenter(gpu: core.gpu, outputID: output, window: window)
    }
}
#endif
