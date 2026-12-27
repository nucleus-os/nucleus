// One presented scene: its xdg-shell toplevel and its surface in the shared
// renderer. The controller turns toplevel configure, preferred-scale, and
// close events into scene geometry and lifecycle, and prepares the scene's
// part of each frame.
//
// The surface renders at the logical size times the compositor's preferred
// scale, and its viewport displays it at the logical size, so a window at 1.25
// or 1.5 is sharp rather than resampled. The renderer's surface exists from
// the first configure; until then the window has no buffer and the compositor
// maps nothing.

#if os(Linux)
internal import NucleusApp
import NucleusPresentation
import NucleusDiagnostics
internal import NucleusUI
internal import NucleusWindowClientContracts
internal import NucleusWindowClientHost
internal import WindowClientRender
import NucleusWindowClientWayland
import WaylandClientDispatch

@MainActor
final class LinuxSceneController {
    private let renderer: NucleusWindowClientRenderEngine
    private let onFrameRequest: () -> Void
    private let onClose: (LinuxSceneController) -> Void
    let request: ScenePresentationRequest
    let scene: WindowScene
    let window: Window
    private let desktopWindow: NucleusDesktopWindow
    /// The `wl_surface` the window presents: the identity seat events and
    /// text-input geometry name.
    let surfaceIdentity: UInt
    private var renderOutput: NucleusWindowClientRenderOutput?
    private var logicalWidth: Int32 = 800
    private var logicalHeight: Int32 = 600
    private var scale = 1.0
    private var isConfigured = false
    /// Whether the scene has work for its next frame: a change to publish,
    /// new geometry, held input, or an animation to advance. The scene asks
    /// for frames itself through its frame request handler.
    private(set) var needsFrame = true
    private var isClosed = false

    /// A controller for `scene`'s window on `desktop`; `onFrameRequest` hears
    /// when the scene first has work for its next frame, and `onClose` when
    /// the scene closes.
    init(
        desktop: NucleusDesktopHost,
        request: ScenePresentationRequest,
        scene: WindowScene,
        window: Window,
        applicationID: String,
        onFrameRequest: @escaping () -> Void,
        onClose: @escaping (LinuxSceneController) -> Void
    ) throws(NucleusDesktopWindowError) {
        renderer = desktop.renderer
        self.onFrameRequest = onFrameRequest
        self.onClose = onClose
        self.request = request
        self.scene = scene
        self.window = window
        desktopWindow = try desktop.createWindow(
            configuration: NucleusDesktopWindowConfiguration(
                title: request.title.isEmpty ? applicationID : request.title,
                applicationID: applicationID))
        surfaceIdentity = desktopWindow.surface.identity
        desktopWindow.onEvent = { [weak self] event in
            self?.handle(event)
        }
        scene.setFrameRequestHandler { [weak self] in
            self?.requestFrame()
        }
        window.requestFullScreen = { [weak self] active in
            guard let self, !self.isClosed else { return }
            do {
                try self.desktopWindow.setFullscreen(active)
            } catch {
                NucleusLogger(subsystem: "linux-host").error("fullscreen request failed: \(error)")
            }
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
            window.confirmFullScreen(desktopWindow.isFullScreen)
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

    /// Size the window, its rendered surface, and its viewport for the current
    /// logical size and scale, then ask for a frame.
    private func applyGeometry() {
        let width = Double(logicalWidth)
        let height = Double(logicalHeight)
        let pixelWidth = Int32(max(1, (width * scale).rounded()))
        let pixelHeight = Int32(max(1, (height * scale).rounded()))

        window.setFrame(Rect(x: 0, y: 0, width: width, height: height))
        scene.displayBounds = Rect(x: 0, y: 0, width: width, height: height)
        do {
            try desktopWindow.setDestinationSize(width: logicalWidth, height: logicalHeight)
        } catch {
            NucleusLogger(subsystem: "linux-host").error(
                "scene \(request.id.rawValue) viewport failed: \(error)")
        }

        if let renderOutputID = renderOutput?.id {
            renderer.resizeSurface(
                renderOutputID, width: pixelWidth, height: pixelHeight, scale: scale)
        } else {
            renderOutput = renderer.addSurface(
                waylandSurface: desktopWindow.surface, window: desktopWindow,
                width: pixelWidth,
                height: pixelHeight,
                scale: scale,
                presentationContextID: scene.visualContext.id.rawValue)
            if renderOutput == nil {
                NucleusLogger(subsystem: "linux-host").error(
                    "scene \(request.id.rawValue) has no rendered surface")
            }
            // The compositor's preferred description names the display's
            // headroom; Linux has no brightness-dependent potential beyond it.
            renderOutput?.onDisplayHeadroomChange = { [weak self] headroom in
                self?.scene.displayHeadroom = DisplayHeadroom(
                    current: headroom, potential: headroom)
            }
        }
        if let renderOutputID = renderOutput?.id {
            renderer.placeSurface(
                renderOutputID, logicalX: 0, logicalY: 0,
                logicalWidth: width, logicalHeight: height, scale: scale)
        }
        applySurfaceAssociation()
        requestFrame()
    }

    /// Tell the window which surface shows it, and at what backing scale.
    func applySurfaceAssociation() {
        window.setSurfaceAssociation(
            WindowSurfaceAssociation(
                surfaceID: PresentationSurfaceID(rawValue: UInt64(surfaceIdentity)),
                transform: WindowSurfaceTransform(backingScaleFactor: BackingScaleFactor(scale))))
    }

    // MARK: Frames

    /// Give the scene work for its next frame.
    func requestFrame() {
        guard !needsFrame else { return }
        needsFrame = true
        onFrameRequest()
    }

    /// Ask for the frame that shows `time`, in presentation nanoseconds.
    func requestFrame(at time: UInt64) {
        guard !isClosed else { return }
        scene.uiContext.requestFrame(at: time)
    }

    /// Run the scene's frame at `target` and route the window's root to its
    /// surface, handing the input the frame shows to the surface's clock,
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
            if let renderOutputID = renderOutput?.id {
                let root = frame.published.visualContent.first {
                    $0.id == window.id.rawValue && $0.visible && $0.rootLayerID != 0
                }?.rootLayerID
                renderer.setSurfaceRoot(root, forSurface: renderOutputID, label: window.title)
                renderer.noteFrameInput(
                    frame.inputTimestampsNanoseconds, forSurface: renderOutputID)
            }
        } catch {
            NucleusLogger(subsystem: "linux-host").error(
                "scene \(request.id.rawValue) publication failed: \(error)")
        }
    }

    /// The renderer surface this scene presents to, once the first configure
    /// has created it.
    var presentedOutputID: UInt64? { renderOutput?.id }

    // MARK: Teardown

    /// Disconnect the scene, release its rendered surface, and destroy the
    /// toplevel.
    /// Idempotent. Releasing the controller releases the same objects.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        window.requestFullScreen = nil
        window.confirmFullScreen(false)
        do {
            try scene.disconnect()
        } catch {
            NucleusLogger(subsystem: "linux-host").error(
                "scene \(request.id.rawValue) disconnect failed: \(error)")
        }
        scene.uiContext.imageRequests.shutdown()
        renderOutput = nil
        window.setSurfaceAssociation(nil)
        desktopWindow.onEvent = nil
        desktopWindow.close()
        onClose(self)
    }
}
#endif
