import Layers
package import BitmeadowApp
import BitmeadowDiagnostics
package import BitmeadowUI
import BitmeadowPresentation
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
        try BitmeadowAppRuntime.attach(group, on: self)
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
        let result = UIHostServices.inMemory()
        #else
        let result = services.makeServices(for: request)
        #endif
        result.pasteboard.replaceAdapter(SystemClipboard(window: connecting))
        return result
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
package final class UIKitConnection {
    private weak var host: UIKitHost?
    private let native: SceneWindow
    package private(set) var surface = SceneSurface()
    var nextContact: UInt64 = 1
    package var windowScene: UIWindowScene? { native.windowScene }
    package let documents = SceneDocuments()
    package var documentID: UUID?
    private let shield = UIImageView()
    private var pasteRequests = 0
    private var previewNeeded = false
    package var obscured: Bool { shield.superview === native && native.subviews.last === shield }
    package var hasPrivacyImage: Bool { shield.image != nil }

    // Paste authorization can interrupt the foreground scene. It never
    // exempts the scene from background protection or removes an existing cover.
    package func duringPasteRequest<T, E: Error>(
        _ read: @MainActor () async throws(E) -> T
    ) async throws(E) -> T {
        pasteRequests += 1
        defer { pasteRequests -= 1 }
        return try await read()
    }

    /// A scene may let UIKit keep its normal preview while its content
    /// is public. Re-enabling protection also covers an inactive scene
    /// receiving a late import. Never unveil a covered scene until active.
    package var protectsSnapshot = true {
        didSet {
            if protectsSnapshot, host != nil, previewNeeded { protectSnapshot() }
        }
    }

    private func protectSnapshot() {
        shield.frame = native.bounds
        shield.backgroundColor = .systemBackground
        shield.isOpaque = true
        if shield.superview == nil {
            shield.image = PrivacyPreview.image(
                window.contentView, dark: native.traitCollection.userInterfaceStyle == .dark)
        }
        shield.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        shield.accessibilityElementsHidden = true
        native.addSubview(shield)
    }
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
        documents.window = native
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
        surface.bind()
        native.connection = self
        surface.registerForTraitChanges([
            UITraitDisplayScale.self, UITraitUserInterfaceStyle.self,
            UITraitAccessibilityContrast.self, UITraitPreferredContentSizeCategory.self,
        ]) {
            (view: SceneSurface, _: UITraitCollection) in view.connection?.layout()
        }
    }

    package func replaceSurface() {
        guard host != nil, let controller = native.rootViewController else { return }
        surface.detach()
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

    func layout() {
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
                top: safe.top, left: safe.left, bottom: safe.bottom, right: safe.right),
            keyboard: .init(bottom: surface.keyboardInset))
        // Read UIKit's process accessibility flags only on the main actor.
        unsafe scene.uiContext.updateEnvironment(
            UIEnvironment(
                reducesMotion: UIAccessibility.isReduceMotionEnabled,
                reducesTransparency: UIAccessibility.isReduceTransparencyEnabled,
                increasesContrast: traits.accessibilityContrast == .high,
                appearance: traits.userInterfaceStyle == .dark ? .dark : .light,
                textScale: UIFontMetrics.default.scaledValue(for: 17, compatibleWith: traits) / 17))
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
        if state != .active {
            // Decide once per interruption. A paste may finish and edit a
            // field before UIKit dismisses its alert. Background always wins.
            if state == .background {
                previewNeeded = true
            } else if scene.activationState == .active {
                previewNeeded = pasteRequests == 0
            }
            if protectsSnapshot && previewNeeded { protectSnapshot() }
            surface.cancelInput()
        } else {
            previewNeeded = false
            shield.removeFromSuperview()
            shield.image = nil
        }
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
        surface.syncFocus()
        layout()
        request()
        if state == .active { host?.onActive?(self) }
    }

    #if !targetEnvironment(simulator)
    fileprivate func tick(_ target: FrameTarget) {
        guard foreground, let output else { return }
        do {
            try output.runFrame(target, scene: scene, window: window)
            surface.refreshAccessibility()
        } catch {
            BitmeadowLogger(subsystem: "uikit").error("frame failed: \(error)")
        }
    }
    #endif

    package func disconnect() {
        guard let host else { return }
        self.host = nil
        documents.window = nil
        documents.cancel()
        shield.removeFromSuperview()
        shield.image = nil
        surface.detach()
        native.connection = nil
        host.remove(native)
        #if !targetEnvironment(simulator)
        output?.detach()
        output = nil
        #endif
        if foreground { host.settleIfHidden() }
        foreground = false
        do { try scene.disconnect() } catch {
            BitmeadowLogger(subsystem: "uikit").error("disconnect failed: \(error)")
        }
        scene.uiContext.services.pasteboard.shutdown()
        scene.uiContext.imageRequests.shutdown()
        native.isHidden = true
        native.rootViewController = nil
    }
}
