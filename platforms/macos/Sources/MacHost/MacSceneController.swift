// One presented scene: its AppKit window, its Metal-backed content view, and
// its output in the shared render core. The controller turns AppKit's window
// lifecycle into scene lifecycle, routes translated input into the scene, and
// runs the scene's frames.
//
// AppKit runs one requested UI frame per delivered presentation target.
#if os(macOS)
import AppKit
internal import ApplePresentation
import BitmeadowApp
import BitmeadowPresentation
import BitmeadowDiagnostics
import BitmeadowUI
import QuartzCore

@MainActor
final class MacSceneController: NSObject, NSWindowDelegate {
    private unowned let host: BitmeadowMacHost
    let request: ScenePresentationRequest
    let scene: WindowScene
    let window: Window
    let outputID: UInt64
    let nsWindow: NSWindow
    private let view: MacSceneView
    private let presenter: any AppleWindowOutput

    private var cursor: Cursor = .arrow
    private var isClosed = false
    /// The application asked for fullscreen before the window was shown.
    private var opensInFullScreen = false
    private var attached = false
    private var restoredFrame: (window: NSRect, content: NSRect)?
    private var transition: UUID?
    private var immersive: MacImmersivePresentation?
    private var transitioning: Bool { transition != nil }
    private var resizeClock: CADisplayLink?
    private var movedSinceRefresh = false
    private var lastResizeSubmission: UInt64?
    private var resizing: Bool { resizeClock != nil }

