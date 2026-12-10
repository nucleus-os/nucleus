// One presented scene: its xdg-shell toplevel and its swapchain in the shared
// renderer. The controller turns toplevel configure, preferred-scale, and
// close events into scene geometry and lifecycle, and prepares the scene's
// part of each frame.
//
// The swapchain renders at the logical size times the compositor's preferred
// scale, and the surface's viewport displays it at the logical size, so a
// window at 1.25 or 1.5 is sharp rather than resampled. The swapchain exists
// from the first configure; until then the window has no buffer and the
// compositor maps nothing.

#if os(Linux)
internal import NucleusApp
import NucleusAppHostProtocols
import NucleusDiagnostics
internal import NucleusUI
internal import NucleusWindowClientContracts
internal import NucleusWindowClientHost
import NucleusWindowClientRender
import NucleusWindowClientWayland
import WaylandClientDispatch

@MainActor
final class LinuxSceneController {
    private unowned let host: NucleusLinuxHost
    let request: ScenePresentationRequest
    let scene: WindowScene
    let window: Window
    private let desktopWindow: NucleusDesktopWindow
    private var renderOutputID: UInt64?
    private var logicalWidth: Int32 = 800
    private var logicalHeight: Int32 = 600
    private var scale = 1.0
    private var isConfigured = false
    /// Whether the scene has work for its next frame: a change to publish,
    /// new geometry, held input, or an animation to advance. The scene asks
    /// for frames itself through its frame request handler.
    private(set) var needsFrame = true
    private var isClosed = false

    init(
        host: NucleusLinuxHost,
        request: ScenePresentationRequest,
        scene: WindowScene,
        window: Window,
        applicationID: String
    ) throws(NucleusDesktopWindowError) {
        self.host = host
        self.request = request
        self.scene = scene
        self.window = window
        desktopWindow = try host.desktop.createWindow(
            configuration: NucleusDesktopWindowConfiguration(
                title: request.title.isEmpty ? applicationID : request.title,
                applicationID: applicationID))
        desktopWindow.onEvent = { [weak self] event in
            self?.handle(event)
        }
        scene.setFrameRequestHandler { [weak self] in
            self?.needsFrame = true
        }
        window.orderFront()
    }

    // MARK: Toplevel events

    private func handle(_ event: NucleusDesktopWindowEvent) {
        guard !isClosed else { return }
        switch event {
        case .configured(let width, let height, _):
            // A zero extent leaves the size to the client: keep the current one.
            if width > 0 { logicalWidth = width }
            if height > 0 { logicalHeight = height }
            isConfigured = true
            applyGeometry()
        case .preferredScale(let preferred):
            guard preferred != scale else { return }
            scale = preferred
            if isConfigured { applyGeometry() }
        case .closeRequested:
            close()
        }
    }

    /// Size the window, its swapchain, and its viewport for the current
    /// logical size and scale, then ask for a frame.
    private func applyGeometry() {
        let width = Double(logicalWidth)
        let height = Double(logicalHeight)
        let pixelWidth = Int32(max(1, (width * scale).rounded()))
        let pixelHeight = Int32(max(1, (height * scale).rounded()))
        let renderer = host.desktop.renderer

        window.setFrame(Rect(x: 0, y: 0, width: width, height: height))
        scene.displayBounds = Rect(x: 0, y: 0, width: width, height: height)
        do {
            try desktopWindow.setDestinationSize(width: logicalWidth, height: logicalHeight)
        } catch {
            NucleusLogger(subsystem: "linux-host").error(
                "scene \(request.id.rawValue) viewport failed: \(error)")
        }

        if let renderOutputID {
            renderer.resizeSurface(
                renderOutputID, width: pixelWidth, height: pixelHeight, scale: scale)
        } else {
            renderOutputID = renderer.addSurface(
                waylandSurface: desktopWindow.surface,
                width: pixelWidth,
                height: pixelHeight,
                scale: scale,
                presentationContextID: scene.visualContext.id.rawValue)
            if renderOutputID == nil {
                NucleusLogger(subsystem: "linux-host").error(
                    "scene \(request.id.rawValue) has no Vulkan swapchain")
            }
        }
        if let renderOutputID {
            renderer.placeSurface(
                renderOutputID, logicalX: 0, logicalY: 0,
                logicalWidth: width, logicalHeight: height, scale: scale)
            window.setSurfaceAssociation(
                WindowSurfaceAssociation(
                    surfaceID: PresentationSurfaceID(rawValue: renderOutputID),
                    transform: WindowSurfaceTransform(
                        backingScaleFactor: BackingScaleFactor(scale))))
        }
        needsFrame = true
    }

    // MARK: Frames

    /// Give the scene work for its next frame.
    func requestFrame() {
        needsFrame = true
    }

    /// Whether the scene's window may present a new frame now: before its
    /// swapchain exists the scene publishes freely, and after, its frame
    /// clock decides.
    func isDue(_ renderer: NucleusWindowClientRenderEngine) -> Bool {
        renderOutputID.map(renderer.isDue) ?? true
    }

    /// The target of the window's due frame, once its swapchain exists.
    func target(_ renderer: NucleusWindowClientRenderEngine) -> FrameTarget? {
        renderOutputID.flatMap(renderer.target(of:))
    }

    /// Run the scene's frame at `target` and route the window's root to its
    /// swapchain, handing the input the frame shows to the surface's clock,
    /// whose presentation feedback closes its latency. The scene asks for its
    /// next frame itself while it still animates.
    func prepareFrame(target: FrameTarget) {
        needsFrame = false
        guard !isClosed, scene.activationState != .disconnected else { return }
        do {
            let frame = try scene.runFrame(
                FrameTime(
                    targetPresentationNanoseconds: target.presentationNanoseconds,
                    deadlineNanoseconds: target.deadlineNanoseconds,
                    refreshIntervalNanoseconds: target.refreshIntervalNanoseconds))
            if let renderOutputID {
                let root = frame.published.visualContent.first {
                    $0.id == window.id.rawValue && $0.visible && $0.rootLayerID != 0
                }?.rootLayerID
                let renderer = host.desktop.renderer
                renderer.setSurfaceRoot(root, forSurface: renderOutputID, label: window.title)
                renderer.noteFrameInput(
                    frame.inputTimestampsNanoseconds, forSurface: renderOutputID)
            }
        } catch {
            NucleusLogger(subsystem: "linux-host").error(
                "scene \(request.id.rawValue) publication failed: \(error)")
        }
    }

    /// The swapchain this scene presents to, once the first configure has
    /// created it.
    var presentedOutputID: UInt64? { renderOutputID }

    // MARK: Teardown

    /// Disconnect the scene, release its swapchain, and destroy the toplevel.
    /// Idempotent.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        scene.setFrameRequestHandler(nil)
        do {
            try scene.disconnect()
        } catch {
            NucleusLogger(subsystem: "linux-host").error(
                "scene \(request.id.rawValue) disconnect failed: \(error)")
        }
        if let renderOutputID {
            host.desktop.renderer.removeSurface(renderOutputID)
            self.renderOutputID = nil
        }
        window.setSurfaceAssociation(nil)
        desktopWindow.onEvent = nil
        desktopWindow.close()
        host.sceneDidClose(self)
    }
}
#endif
