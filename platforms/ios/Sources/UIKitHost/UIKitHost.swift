import Layers
package import NucleusApp
import NucleusDiagnostics
package import NucleusUI
import NucleusPresentation
package import UIKit
#if !targetEnvironment(simulator)
import ApplePresentation
#endif

/// One application per process. Only the synchronous construction of a
/// connection borrows a window. UIKit owns the process and scene loops.
@MainActor
package final class UIKitHost: PlatformAppHost {
    package let lifetime = ApplicationLifetime()
    private var connections: [ObjectIdentifier: UIKitConnection] = [:]
    private var connecting: SceneWindow?
    package var onActive: (@MainActor (UIKitConnection) -> Void)?
    package var connectionCount: Int { connections.count }
    #if !targetEnvironment(simulator)
    private let services: AppleApplicationServices
    #endif

    package init() throws {
        #if !targetEnvironment(simulator)
        guard let services = AppleApplicationServices() else {
            throw PlatformAppHostError.contextUnavailable("Apple7, Metal 4 or text services")
        }
        self.services = services
        #endif
        NotificationCenter.default.addObserver(
            self, selector: #selector(memoryWarning),
            name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    @objc private func memoryWarning() {
        for connection in connections.values {
            connection.scene.uiContext.handleMemoryPressure()
        }
        #if !targetEnvironment(simulator)
        services.relieveMemory()
        #endif
    }

    private func shareImageBudget() {
        guard !connections.isEmpty else { return }
        // The default 64 MiB decoded and 32 MiB source ceilings are for
        // the whole host. Use at most 1/32 of physical memory for both.
        let bytes = min(96 << 20, Int(ProcessInfo.processInfo.physicalMemory / 32))
        let share = bytes / connections.count
        for connection in connections.values {
            connection.scene.uiContext.imageRequests.setCacheBudget(bytes: share)
        }
    }

    func connect(_ window: SceneWindow, group: Int = 0) throws -> UIKitConnection {
        let key = ObjectIdentifier(window)
        guard connecting == nil, connections[key] == nil else {
            throw PlatformAppHostError.presentationFailed("duplicate or nested window connection")
        }
        connecting = window
        defer { connecting = nil }
        try NucleusAppRuntime.attach(group, on: self)
        guard let connection = connections[key] else { throw PlatformAppHostError.detached }
        return connection
    }

    package func makeContext(for request: ScenePresentationRequest) throws(PlatformAppHostError)
        -> Context
    {
        #if targetEnvironment(simulator)
        Application.makeInMemoryVisualContext()
        #else
        try services.makeContext()
        #endif
    }

    package func makeServices(for request: ScenePresentationRequest) throws(PlatformAppHostError)
        -> UIHostServices
    {
        #if targetEnvironment(simulator)
        .inMemory()
        #else
        services.makeServices(for: request)
        #endif
    }

    package func present(_ scene: WindowScene, request: ScenePresentationRequest)
        throws(PlatformAppHostError)
    {
        guard let native = connecting, let window = scene.windows.first else {
            throw .presentationFailed("missing UIKit window")
        }
        let connection = UIKitConnection(
            host: self, native: native, scene: scene, window: window, id: request.id.rawValue)
        #if !targetEnvironment(simulator)
        guard
            let output = services.makeOutput(
                id: request.id.rawValue, layer: connection.surface.metalLayer)
        else {
            throw .presentationFailed("Metal output capacity")
        }
        connection.output = output
        output.onTick = { [weak connection] target in connection?.tick(target) }
        #endif
        connections[ObjectIdentifier(native)] = connection
        shareImageBudget()
        connection.install()
    }

    fileprivate func remove(_ native: UIWindow) {
        connections[ObjectIdentifier(native)] = nil
        shareImageBudget()
    }

    fileprivate func settleIfHidden() {
        #if !targetEnvironment(simulator)
        if !connections.values.contains(where: { $0.foreground }) {
            services.settleBeforeBackground()
        }
        #endif
    }

    package func run() {}
    package func tearDownScenes() {
        NotificationCenter.default.removeObserver(self)
        for connection in connections.values { connection.disconnect() }
        #if !targetEnvironment(simulator)
        services.invalidate()
        #endif
    }
}

@MainActor
final class SceneWindow: UIWindow {
    weak var connection: UIKitConnection?
    override var isHidden: Bool {
        didSet { connection?.layout() }
    }
}

@MainActor
final class SceneSurface: UIView {
    #if !targetEnvironment(simulator)
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    #endif
    weak var connection: UIKitConnection?
    override func layoutSubviews() {
        super.layoutSubviews()
        connection?.layout()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        connection?.layout()
    }
    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        connection?.layout()
    }
}

@MainActor
package final class UIKitConnection {
    private weak var host: UIKitHost?
    private let native: SceneWindow
    fileprivate private(set) var surface = SceneSurface()
    package var windowScene: UIWindowScene? { native.windowScene }
    package let scene: WindowScene
    package let window: Window
    package let id: UInt64
    fileprivate var foreground = false
    #if !targetEnvironment(simulator)
    fileprivate var output: (any AppleWindowOutput)?
    private weak var display: UIScreen?
    private var displayGeneration: UInt64 = 0
    #endif

    fileprivate init(
        host: UIKitHost, native: SceneWindow, scene: WindowScene, window: Window, id: UInt64
    ) {
        self.host = host
        self.native = native
        self.scene = scene
        self.window = window
        self.id = id
    }

    fileprivate func install() {
        let controller = UIViewController()
        bindSurface()
        controller.view = surface
        native.rootViewController = controller
        scene.setFrameRequestHandler { [weak self] in self?.request() }
        window.orderFront()
        native.makeKeyAndVisible()
        layout()
    }

    private func bindSurface() {
        surface.connection = self
        native.connection = self
        surface.registerForTraitChanges([
            UITraitDisplayScale.self, UITraitUserInterfaceStyle.self,
            UITraitAccessibilityContrast.self,
        ]) {
            (view: SceneSurface, _: UITraitCollection) in view.connection?.layout()
        }
    }

    package func replaceSurface() {
        guard host != nil, let controller = native.rootViewController else { return }
        surface.connection = nil
        let replacement = SceneSurface(frame: surface.frame)
        #if !targetEnvironment(simulator)
        output?.setVisible(false)
        output?.replaceLayer(replacement.metalLayer)
        #endif
        surface = replacement
        bindSurface()
        controller.view = surface
        layout()
        request()
    }

    private func request() {
        #if !targetEnvironment(simulator)
        output?.arm()
        #endif
    }

    fileprivate func layout() {
        let size = surface.bounds.size
        let traits = surface.traitCollection
        let scale = traits.displayScale
        guard host != nil, surface.window === native, !native.isHidden,
            size.width > 0, size.height > 0, scale > 0, let screen = native.windowScene?.screen
        else {
            #if !targetEnvironment(simulator)
            output?.setVisible(false)
            #endif
            return
        }
        let safe = surface.safeAreaInsets
        scene.insets = SceneInsets(
            systemBars: .init(
                top: safe.top, left: safe.left, bottom: safe.bottom, right: safe.right))
        // Read UIKit's process accessibility flags only on the main actor.
        unsafe scene.uiContext.updateEnvironment(
            UIEnvironment(
                reducesMotion: UIAccessibility.isReduceMotionEnabled,
                reducesTransparency: UIAccessibility.isReduceTransparencyEnabled,
                increasesContrast: traits.accessibilityContrast == .high,
                appearance: traits.userInterfaceStyle == .dark ? .dark : .light))
        let rect = Rect(width: size.width, height: size.height)
        if window.frame != rect { window.setFrame(rect) }
        window.setSurfaceAssociation(
            WindowSurfaceAssociation(
                surfaceID: PresentationSurfaceID(rawValue: id),
                transform: WindowSurfaceTransform(backingScaleFactor: BackingScaleFactor(scale))))
        scene.displayBounds = rect
        #if !targetEnvironment(simulator)
        if display !== screen {
            display = screen
            displayGeneration += 1
        }
        output?.resize(
            AppleWindowGeometry(
                size: size, backing: CGSize(width: size.width * scale, height: size.height * scale),
                scale: scale, maximumFPS: screen.maximumFramesPerSecond,
                displayID: displayGeneration))
        output?.setVisible(foreground)
        #endif
    }

    package func transition(to state: SceneActivationState) {
        guard host != nil else { return }
        if state == .disconnected { disconnect(); return }
        let wasVisible = foreground
        foreground = state != .background
        if !foreground {
            #if !targetEnvironment(simulator)
            output?.setVisible(false)
            #endif
            if wasVisible { host?.settleIfHidden() }
        }
        scene.transition(to: state)
        guard foreground, host != nil else { return }
        if state == .active { scene.makeKey(window) }
        layout()
        request()
        if state == .active { host?.onActive?(self) }
    }

    #if !targetEnvironment(simulator)
    fileprivate func tick(_ target: FrameTarget) {
        guard foreground, let output else { return }
        do {
            try output.runFrame(target, scene: scene, window: window)
        } catch {
            NucleusLogger(subsystem: "uikit").error("frame failed: \(error)")
        }
    }
    #endif

    package func disconnect() {
        guard let host else { return }
        self.host = nil
        surface.connection = nil
        native.connection = nil
        host.remove(native)
        #if !targetEnvironment(simulator)
        output?.detach()
        output = nil
        #endif
        if foreground { host.settleIfHidden() }
        foreground = false
        do { try scene.disconnect() } catch {
            NucleusLogger(subsystem: "uikit").error("disconnect failed: \(error)")
        }
        scene.uiContext.services.pasteboard.shutdown()
        scene.uiContext.imageRequests.shutdown()
        native.isHidden = true
        native.rootViewController = nil
    }
}