    init?(
        host: BitmeadowMacHost,
        request: ScenePresentationRequest,
        scene: WindowScene,
        window: Window,
        outputID: UInt64,
        makeOutput: (UInt64, CAMetalLayer) -> (any AppleWindowOutput)?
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
            nsWindow = MacApplicationWindow(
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
        presenter.onTransitionFrame = { [weak self] in self?.transitionFrameArrived() }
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
        if request.role == .application && request.activationPolicy == .automatic {
            window.requestImmersive = { [weak self] active in
                self?.setImmersive(active) ?? false
            }
        }
        window.requestFullScreen = { [weak self] active in
            guard let self, !self.isClosed else { return }
            // AppKit runs the transition from a window on screen. A request
            // made before that waits for `show`.
            guard self.nsWindow.isVisible else {
                self.opensInFullScreen = active
                return
            }
            guard self.nsWindow.styleMask.contains(.fullScreen) != active else { return }
            self.nsWindow.toggleFullScreen(nil)
        }
        window.orderFront()
        viewGeometryDidChange()
    }

    func show() {
        nsWindow.center()
        nsWindow.makeKeyAndOrderFront(nil)
        nsWindow.makeFirstResponder(view)
        if opensInFullScreen {
            opensInFullScreen = false
            nsWindow.toggleFullScreen(nil)
        }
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
        do {
            try presenter.runFrame(target, scene: scene, window: window)
        } catch {
            BitmeadowLogger(subsystem: "mac-host").error(
                "scene \(request.id.rawValue) publication failed: \(error)")
        }
    }

    // MARK: Geometry

    /// AppKit drives moving geometry. If the user holds the edge still
    /// across a refresh, return pacing to Metal so animations keep going.
    /// This view clock never supplies or acquires a drawable.
    private func trackResize() {
        movedSinceRefresh = true
        guard !resizing else { return }
        let clock = view.displayLink(target: self, selector: #selector(checkResize(_:)))
        resizeClock = clock
        clock.add(to: .main, forMode: .common)
        presenter.setTransitioning(true)
    }

    @objc private func checkResize(_ clock: CADisplayLink) {
        guard clock === resizeClock else { return }
        if !movedSinceRefresh { endLiveResize() }
        movedSinceRefresh = false
    }

    func endLiveResize() {
        lastResizeSubmission = nil
        guard let resizeClock else { return }
        resizeClock.invalidate()
        self.resizeClock = nil
        if !isClosed { presenter.setTransitioning(transitioning) }
    }

    /// A frame of the moving window finished that nobody waited for: the one
    /// a transition opens with, or one later than the wait allows.
    private func transitionFrameArrived() {
        guard !isClosed else { return }
        presenter.takeTransitionFrame(waiting: false)?.present()
    }

    /// The view's size or backing scale changed: resize the drawables and tell
    /// the window and the render core. While the size moves, lay out at once
    /// and show the frame in the transaction that moves the window, so no
    /// image is scaled to a frame it was not drawn for. Otherwise request an
    /// asynchronous frame.
    func viewGeometryDidChange() {
        guard !isClosed else { return }
        if let immersive { scene.insets = immersive.insets(in: view) }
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
                AppleWindowGeometry(
                    size: CGSize(width: width, height: height),
                    backing: view.convertToBacking(view.bounds).size,
                    scale: scale, maximumFPS: nsWindow.screen?.maximumFramesPerSecond ?? 0,
                    displayID: display?.0, refresh: display?.1 ?? .unknown))
        else { return }
        if view.inLiveResize && !transitioning {
            trackResize()
        } else if !transitioning && attached && nsWindow.occlusionState.contains(.visible)
            && (scene.displayBounds.width != width || scene.displayBounds.height != height)
        {
            // An isolated change can use the normal display link. If another
            // size supersedes it before submission, let AppKit drive the burst.
            let submitted = presenter.gate.usage.submitted
            if resizing || lastResizeSubmission == submitted { trackResize() }
            lastResizeSubmission = submitted
        } else {
            lastResizeSubmission = nil
        }
        window.setFrame(Rect(x: 0, y: 0, width: width, height: height))
        window.setSurfaceAssociation(
            WindowSurfaceAssociation(
                surfaceID: PresentationSurfaceID(rawValue: outputID),
                transform: WindowSurfaceTransform(
                    backingScaleFactor: BackingScaleFactor(scale))))
        scene.displayBounds = Rect(x: 0, y: 0, width: width, height: height)
        requestFrame()
        if presenter.layOutTransition() {
            presenter.takeTransitionFrame(waiting: true)?.present()
        }
    }

    func viewAttachmentChanged(_ attached: Bool) {
        lastResizeSubmission = nil
        self.attached = attached
        presenter.setVisible(
            attached && (transitioning || nsWindow.occlusionState.contains(.visible)))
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
        if !isActive { restoreImmersive() }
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

    // MARK: Immersive presentation

    private func setImmersive(_ active: Bool) -> Bool {
        guard !isClosed else { return false }
        if !active {
            guard let immersive else { return false }
            if !immersive.exiting {
                immersive.exiting = true
                animateImmersive(immersive, entering: false)
            }
            return true
        }
        if let immersive, immersive.exiting {
            immersive.exiting = false
            animateImmersive(immersive, entering: true)
            return true
        }
        guard host.immersiveOwner == nil, !transitioning, restoredFrame == nil,
            NSApp.isActive, let native = nsWindow as? MacApplicationWindow,
            native.isKeyWindow, native.isVisible, !native.styleMask.contains(.fullScreen),
            let screen = native.screen
        else { return false }
        let session = MacImmersivePresentation(native, screen: screen)
        immersive = session
        host.immersiveOwner = self
        session.enter { [weak self] in self?.window.requestPresentation(.windowed) }
        guard immersive === session else { return false }
        animateImmersive(session, entering: true)
        return true
    }

    private func animateImmersive(_ session: MacImmersivePresentation, entering: Bool) {
        let token = UUID()
        transition = token
        presenter.setTransitioning(true)
        let destination = entering ? session.screenFrame : session.content
        let finish = { @MainActor [weak self] in
            guard let self, self.transition == token, self.immersive === session else { return }
            self.transition = nil
            if !entering || self.nsWindow.frame != destination {
                self.restoreImmersive()
                return
            }
            self.viewGeometryDidChange()
            self.presenter.setTransitioning(self.resizing)
            self.presenter.setVisible(
                self.attached && self.nsWindow.occlusionState.contains(.visible))
            self.window.confirmPresentation(.immersive)
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            nsWindow.setFrame(destination, display: true)
            finish()
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                nsWindow.animator().setFrame(destination, display: true)
            } completionHandler: {
                finish()
            }
        }
    }

    private func restoreImmersive() {
        guard let session = immersive else { return }
        let interrupted = transitioning
        immersive = nil
        transition = nil
        session.restore(closing: isClosed, interrupted: interrupted)
        host.immersiveOwner = nil
        scene.insets = SceneInsets()
        if !isClosed {
            viewGeometryDidChange()
            presenter.setTransitioning(resizing)
            presenter.setVisible(attached && nsWindow.occlusionState.contains(.visible))
        }
        window.confirmPresentation(.windowed)
    }

    func screenConfigurationChanged() {
        // Hiding and restoring system chrome also changes the visible frame.
        if let immersive, !immersive.isOnOriginalDisplay { restoreImmersive() }
        viewGeometryDidChange()
    }

    // MARK: NSWindowDelegate

    func customWindowsToEnterFullScreen(for window: NSWindow) -> [NSWindow]? {
        guard !isClosed, !(window is NSPanel),
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            window.screen != nil
        else { return nil }
        restoredFrame = (window.frame, window.contentRect(forFrameRect: window.frame))
        return [window]
    }

    func customWindowsToExitFullScreen(for window: NSWindow) -> [NSWindow]? {
        guard !isClosed, restoredFrame != nil,
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else { return nil }
        return [window]
    }

    func window(
        _ window: NSWindow, startCustomAnimationToEnterFullScreenWithDuration duration: TimeInterval
    ) {
        guard let screen = window.screen else { return }
        var frame = screen.frame
        frame.size.height = (frame.height - screen.safeAreaInsets.top).rounded(.down)
        animate(to: frame, entering: true, duration: duration)
    }

    func window(
        _ window: NSWindow, startCustomAnimationToExitFullScreenWithDuration duration: TimeInterval
    ) {
        guard let restoredFrame else { return }
        animate(to: restoredFrame.content, entering: false, duration: duration)
    }

    private func animate(to frame: NSRect, entering: Bool, duration: TimeInterval) {
        guard !isClosed else { return }
        let token = UUID()
        transition = token
        presenter.setTransitioning(true)
        presenter.setVisible(attached)
        if entering { nsWindow.styleMask.insert(.fullScreen) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            nsWindow.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            // Removing fullscreen chrome before shrinking the content lets
            // AppKit constrain the starting frame to the desktop work area.
            guard let self, !self.isClosed, !entering, self.transition == token,
                let restored = self.restoredFrame
            else { return }
            self.nsWindow.styleMask.remove(.fullScreen)
            self.nsWindow.setFrame(restored.window, display: true)
        }
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        window.fullScreenDestination = true
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        window.fullScreenDestination = false
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        reconcileFullScreen(success: true)
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        reconcileFullScreen(success: true)
    }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { reconcileFullScreen() }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { reconcileFullScreen() }

    private func reconcileFullScreen(success: Bool = false) {
        guard !isClosed, immersive == nil else { return }
        if transitioning {
            transition = nil
            presenter.setTransitioning(resizing)
            presenter.setVisible(attached && nsWindow.occlusionState.contains(.visible))
        }
        if !nsWindow.styleMask.contains(.fullScreen) { restoredFrame = nil }
        viewGeometryDidChange()
        let active = nsWindow.styleMask.contains(.fullScreen)
        if !success { window.fullScreenDestination = nil }
        window.confirmFullScreen(active)
        // AppKit ignores another toggle inside its completion notification.
        // Include requests made by confirmation observers in the reversal.
        guard let destination = window.fullScreenDestination else { return }
        if destination == active {
            window.fullScreenDestination = nil
            return
        }
        Task { @MainActor [weak self] in
            guard let self, !self.isClosed, let latest = self.window.fullScreenDestination
            else { return }
            self.window.fullScreenDestination = nil
            if latest != active {
                self.window.requestPresentation(latest ? .fullScreen : .windowed)
            }
        }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        updateDisplayHeadroom()
        screenConfigurationChanged()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        MacInputTranslation.setKey(true, for: window)
        requestFrame()
    }

    func windowDidResignKey(_ notification: Notification) {
        restoreImmersive()
        MacInputTranslation.setKey(false, for: window)
        requestFrame()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        lastResizeSubmission = nil
        if attached && (transitioning || nsWindow.occlusionState.contains(.visible)) {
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
        endLiveResize()
        window.requestImmersive = nil
        window.requestFullScreen = nil
        window.fullScreenDestination = nil
        restoreImmersive()
        window.confirmFullScreen(false)
        presenter.detach()
        scene.onCursorChange = nil
        do {
            try scene.disconnect()
        } catch {
            BitmeadowLogger(subsystem: "mac-host").error(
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
