// The process's render stack on Windows: one Vulkan device and Graphite
// context that every window presents from, the text system, and the retained
// tree each window's scene commits into. Each window presents through its own
// swapchain over its HWND, which `makeOutput` creates.

#if os(Windows)
package import NucleusApp
import AppHostBundle
import NucleusDiagnostics
package import Layers
import RenderHost
import RenderModel
import Renderer
import RendererVulkan
import TextBackend
package import NucleusUI
package import NucleusRendering
import Vulkan
import VulkanC
package import WinSDK

@MainActor
package final class WindowsApplicationServices {
    private let resourceHost: SwiftResourceHost
    private let bootstrap: VulkanBootstrap
    private let scene: ScenePublisher<VulkanRenderGPU>
    private let hostBundle: NucleusAppHostBundle
    private let textSystem: TextSystem

    /// Bring up the Vulkan device that presents to this process's windows.
    /// Nil, with the reason logged, when the system has no Vulkan 1.4 device
    /// that presents to a Win32 window.
    package init?(wakeSink: any AsyncRenderWakeSink) {
        let log = NucleusLogger(subsystem: "windows-host")
        let textSystem = TextSystem()
        guard SkiaTextLayoutBackend.install(in: textSystem) else {
            log.error("conflicting Graphite text borrow provider")
            return nil
        }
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
        let resourceHost = SwiftResourceHost()
        guard
            let core = RenderCore<VulkanRenderGPU>.create(
                bootstrap: bootstrap, qualification: qualification,
                resourceHost: resourceHost, asyncRenderWakeSink: wakeSink)
        else {
            log.error("no Vulkan device presents to Win32 windows and records with Graphite")
            return nil
        }
        self.resourceHost = resourceHost
        self.bootstrap = bootstrap
        self.scene = ScenePublisher(
            store: RetainedTreeStore(resourceHost: resourceHost), core: core, wake: wakeSink)
        self.hostBundle = NucleusAppHostBundle(resourceHost: resourceHost)
        self.textSystem = textSystem
    }

    package func makeContext(requestFrame: @escaping @MainActor () -> Void)
        throws(PlatformAppHostError)
        -> Context
    {
        let sink = RenderCommitSink(
            store: scene.store, resourceHost: resourceHost,
            runtimeHost: hostBundle.layersHost, requestFrame: requestFrame)
        do {
            return try Context(commitSink: sink)
        } catch {
            throw .contextUnavailable(String(describing: error))
        }
    }

    package func makeServices(for request: ScenePresentationRequest) -> UIHostServices {
        let sceneID = request.id.rawValue
        return UIHostServices(
            textSystem: textSystem,
            pasteboard: Pasteboard(adapter: UnavailablePasteboardAdapter()),
            imageSourceResolver: .directResourcesOnly,
            externalImages: nil,
            diagnosticSink: { diagnostic in
                NucleusLogger(subsystem: "windows-host").error(
                    "scene \(sceneID) UI service failure: \(diagnostic)")
            })
    }

    /// The output that presents `window`'s scene, through a swapchain over
    /// a surface of `window`. Nil when the device cannot present to it.
    package func makeOutput(id: UInt64, window: HWND, instance: HINSTANCE)
        -> WindowsSwapchainOutput?
    {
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
        return WindowsSwapchainOutput(scene: scene, outputID: id, surface: surface)
    }

    package func invalidate() {
        hostBundle.invalidate()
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
