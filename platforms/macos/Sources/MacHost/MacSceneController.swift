// One presented scene: its AppKit window, its Metal-backed content view, and
// its output in the shared render core. The controller turns AppKit's window
// lifecycle into scene lifecycle, routes translated input into the scene, and
// runs the scene's frames.
//
// AppKit runs one requested UI frame per delivered presentation target.
#if os(macOS)
import AppKit
internal import MacPresentation
import NucleusApp
import NucleusPresentation
import NucleusDiagnostics
import NucleusUI
import QuartzCore

@MainActor
final class MacSceneController: NSObject, NSWindowDelegate {
    private unowned let host: NucleusMacHost
    let request: ScenePresentationRequest
    let scene: WindowScene
    let window: Window
    let outputID: UInt64
    let nsWindow: NSWindow
    private let view: MacSceneView
    private let presenter: any MacWindowOutput

    private var cursor: Cursor = .arrow
    private var isClosed = false
    private var attached = false

    init?(
        host: NucleusMacHost,
        request: ScenePresentationRequest,
        scene: WindowScene,
        window: Window,
        outputID: UInt64,
        makeOutput: (UInt64, CAMetalLayer) -> (any MacWindowOutput)?
    ) {
        self.host = host
        self.request = request
        self.scene = scene
        self.window = window
        self.outputID = outputID
        let contentRect = NSRect(x: 0, y: 0, width: 800, height: 600)
        let style = MacWindowStyle(role: request.role, activationPolicy: request.activationPolicy)
        switch style.kind {
        case .window:
            nsWindow = NSWindow(
                contentRect: contentRect, styleMask: style.styleMask,
                backing: .buffered, defer: false)
        case .panel:
            let panel = MacScenePanel(
                contentRect: contentRect, styleMask: style.styleMask,
                backing: .buffered, defer: false)
            panel.isFloatingPanel = style.isFloatingPanel
            panel.becomesKeyOnlyIfNeeded = style.styleMask.contains(.nonactivatingPanel)
            nsWindow = panel
        }
        nsWindow.level = style.level
        nsWindow.isReleasedWhenClosed = false
        nsWindow.title =
            request.title.isEmpty ? ProcessInfo.processInfo.processName : request.title
        view = MacSceneView(frame: contentRect)
        guard let output = makeOutput(outputID, view.metalLayer) else { return nil }
        presenter = output
        super.init()

        view.controller = self
        presenter.onTick = { [weak self] target in self?.renderFrame(target: target) }
        nsWindow.contentView = view
        nsWindow.delegate = self
        nsWindow.acceptsMouseMovedEvents = true
        scene.onCursorChange = { [weak self] cursor in
            self?.cursor = cursor
            self?.applyCursor()
        }
        scene.setFrameRequestHandler { [weak self] in
            self?.requestFrame()
        }
        window.requestFullScreen = { [weak self] active in
            guard let self, !self.isClosed, self.nsWindow.styleMask.contains(.fullScreen) != active
            else { return }
            self.nsWindow.toggleFullScreen(nil)
        }
        window.orderFront()
        viewGeometryDidChange()
    }

    func show() {
        nsWindow.center()
        nsWindow.makeKeyAndOrderFront(nil)
        nsWindow.makeFirstResponder(view)
    }

    // MARK: Frames

    /// Ask for a frame at the next display refresh.
    func requestFrame() {
        guard !isClosed else { return }
        presenter.arm()
    }

    private func renderFrame(target: FrameTarget) {
        guard !isClosed else { return }
        // A display's headroom changes with its brightness, which posts no
        // notification; each frame reads it.
        updateDisplayHeadroom()
        // The scene asks for its own next frame while it animates.
        runSceneFrame(target)
    }

    /// Run the scene's frame and route the window's published root to this
    /// window's output, handing the input the frame shows to the presenter,
    /// which can match a known visual effect to drawable feedback.
    private func runSceneFrame(_ target: FrameTarget) {
        guard !isClosed, scene.activationState != .disconnected else { return }
        do {
            let frame = try scene.runFrame(
                FrameTime(
                    targetPresentationNanoseconds: target.presentationNanoseconds,
                    deadlineNanoseconds: target.deadlineNanoseconds,
                    refreshIntervalNanoseconds: target.refreshIntervalNanoseconds))
            let published = frame.published
            let root = published.visualContent.first {
                $0.id == window.id.rawValue && $0.visible && $0.rootLayerID != 0
            }?.rootLayerID
            guard !isClosed else { return }
            let animationEnd = presenter.publish(
                target: target,
                contextID: scene.visualContext.id.rawValue, root: root,
                input: frame.inputTimestampsNanoseconds)
            if let animationEnd { scene.uiContext.requestFrame(at: animationEnd) }
        } catch {
            NucleusLogger(subsystem: "mac-host").error(
                "scene \(request.id.rawValue) publication failed: \(error)")
        }
    }

    // MARK: Geometry

