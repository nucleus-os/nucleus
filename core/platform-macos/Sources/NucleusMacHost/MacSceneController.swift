// One presented scene: its AppKit window, its Metal-backed content view, and
// its output in the shared render core. The controller turns AppKit's window
// lifecycle into scene lifecycle, routes translated input into the scene, and
// runs the scene's frames.
//
// A frame, whether the display link or a live-resize step asks for it:
// sample the scene's animations and per-frame callbacks at the predicted
// presentation time, publish the scene, advance the retained tree's layer
// animations, and let the render core record and present the window's output.
// The display link pauses once nothing animates and nothing is waiting to
// present, and anything that changes the scene asks for a frame again.

#if os(macOS)
import AppKit
import NucleusApp
import NucleusDiagnostics
import NucleusRenderer
import NucleusRendererMetal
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
    private let presenter: MetalLayerPresenter

    /// Set when the scene's animation clock asked for frames; cleared by the
    /// frame that samples it unless work remains.
    private var animationDemand = false
    /// Set when something changed that a frame has not presented yet.
    private var framePending = true
    private var cursor: Cursor = .arrow
    private var isClosed = false

    init(
        host: NucleusMacHost,
        request: ScenePresentationRequest,
        scene: WindowScene,
        window: Window,
        outputID: UInt64,
        gpu: MetalRenderGPU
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
        presenter = MetalLayerPresenter(gpu: gpu, outputID: outputID, layer: view.metalLayer)
        super.init()

        view.controller = self
        nsWindow.contentView = view
        nsWindow.delegate = self
        nsWindow.acceptsMouseMovedEvents = true
        scene.onCursorChange = { [weak self] cursor in
            self?.cursor = cursor
            self?.applyCursor()
        }
        scene.uiContext.setAnimationFrameRequestHandler { [weak self] in
            self?.animationDemand = true
            self?.requestFrame()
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
        framePending = true
        view.isDisplayLinkPaused = false
    }

    func displayLinkDidFire(targetTimestamp: CFTimeInterval) {
        renderFrame(predictedPresentationNanoseconds: Self.nanoseconds(targetTimestamp))
    }

    private func renderFrame(predictedPresentationNanoseconds time: UInt64) {
        guard !isClosed else { return }
        if animationDemand {
            animationDemand = scene.uiContext.advanceAnimations(
                predictedPresentationNanoseconds: time)
        }
        publish()
        let layersAnimating = host.advanceLayerAnimations(to: time)
        if presenter.isReadyToPresent(outputID) {
            _ = host.core.renderReady(backend: presenter)
            framePending = presenter.acquisitionFailed
        }
        // A replaced external frame returns to its producer only once the
        // composition that last sampled it completes, which a frame that
        // presented nothing new still has to observe.
        if host.core.gpu.hasRetiredClientImages { host.core.releaseRetiredGpuResources() }
        // A hidden window draws nothing; becoming visible asks for a frame.
        view.isDisplayLinkPaused =
            !presenter.isVisible
            || !(animationDemand || layersAnimating || framePending
                || host.core.gpu.hasRetiredClientImages)
    }

    /// Publish the scene into the retained tree and route the window's
    /// published root to this window's output. Publishing an unchanged scene
    /// commits nothing.
    func publish() {
        guard !isClosed, scene.activationState != .disconnected else { return }
        do {
            let published = try scene.publish()
            let root = published.visualContent.first {
                $0.id == window.id.rawValue && $0.visible && $0.rootLayerID != 0
            }?.rootLayerID
            host.core.setOutputRoots(
                outputID: outputID,
                contextID: scene.visualContext.id.rawValue,
                rootLayerIDs: root.map { [$0] } ?? [])
        } catch {
            NucleusLogger(subsystem: "mac-host").error(
                "scene \(request.id.rawValue) publication failed: \(error)")
        }
    }

    // MARK: Geometry

    /// The view's size or backing scale changed: resize the drawables, tell the
    /// window and the render core, and redraw. During live resize the frame
    /// renders now, presenting with the transaction that resizes the window.
    func viewGeometryDidChange() {
        guard !isClosed else { return }
        let size = view.bounds.size
        let scale = Double(nsWindow.backingScaleFactor)
        let width = max(1, Double(size.width))
        let height = max(1, Double(size.height))
        let pixelWidth = Int((width * scale).rounded())
        let pixelHeight = Int((height * scale).rounded())
        presenter.resize(pixelWidth: pixelWidth, pixelHeight: pixelHeight, scale: scale)
        window.setFrame(Rect(x: 0, y: 0, width: width, height: height))
        window.setSurfaceAssociation(
            WindowSurfaceAssociation(
                surfaceID: PresentationSurfaceID(rawValue: outputID),
                transform: WindowSurfaceTransform(
                    backingScaleFactor: BackingScaleFactor(scale))))
        scene.displayBounds = Rect(x: 0, y: 0, width: width, height: height)
        host.core.attachOutputGeometry(
            outputID: outputID, logicalX: 0, logicalY: 0,
            logicalWidth: width, logicalHeight: height,
            pixelWidth: UInt32(pixelWidth), pixelHeight: UInt32(pixelHeight),
            fractionalScale: scale)
        if view.inLiveResize {
            presenter.waitForFrameSlot()
            renderFrame(predictedPresentationNanoseconds: Self.nanoseconds(CACurrentMediaTime()))
        } else {
            requestFrame()
        }
    }

    func liveResizeDidChange(isResizing: Bool) {
        presenter.presentsWithTransaction = isResizing
        requestFrame()
    }

    // MARK: Input

    func deliver(_ record: MacInputRecord) {
        guard !isClosed, var event = MacInputTranslation.event(record) else { return }
        if event.isPointerEvent {
            event.location = scene.scenePoint(event.location, in: window)
        }
        _ = scene.dispatchEvent(event)
        requestFrame()
    }

    /// Show the scene's cursor while the pointer is over the view.
    func applyCursor() {
        let point = view.convert(nsWindow.mouseLocationOutsideOfEventStream, from: nil)
        guard view.bounds.contains(point) else { return }
        MacCursorShape(cursor).cursor.set()
    }

    // MARK: Appearance and activation

    func apply(_ colorScheme: MacColorScheme) {
        scene.uiContext.updateEnvironment(colorScheme.environment)
        scene.palette = colorScheme.palette
        requestFrame()
    }

    func applicationActivationDidChange(isActive: Bool) {
        guard !isClosed else { return }
        scene.transition(to: isActive ? .active : .inactive)
        requestFrame()
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        scene.makeKey(window)
        requestFrame()
    }

    func windowDidResignKey(_ notification: Notification) {
        if scene.keyWindow === window { scene.resignKey() }
        requestFrame()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if nsWindow.occlusionState.contains(.visible) {
            presenter.resumeSession()
            requestFrame()
        } else {
            presenter.pauseSession()
        }
    }

    func windowWillClose(_ notification: Notification) {
        close()
    }

    /// Tear the scene down: stop frames, let in-flight frames finish, disconnect
    /// the scene, and release its output. Idempotent.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        view.isDisplayLinkPaused = true
        view.invalidateDisplayLink()
        presenter.waitForIdle()
        scene.uiContext.setAnimationFrameRequestHandler(nil)
        scene.onCursorChange = nil
        do {
            try scene.disconnect()
        } catch {
            NucleusLogger(subsystem: "mac-host").error(
                "scene \(request.id.rawValue) disconnect failed: \(error)")
        }
        host.core.detachOutputGeometry(outputID: outputID)
        nsWindow.delegate = nil
        view.controller = nil
        host.sceneDidClose(self)
    }

    /// `CACurrentMediaTime` seconds — the display link's clock — in nanoseconds.
    private static func nanoseconds(_ seconds: CFTimeInterval) -> UInt64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return UInt64(seconds * 1_000_000_000)
    }
}

/// A panel that can take key focus without a title bar, as lock and overlay
/// surfaces need.
final class MacScenePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
#endif
