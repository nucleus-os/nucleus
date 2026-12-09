// The AppKit application host. It owns the process's run loop (`NSApplication`),
// one retained tree and render core over the Metal GPU shared by every scene,
// the text system, and one window per scene. Scenes present into their own
// `CAMetalLayer`, each paced by its own view's display link.
//
// Scene changes publish the way Core Animation commits: an observer at the end
// of every run-loop pass publishes each scene, and a scene that changed asks its
// window for a frame. Publishing an unchanged scene commits nothing, so event
// handlers, timers, and asynchronous callbacks need no host call to be seen.

#if os(macOS)
import AppKit
import Metal
package import NucleusApp
import NucleusAppHostBundle
import NucleusAppHostProtocols
import NucleusDiagnostics
package import NucleusLayers
import NucleusRenderHost
import NucleusRenderModel
package import NucleusRenderer
package import NucleusRendererMetal
import NucleusTextBackend
package import NucleusUI
internal import NucleusSynchronization

@MainActor
package final class NucleusMacHost: PlatformAppHost {
    package let core: RenderCore<MetalRenderGPU>
    private let resourceHost: SwiftResourceHost
    private let retainedStore: RetainedTreeStore
    private let hostBundle: NucleusAppHostBundle
    private let textSystem: TextSystem
    private let externalImages: MacExternalImages
    private let applicationDelegate: MacApplicationDelegate
    private var controllers: [SceneID: MacSceneController] = [:]
    private var nextOutputID: UInt64 = 1
    private var lastLayerTickNanoseconds: UInt64 = 0
    private var colorScheme: MacColorScheme
    private var publicationObserver: CFRunLoopObserver?
    private var appearanceObservation: NSKeyValueObservation?
    private var notificationObservers: [any NSObjectProtocol] = []
    private var isShutDown = false

    /// Bring up the application, the Metal device, and the render core.
    /// Returns nil when the GPU does not meet Nucleus's Metal requirements or
    /// the text backend cannot be installed.
    package init?() {
        let log = NucleusLogger(subsystem: "mac-host")
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        guard let device = MTLCreateSystemDefaultDevice(),
            let gpu = MetalRenderGPU(device: device)
        else {
            log.error("no Metal device with Apple7 and Metal 3 support")
            return nil
        }
        let textSystem = TextSystem()
        guard SkiaTextLayoutBackend.install(in: textSystem) else {
            log.error("conflicting Graphite text borrow provider")
            return nil
        }
        let resourceHost = SwiftResourceHost()
        let retainedStore = RetainedTreeStore(resourceHost: resourceHost)
        let wakeSink = MacRenderWakeSink()
        guard
            let core = RenderCore(
                gpu: gpu,
                store: retainedStore,
                resourceHost: resourceHost,
                asyncRenderWakeSink: wakeSink)
        else {
            log.error("Graphite cannot record on the Metal device")
            return nil
        }
        self.core = core
        self.resourceHost = resourceHost
        self.retainedStore = retainedStore
        self.hostBundle = NucleusAppHostBundle(resourceHost: resourceHost)
        self.textSystem = textSystem
        self.externalImages = MacExternalImages(core: core)
        self.applicationDelegate = MacApplicationDelegate()
        self.colorScheme = MacColorScheme(Self.currentAppearance(of: application))

        wakeSink.attach(self)
        applicationDelegate.host = self
        application.delegate = applicationDelegate
        application.mainMenu = Self.makeMainMenu()
        observeSystemAppearance(of: application)
        installPublicationObserver()
    }

    // MARK: PlatformAppHost

    package func makeContext(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> Context {
        let sceneID = request.id
        let sink = RenderCommitSink(
            store: retainedStore,
            resourceHost: resourceHost,
            runtimeHost: hostBundle.layersHost,
            requestFrame: { [weak self] in
                self?.controllers[sceneID]?.requestFrame()
            })
        do {
            return try Context(commitSink: sink)
        } catch {
            throw .contextUnavailable(String(describing: error))
        }
    }

    package func makeServices(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> UIHostServices {
        let sceneID = request.id.rawValue
        return UIHostServices(
            textSystem: textSystem,
            pasteboard: Pasteboard(adapter: UnavailablePasteboardAdapter()),
            imageSourceResolver: .directResourcesOnly,
            externalImages: externalImages,
            diagnosticSink: { diagnostic in
                NucleusLogger(subsystem: "mac-host").error(
                    "scene \(sceneID) UI service failure: \(diagnostic)")
            })
    }

    package func present(
        _ scene: WindowScene,
        request: ScenePresentationRequest
    ) throws(PlatformAppHostError) {
        guard !isShutDown else {
            throw .presentationFailed("the application has terminated")
        }
        guard let window = scene.windows.first else {
            throw .presentationFailed("scene \(request.id.rawValue) has no window")
        }
        let outputID = nextOutputID
        nextOutputID &+= 1
        let controller = MacSceneController(
            host: self,
            request: request,
            scene: scene,
            window: window,
            outputID: outputID,
            gpu: core.gpu)
        controllers[request.id] = controller
        controller.apply(colorScheme)
        scene.transition(to: .active)
        controller.show()
    }

    /// Run the application. Returns when it terminates.
    package func run() {
        NSApplication.shared.run()
    }

    // MARK: Frames

    /// Advance the retained tree's layer animations to `time`, once per
    /// presentation time across all windows. Display links on different screens
    /// fire out of step, so the tree's clock only moves forward. Returns whether
    /// any layer animation is still running.
    func advanceLayerAnimations(to time: UInt64) -> Bool {
        guard time > lastLayerTickNanoseconds else {
            return retainedStore.hasActiveAnimations
        }
        lastLayerTickNanoseconds = time
        return retainedStore.tick(presentTimeNs: time)
    }

    /// Asynchronous render work (a decoded image) arrived: every window may
    /// need to present it.
    func renderWorkArrived() {
        for controller in controllers.values { controller.requestFrame() }
    }

    func sceneDidClose(_ controller: MacSceneController) {
        if controllers[controller.request.id] === controller {
            controllers[controller.request.id] = nil
        }
    }

    // MARK: Publication

    /// Publish every scene once per run-loop pass, after the pass's events and
    /// callbacks have changed it and before the loop sleeps.
    private func installPublicationObserver() {
        let observer = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, true, 0
        ) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.publishScenes()
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        publicationObserver = observer
    }

    private func publishScenes() {
        for controller in controllers.values { controller.publish() }
    }

    // MARK: Appearance and activation

    private func observeSystemAppearance(of application: NSApplication) {
        appearanceObservation = application.observe(\.effectiveAppearance) {
            [weak self] _, _ in
            MainActor.assumeIsolated { self?.systemAppearanceDidChange() }
        }
        let center = NotificationCenter.default
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        notificationObservers = [
            center.addObserver(
                forName: NSColor.systemColorsDidChangeNotification, object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.systemAppearanceDidChange() }
            },
            workspaceCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.systemAppearanceDidChange() }
            },
            center.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.activationDidChange(isActive: true) }
            },
            center.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.activationDidChange(isActive: false) }
            },
        ]
    }

    private func systemAppearanceDidChange() {
        let scheme = MacColorScheme(Self.currentAppearance(of: NSApplication.shared))
        guard scheme != colorScheme else { return }
        colorScheme = scheme
        for controller in controllers.values { controller.apply(scheme) }
    }

    private func activationDidChange(isActive: Bool) {
        for controller in controllers.values {
            controller.applicationActivationDidChange(isActive: isActive)
        }
    }

    private static func currentAppearance(of application: NSApplication) -> MacAppearanceInput {
        let appearance = application.effectiveAppearance
        let name =
            appearance.bestMatch(from: [
                .aqua, .darkAqua, .accessibilityHighContrastAqua,
                .accessibilityHighContrastDarkAqua,
            ]) ?? .aqua
        let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        let workspace = NSWorkspace.shared
        return MacAppearanceInput(
            appearanceName: name.rawValue,
            accentColor: Color(
                Float(accent.redComponent), Float(accent.greenComponent),
                Float(accent.blueComponent), Float(accent.alphaComponent)),
            reducesMotion: workspace.accessibilityDisplayShouldReduceMotion,
            reducesTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
            increasesContrast: workspace.accessibilityDisplayShouldIncreaseContrast)
    }

    // MARK: Lifecycle

    /// The application menu. Menus proper arrive with the menu bridge; until
    /// then the process offers the standard Quit command.
    private static func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()
        let applicationItem = NSMenuItem()
        let applicationMenu = NSMenu()
        applicationMenu.addItem(
            withTitle: "Quit \(ProcessInfo.processInfo.processName)",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q")
        applicationItem.submenu = applicationMenu
        mainMenu.addItem(applicationItem)
        return mainMenu
    }

    /// Close every scene and release the GPU in order: frames finish, outputs
    /// detach, render resources drop, then the device.
    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        for controller in Array(controllers.values) { controller.close() }
        externalImages.invalidate()
        if let publicationObserver {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), publicationObserver, .commonModes)
        }
        publicationObserver = nil
        appearanceObservation = nil
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        notificationObservers.removeAll()
        core.waitForGpuIdle()
        core.shutdownRenderResources()
        core.teardownDevice()
        hostBundle.invalidate()
    }
}

/// Activates the application at launch, ends it with its last window, and
/// releases the GPU before the process exits.
@MainActor
final class MacApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var host: NucleusMacHost?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        host?.shutdown()
    }
}

/// Wakes the windows when render work finishes off the main thread.
final class MacRenderWakeSink: AsyncRenderWakeSink {
    private struct Target: Sendable {
        weak var host: NucleusMacHost?
    }

    private let target = Lock(Target())

    func attach(_ host: NucleusMacHost) {
        target.withLock { $0.host = host }
    }

    nonisolated func signalRenderWork() {
        guard let host = target.withLock({ $0.host }) else { return }
        Task { @MainActor in host.renderWorkArrived() }
    }
}
#endif