    /// The view's size or backing scale changed: resize the drawables, tell the
    /// window and the render core, and request an asynchronous frame.
    func viewGeometryDidChange() {
        guard !isClosed else { return }
        let size = view.bounds.size
        let scale = Double(nsWindow.backingScaleFactor)
        let width = max(1, Double(size.width))
        let height = max(1, Double(size.height))
        let display: (UInt64, WindowFrameProbe.Refresh)? = nsWindow.screen.flatMap { screen in
            guard
                let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                    as? NSNumber
            else { return nil }
            let shortest = FrameTarget.nanoseconds(screen.minimumRefreshInterval)
            let longest = FrameTarget.nanoseconds(screen.maximumRefreshInterval)
            let rate: WindowFrameProbe.Refresh =
                shortest == 0 ? .unknown : (shortest == longest ? .fixed(shortest) : .variable)
            return (number.uint64Value, rate)
        }
        guard
            presenter.resize(
                MacWindowGeometry(
                    size: CGSize(width: width, height: height),
                    backing: view.convertToBacking(view.bounds).size,
                    scale: scale, maximumFPS: nsWindow.screen?.maximumFramesPerSecond ?? 0,
                    displayID: display?.0, refresh: display?.1 ?? .unknown))
        else { return }
        window.setFrame(Rect(x: 0, y: 0, width: width, height: height))
        window.setSurfaceAssociation(
            WindowSurfaceAssociation(
                surfaceID: PresentationSurfaceID(rawValue: outputID),
                transform: WindowSurfaceTransform(
                    backingScaleFactor: BackingScaleFactor(scale))))
        scene.displayBounds = Rect(x: 0, y: 0, width: width, height: height)
        requestFrame()
    }

    func viewAttachmentChanged(_ attached: Bool) {
        self.attached = attached
        presenter.setVisible(attached && nsWindow.occlusionState.contains(.visible))
        requestFrame()
    }

    // MARK: Input

    func deliver(_ record: MacInputRecord) {
        guard !isClosed else { return }
        MacInputTranslation.deliver(record, to: window)
    }

    /// Show the scene's cursor while the pointer is over the view.
    func applyCursor() {
        let point = view.convert(nsWindow.mouseLocationOutsideOfEventStream, from: nil)
        guard view.bounds.contains(point) else { return }
        MacCursorShape(cursor).cursor.set()
    }

    // MARK: Appearance and activation

    func apply(_ colorScheme: SystemColorScheme) {
        scene.uiContext.updateEnvironment(colorScheme.environment)
        scene.palette = colorScheme.palette
        requestFrame()
    }

    func applicationActivationDidChange(isActive: Bool) {
        guard !isClosed else { return }
        scene.transition(to: isActive ? .active : .inactive)
        requestFrame()
    }

    /// The headroom of the screen the window is on, which the scene reads.
    private func updateDisplayHeadroom() {
        guard let screen = nsWindow.screen else { return }
        scene.displayHeadroom = DisplayHeadroom(
            current: Float(screen.maximumExtendedDynamicRangeColorComponentValue),
            potential: Float(screen.maximumPotentialExtendedDynamicRangeColorComponentValue))
        presenter.setHeadroom(scene.displayHeadroom.current)
    }

    // MARK: NSWindowDelegate

    func windowDidEnterFullScreen(_ notification: Notification) { reconcileFullScreen() }
    func windowDidExitFullScreen(_ notification: Notification) { reconcileFullScreen() }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { reconcileFullScreen() }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { reconcileFullScreen() }

    private func reconcileFullScreen() {
        guard !isClosed else { return }
        viewGeometryDidChange()
        window.confirmFullScreen(nsWindow.styleMask.contains(.fullScreen))
    }

    func windowDidChangeScreen(_ notification: Notification) {
        updateDisplayHeadroom()
        viewGeometryDidChange()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        MacInputTranslation.setKey(true, for: window)
        requestFrame()
    }

    func windowDidResignKey(_ notification: Notification) {
        MacInputTranslation.setKey(false, for: window)
        requestFrame()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if attached && nsWindow.occlusionState.contains(.visible) {
            presenter.setVisible(true)
            requestFrame()
        } else {
            presenter.setVisible(false)
        }
    }

    func windowWillClose(_ notification: Notification) {
        close()
    }

    /// Tear the scene down: stop frames, revoke the output, disconnect
    /// the scene, and release its output. Idempotent.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        window.requestFullScreen = nil
        window.confirmFullScreen(false)
        presenter.detach()
        scene.onCursorChange = nil
        do {
            try scene.disconnect()
        } catch {
            NucleusLogger(subsystem: "mac-host").error(
                "scene \(request.id.rawValue) disconnect failed: \(error)")
        }
        scene.uiContext.imageRequests.shutdown()
        scene.uiContext.services.pasteboard.shutdown()
        nsWindow.delegate = nil
        view.controller = nil
        host.sceneDidClose(self)
    }
}

/// A panel that can take key focus without a title bar, as lock and overlay
/// surfaces need.
final class MacScenePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
#endif
