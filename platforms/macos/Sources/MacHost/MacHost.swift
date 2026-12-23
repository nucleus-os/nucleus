// AppKit owns the event loop and window lifetimes. Product assembly
// supplies the shared services and binds each window's presentation target.
#if os(macOS)
internal import MacPresentation
import AppKit
import Dispatch
internal import NucleusApp
import NucleusRendering
internal import Layers
internal import NucleusUI
internal import NucleusSynchronization

@MainActor
final class NucleusMacHost: PlatformAppHost {
    private let services: MacApplicationServices
    private let applicationDelegate: MacApplicationDelegate
    private var controllers: [SceneID: MacSceneController] = [:]
    private var nextOutputID: UInt64 = 1
    private var colorScheme: SystemColorScheme
    private var appearanceObservation: NSKeyValueObservation?
    private var notificationObservers: [any NSObjectProtocol] = []
    private let memoryPressure = DispatchSource.makeMemoryPressureSource(
        eventMask: [.warning, .critical], queue: .main)
    let lifetime = ApplicationLifetime()

    init(services: MacApplicationServices) {
        self.services = services
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        self.applicationDelegate = MacApplicationDelegate()
        self.colorScheme = SystemColorScheme(Self.currentAppearance(of: application))

        applicationDelegate.host = self
        application.delegate = applicationDelegate
        application.mainMenu = Self.makeMainMenu()
        observeSystemAppearance(of: application)
        memoryPressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                for controller in self.controllers.values {
                    controller.scene.uiContext.handleMemoryPressure()
                }
            }
        }
        memoryPressure.activate()
    }

    // MARK: PlatformAppHost

    func makeContext(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> Context {
        let sceneID = request.id
        return try services.makeContext { [weak self] in
            self?.controllers[sceneID]?.requestFrame()
        }
    }

    func makeServices(
        for request: ScenePresentationRequest
    ) throws(PlatformAppHostError) -> UIHostServices {
        services.makeServices(for: request)
    }

    func present(
        _ scene: WindowScene,
        request: ScenePresentationRequest
    ) throws(PlatformAppHostError) {
        guard !lifetime.isDetached else {
            throw .presentationFailed("the application has terminated")
        }
        guard let window = scene.windows.first else {
            throw .presentationFailed("scene \(request.id.rawValue) has no window")
        }
        let outputID = nextOutputID
        nextOutputID &+= 1
        guard
            let controller = MacSceneController(
                host: self,
                request: request,
                scene: scene,
                window: window,
                outputID: outputID,
                makeOutput: { services.makeOutput(id: $0, layer: $1) })
        else {
            throw .presentationFailed("Metal output capacity exhausted")
        }
        controllers[request.id] = controller
        controller.apply(colorScheme)
        scene.transition(to: .active)
        controller.show()
    }

    /// Run the application. Returns when it terminates.
    func run() {
        NSApplication.shared.run()
        detach()
    }

    // MARK: Frames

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
                forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for controller in self.controllers.values { controller.viewGeometryDidChange() }
                }
            },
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
        let scheme = SystemColorScheme(Self.currentAppearance(of: NSApplication.shared))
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

    /// Close every scene and hand every external image back to its producer.
    /// The render core and the GPU release by ownership.
    func tearDownScenes() {
        for controller in Array(controllers.values) { controller.close() }
        appearanceObservation = nil
        memoryPressure.cancel()
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        notificationObservers.removeAll()
        services.invalidate()
    }

    func terminate() {
        detach()
        services.whenStopped {
            NSApplication.shared.reply(toApplicationShouldTerminate: true)
        }
    }
}

/// Activates the application at launch, ends it with its last window, and
/// shuts the host down before the process exits.
@MainActor
final class MacApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var host: NucleusMacHost?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let host else { return .terminateNow }
        host.terminate()
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        host?.detach()
    }
}

/// Wakes the windows when render work finishes off the main thread.
final class MacRenderWakeSink: AsyncRenderWakeSink {
    private struct Target: Sendable {
        weak var host: NucleusMacHost?
        var scheduled = false
    }

    private let target = Lock(Target())

    func attach(_ host: NucleusMacHost) {
        target.withLock { $0.host = host }
    }

    nonisolated func signalRenderWork() {
        guard
            target.withLock({ state in
                guard !state.scheduled, state.host != nil else { return false }
                state.scheduled = true
                return true
            })
        else { return }
        Task { @MainActor [target] in
            let host = target.withLock {
                $0.scheduled = false
                return $0.host
            }
            host?.renderWorkArrived()
        }
    }
}
#endif
