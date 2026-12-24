// The scene feeder: the bridge from the authoritative Swift window model
// (`NucleusCompositorServer`) to the scene author (`WindowSceneAuthor` in
// `CompositorWindowScene`). This is the live, sole scene authority for
// managed windows.
//
// The feeder knows the window model, not layers; the author knows layers, not
// the model. The feeder translates driver and model events into author
// events: a window opened, closed, minimized, or restored; its frame changed,
// at once or animated; its client's content landed for a resize; the window
// order changed. Lifecycle events reach the author when they happen. Frame,
// layout, visibility, and order changes accumulate in the model, and `flush()`
// publishes them at the frame, after the latch applies ready layout
// transactions. Nothing re-authors a window every frame: the author issues a
// layer transaction only for what changed, and motion is layer animation the
// renderer evaluates at each output's target.

import Glibc
internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowScene
import NucleusDiagnostics
internal import Layers
internal import LinuxPrimitives
import Tracy

import struct RenderModel.TextureHandle
import struct NucleusGraphics.BufferPixelSize

@MainActor
final class SceneFeeder: BackgroundEffectDelegate, KdeBlurDelegate {
    /// The tiling spring: critically damped at 26 rad/s, which settles a
    /// typical move in about a quarter second. Every window motion and effect
    /// runs on it.
    static let spring = WindowSpring(mass: 1, stiffness: 676, damping: 52)

    /// A closed window's scene, fading out over a snapshot of its content.
    private struct Departure {
        /// Released with the departure, after its layers are removed.
        let snapshot: SurfaceSnapshot?
        let outputID: UInt64?
    }

    /// The live scene author (the installed `WindowSceneHost` conformer). The
    /// feeder calls it directly, Swift→Swift. The author owns every layer id and
    /// the compositor-root hosting; the feeder supplies only the surface id,
    /// geometry, content, and order.
    private let author: WindowSceneAuthor
    private let model: RouterModel
    private var server: NucleusCompositorServer { model.server }
    private let injectedRenderService: (any CompositorRenderService)?
    private var reportedAuthorFailures: Set<String> = []

    /// Departing scenes by their author key.
    private var departures: [UInt64: Departure] = [:]
    /// Departures whose animation completed within the commit that began it.
    private var departedEarly: Set<UInt64> = []
    /// Snapshots covering a window's content through a resize, by root
    /// surface id, until they dissolve into the client's new content.
    private var resizeSnapshots: [UInt32: SurfaceSnapshot] = [:]
    /// Windows mapped since the last flush, which open with a fade.
    private var opening: Set<WindowID> = []

    /// Whether the window mapped and its open fade has not started: it is
    /// not on screen yet.
    func isOpening(_ id: WindowID) -> Bool { opening.contains(id) }
    /// Minimized windows still animating out, by window id, with their root
    /// surface: they stay in the order until the animation ends.
    private var minimizing: [WindowID: UInt32] = [:]
    /// The windows that were minimized at the last flush.
    private var wereMinimized: Set<WindowID> = []
    /// The order last published, departing scenes included.
    private var publishedOrder: [UInt64] = []

    /// Called with a window's layer context when what it shows changes: its
    /// client committed content, or its layout changed.
    var onWindowContentChanged: ((UInt32) -> Void)?

    /// Resolves router surfaces by wire id so the flush can push output
    /// membership (`wl_surface.enter`/`leave` + preferred scale) directly to the
    /// surface model. Weak: the runtime owns the compositor.
    weak var compositor: WlCompositor?

    init(
        author: WindowSceneAuthor,
        model: RouterModel,
        renderService: (any CompositorRenderService)? = nil
    ) {
        self.author = author
        self.model = model
        self.injectedRenderService = renderService
    }

    private var renderService: (any CompositorRenderService)? {
        injectedRenderService ?? server.renderService
    }

    /// The layers a capture of the window `windowID` draws: its scene's root
    /// over its frame, at the scale of its output. Nil while it has no scene.
    func captureLayers(ofWindow windowID: UInt64) -> WindowCaptureLayers? {
        guard let window = server.window(id: windowID), window.mapped else { return nil }
        let surfaceID = UInt64(window.surfaceObjectId)
        guard let scene = author.scene(for: surfaceID),
            let context = author.contextID(forSurface: surfaceID),
            let outputID = window.currentOutputID ?? server.layout.primaryDisplayID(),
            let display = server.layout.display(id: outputID)
        else { return nil }
        return WindowCaptureLayers(
            contextID: context.rawValue, rootLayerID: scene.rootLayer.rawValue,
            outputID: outputID, x: scene.frame.x, y: scene.frame.y,
            width: scene.frame.width, height: scene.frame.height,
            scale: display.fractionalScale)
    }

    /// Tell `onWindowContentChanged` the window that `surfaceID` belongs to
    /// changed.
    private func windowContentChanged(surfaceID: UInt64) {
        guard let onWindowContentChanged,
            let context = author.contextID(forSurface: surfaceID)
        else { return }
        onWindowContentChanged(context.rawValue)
    }

    @discardableResult
    private func authoring(
        _ operation: String, surfaceID: UInt64? = nil,
        _ body: () throws -> Void
    ) -> Bool {
        do {
            try body()
            return true
        } catch {
            let key = "\(operation):\(surfaceID.map(String.init) ?? "global"): \(error)"
            if reportedAuthorFailures.insert(key).inserted {
                NucleusLogger(subsystem: "scene-feeder").error(key)
            }
            return false
        }
    }

    // MARK: - Queries

    /// What the window's layers may cover: its frame, widened while a frame
    /// motion runs to everything the motion sweeps.
    func extent(of window: Window) -> WindowRect {
        let frame = window.frame
        guard window.surfaceObjectId != 0,
            let swept = author.motionExtent(surfaceID: UInt64(window.surfaceObjectId))
        else { return frame }
        let minX = min(frame.x, swept.x)
        let minY = min(frame.y, swept.y)
        let maxX = max(frame.x + frame.width, swept.x + swept.width)
        let maxY = max(frame.y + frame.height, swept.y + swept.height)
        return WindowRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Where the window's frame shows on screen: its presented values while a
    /// motion runs, whole points in size where that is on its way, else its
    /// frame.
    func presentedFrame(of window: Window) -> WindowRect {
        let frame = window.frame
        guard window.surfaceObjectId != 0,
            let presented = author.presentedFrame(surfaceID: UInt64(window.surfaceObjectId))
        else { return frame }
        return WindowRect(
            x: presented.x, y: presented.y,
            width: presented.width == frame.width ? frame.width : presented.width.rounded(),
            height: presented.height == frame.height ? frame.height : presented.height.rounded())
    }

    /// Where the scene as last evaluated shows each window, front to back.
    func shownWindows() -> [ShownWindow] {
        sceneOrder(sceneWindows()).reversed().map { window in
            var shown = ShownWindow(modelOf: window)
            if let place = author.presentedPlace(surfaceID: UInt64(window.surfaceObjectId)) {
                shown.place = place
            }
            return shown
        }
    }

    /// Whether any of the window's motions or effects is in flight.
    func isAnimating(_ window: Window) -> Bool {
        window.surfaceObjectId != 0
            && author.isAnimating(surfaceID: UInt64(window.surfaceObjectId))
    }

    /// Whether the window's frame is in motion: it eases to a frame of its
    /// own, not where a drag puts it.
    func isMoving(_ window: Window) -> Bool {
        window.surfaceObjectId != 0
            && author.motionExtent(surfaceID: UInt64(window.surfaceObjectId)) != nil
    }

    /// The windows in the scene, back to front: mapped and visible ones, and
    /// minimized ones still animating out. While the session is locked, only
    /// lock surfaces. The author-time lock filter is an efficiency measure; the
    /// render-time locked composition (`lockSurfaceContexts`) is the boundary.
    private func sceneWindows() -> [Window] {
        let locked = model.sessionLockGate.isActive()
        return server.windows.windows.filter {
            $0.surfaceObjectId != 0
                && ($0.visibleInScene() || minimizing[$0.id] != nil)
                && (!locked || $0.source == .lock)
        }
    }

    /// The scene's back-to-front order of `windows`. A fullscreen window
    /// stacks above everything it covers on its output, shell panels below
    /// the overlay layer included; once it fills its output, what it covers
    /// leaves the scene, as macOS gives a fullscreen window a space of its own.
    private func sceneOrder(_ windows: [Window]) -> [Window] {
        var order = windows
        for (owner, output, occluded) in server.fullscreenOcclusion() where !occluded.isEmpty {
            guard let ownerIndex = order.firstIndex(where: { $0 === owner }) else { continue }
            // Covered windows in front of the owner (panels, by layer) move
            // just behind it; everything else keeps its place.
            let covered = order[(ownerIndex + 1)...].filter { occluded.contains($0.id) }
            if !covered.isEmpty {
                order.removeAll { window in covered.contains { $0 === window } }
                let at = order.firstIndex(where: { $0 === owner }) ?? order.endIndex
                order.insert(contentsOf: covered, at: at)
            }
            if let rect = server.layout.display(id: output)?.logicalRect,
                !isAnimating(owner), Self.covers(presentedFrame(of: owner), rect)
            {
                order.removeAll { occluded.contains($0.id) }
            }
        }
        return order
    }

    private static func covers(_ frame: WindowRect, _ rect: LogicalRect) -> Bool {
        frame.x <= rect.x && frame.y <= rect.y
            && frame.x + frame.width >= rect.x + rect.width
            && frame.y + frame.height >= rect.y + rect.height
    }

    /// The window surfaces a frame of `outputID` shows: each scene-visible
    /// window that covers the output and that no fullscreen window above it
    /// covers.
    func shownRootSurfaceIDs(outputID: UInt64) -> Set<UInt32> {
        guard let output = server.layout.display(id: outputID) else { return [] }
        let occluded = server.fullscreenOccludedWindowIDs()
        let locked = model.sessionLockGate.isActive()
        let rect = output.logicalRect
        var shown: Set<UInt32> = []
        for window in server.windows.windows
        where window.surfaceObjectId != 0 && window.visibleInScene()
            && (!locked || window.source == .lock) && !occluded.contains(window.id)
        {
            let extent = extent(of: window)
            let overlap = Self.overlapArea(
                x: extent.x, y: extent.y, w: Double(extent.width), h: Double(extent.height),
                rx: rect.x, ry: rect.y, rw: rect.width, rh: rect.height)
            if overlap > 0 { shown.insert(window.surfaceObjectId) }
        }
        return shown
    }

    // MARK: - Lifecycle events

    /// A window's surface mapped: create its scene tree, hosted beneath the
    /// compositor root, and publish content imported before the role's map
    /// callback. Wayland latches scene content before role state, so first-map
    /// content lands as part of this operation. An application window opens
    /// with a fade at the next flush.
    func windowMapped(
        surfaceID: UInt32,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        clientSurfaceID: UInt32 = 0,
        sample: ContentSample? = nil
    ) {
        authoring("attach window", surfaceID: UInt64(surfaceID)) {
            _ = try author.surfaceAttached(
                surfaceID: UInt64(surfaceID),
                frame: GeometryRect(x: x, y: y, width: width, height: height))
            if clientSurfaceID != 0 {
                try author.setContent(
                    surfaceID: UInt64(surfaceID),
                    content: .external(ClientSurfaceContent(handle: UInt64(clientSurfaceID))),
                    contentSample: sample)
            }
        }
        if let window = server.windows.window(bySurfaceObjectId: surfaceID),
            Self.isApplicationWindow(window)
        {
            opening.insert(window.id)
        }
    }

    /// Tear a window scene down at once: the failure, security, and special-
    /// surface path. A closing application window departs instead.
    func windowUnmapped(surfaceID: UInt32) {
        releaseResizeSnapshot(surfaceID: surfaceID)
        authoring("destroy window", surfaceID: UInt64(surfaceID)) {
            try author.surfaceDestroyed(surfaceID: UInt64(surfaceID))
        }
    }

    /// A window closed or unmapped. Its scene departs: the author keeps its
    /// layers over a snapshot of its last content, fades them out while
    /// scaling them to 0.95, and removes them when the animation ends. The
    /// snapshot is taken while the client's content is still registered.
    /// Returns false, changing nothing, when no departure is possible; the
    /// caller then tears the scene down with `windowUnmapped`.
    @discardableResult
    func windowClosed(_ window: Window, clientSurfaceID explicitClientSurfaceID: UInt32? = nil)
        -> Bool
    {
        let surfaceID = window.surfaceObjectId
        guard window.source == .xdg || window.source == .xwayland,
            surfaceID != 0, window.visibleInScene(),
            author.scene(for: UInt64(surfaceID)) != nil
        else { return false }
        let surface = compositor?.surface(id: surfaceID)
        let clientSurfaceID = explicitClientSurfaceID ?? surface?.renderClientSurfaceID ?? 0
        // Without a picture the window departs showing no content, which is
        // what the snapshot's layer then draws.
        let snapshot = snapshot(
            of: clientSurfaceID, shownOn: surface?.enteredOutputIDs ?? []
        ) { _ in }
        if let snapshot {
            guard
                authoring(
                    "cover closing window", surfaceID: UInt64(surfaceID),
                    {
                        try author.beginContentCrossfade(
                            surfaceID: UInt64(surfaceID), snapshotHandle: snapshot.handle.raw)
                    })
            else { return false }
            releaseResizeSnapshot(surfaceID: surfaceID, overlayReplaced: true)
        }
        // The departing scene shows only the snapshot: stop retaining the
        // client's live buffer.
        surfaceContentDetached(surfaceID: surfaceID)
        var key: UInt64?
        let departed = authoring("depart window", surfaceID: UInt64(surfaceID)) {
            key = try author.depart(surfaceID: UInt64(surfaceID), spring: Self.spring) {
                [weak self] key in
                guard let self else { return }
                if self.departures[key] == nil {
                    self.departedEarly.insert(key)
                } else {
                    self.removeDeparture(key)
                }
            }
        }
        guard departed, let key else { return false }
        departures[key] = Departure(snapshot: snapshot, outputID: window.currentOutputID)
        publishedOrder = publishedOrder.map { $0 == UInt64(surfaceID) ? key : $0 }
        opening.remove(window.id)
        minimizing[window.id] = nil
        if departedEarly.remove(key) != nil { removeDeparture(key) }
        RenderBridge.requestFrame(server: server, forWindowID: window.id)
        return true
    }

    /// Ask for a picture of what `clientSurfaceID` shows now, for layers on
    /// `outputs` to show from this moment on. Nil without content or a
    /// renderer. `failed` gets the snapshot when no renderer could take it,
    /// after this call and while something still holds it.
    private func snapshot(
        of clientSurfaceID: UInt32, shownOn outputs: Set<UInt64>,
        failed: @escaping @MainActor (SurfaceSnapshot) -> Void
    ) -> SurfaceSnapshot? {
        guard clientSurfaceID != 0, let renderService else { return nil }
        let snapshot = SurfaceSnapshot(in: server.snapshots)
        renderService.captureSurfaceSnapshot(
            snapshot.handle, of: clientSurfaceID, shownOn: outputs
        ) { [weak snapshot] in
            if let snapshot { failed(snapshot) }
        }
        return snapshot
    }

    private func removeDeparture(_ key: UInt64) {
        guard departures.removeValue(forKey: key) != nil else { return }
        authoring("remove departed window", surfaceID: key) {
            try author.surfaceDestroyed(surfaceID: key)
        }
        publishedOrder.removeAll { $0 == key }
    }

    /// Cover the window's content with a snapshot before a configure asks its
    /// client for a new size. The GPU copy is recorded into the next
    /// submission. When the resize lands the snapshot scales with the frame
    /// from where it was captured and dissolves into the client's new content.
    func captureForResize(_ window: Window) {
        let surfaceID = window.surfaceObjectId
        guard surfaceID != 0, window.visibleInScene(),
            author.scene(for: UInt64(surfaceID)) != nil,
            let surface = compositor?.surface(id: surfaceID),
            let snapshot = snapshot(
                of: surface.renderClientSurfaceID, shownOn: surface.enteredOutputIDs,
                failed: { [weak self] snapshot in
                    guard let self, self.resizeSnapshots[surfaceID] === snapshot else { return }
                    self.releaseResizeSnapshot(surfaceID: surfaceID)
                })
        else { return }
        guard
            authoring(
                "cover resizing window", surfaceID: UInt64(surfaceID),
                {
                    try author.beginContentCrossfade(
                        surfaceID: UInt64(surfaceID), snapshotHandle: snapshot.handle.raw)
                })
        else { return }
        releaseResizeSnapshot(surfaceID: surfaceID, overlayReplaced: true)
        resizeSnapshots[surfaceID] = snapshot
        Self.logResize(surfaceID, "covers its content")
    }

    /// A resize snapshot's step, at `CLOCK_MONOTONIC`, the clock frame
    /// presentations report on.
    private static func logResize(_ surfaceID: UInt32, _ step: String) {
        let ms = Double(LinuxMonotonicClock.nowNanoseconds()) / 1_000_000
        NucleusLogger(subsystem: "scene-feeder").info(
            "surface \(surfaceID): resize snapshot \(step) at \(String(format: "%.1f", ms)) ms")
    }

    /// The client's content for the window's new frame landed: the snapshot
    /// covering the old content dissolves into it on the tiling spring.
    func contentLanded(_ window: Window) {
        let surfaceID = window.surfaceObjectId
        guard let snapshot = resizeSnapshots[surfaceID] else { return }
        Self.logResize(surfaceID, "dissolves")
        authoring("dissolve resize snapshot", surfaceID: UInt64(surfaceID)) {
            try author.dissolveSnapshot(surfaceID: UInt64(surfaceID), spring: Self.spring) {
                [weak self, weak snapshot] in
                Self.logResize(surfaceID, "is gone")
                guard let self, let snapshot, self.resizeSnapshots[surfaceID] === snapshot
                else { return }
                self.resizeSnapshots[surfaceID] = nil
            }
        }
    }

    /// Release the window's resize snapshot. Unless a newer overlay already
    /// replaced it, its overlay is removed too.
    private func releaseResizeSnapshot(surfaceID: UInt32, overlayReplaced: Bool = false) {
        guard resizeSnapshots.removeValue(forKey: surfaceID) != nil else { return }
        if !overlayReplaced {
            authoring("remove resize snapshot", surfaceID: UInt64(surfaceID)) {
                try author.endContentCrossfade(surfaceID: UInt64(surfaceID))
            }
        }
    }

    /// Direct manipulation takes the window: its frame motion stops at what it
    /// presents, and any resize snapshot dissolves.
    func endMotion(_ window: Window, at frame: WindowRect) {
        let surfaceID = window.surfaceObjectId
        guard surfaceID != 0 else { return }
        authoring("end window motion", surfaceID: UInt64(surfaceID)) {
            try author.endFrameMotion(
                surfaceID: UInt64(surfaceID),
                at: GeometryRect(
                    x: frame.x, y: frame.y, width: frame.width,
                    height: frame.height))
        }
        contentLanded(window)
    }

    /// Security transition: no non-lock snapshot may stay retained once the
    /// lock gate activates. Departing scenes are removed and resize overlays
    /// end at once.
    func sessionLocked() {
        for key in departures.keys.sorted() { removeDeparture(key) }
        for windowID in minimizing.keys.sorted() {
            minimizing[windowID] = nil
        }
        for surfaceID in resizeSnapshots.keys.sorted() {
            releaseResizeSnapshot(surfaceID: surfaceID)
        }
    }

    /// An output went away: the departing scenes on it are removed at once.
    func outputRemoved(_ outputID: UInt64) {
        for (key, departure) in departures where departure.outputID == outputID {
            removeDeparture(key)
        }
    }

    // MARK: - The flush

    /// Publish everything that changed since the last flush, at the frame:
    /// each window's frame change with its motion, layout changes, minimize
    /// and restore, open fades, the window order, and output membership.
    func flush() {
        Trace.zone("scene_feeder.flush", color: Trace.Color.blue) {
            let focusedID = server.windows.focusedWindow?.id
            var minimized: Set<WindowID> = []
            for window in server.windows.windows {
                let motion = window.takeFrameMotion()
                let surfaceID = UInt64(window.surfaceObjectId)
                guard surfaceID != 0 else { continue }
                if window.mapped, window.minimized { minimized.insert(window.id) }
                guard window.mapped, author.scene(for: surfaceID) != nil else { continue }
                publishLayout(window, motion: motion, focused: window.id == focusedID)
                if opening.remove(window.id) != nil {
                    authoring("open window", surfaceID: surfaceID) {
                        try author.opened(surfaceID: surfaceID, spring: Self.spring)
                    }
                }
            }
            for window in server.windows.windows where Self.isApplicationWindow(window) {
                if minimized.contains(window.id), !wereMinimized.contains(window.id) {
                    beginMinimize(window)
                } else if !minimized.contains(window.id), wereMinimized.contains(window.id),
                    window.visibleInScene()
                {
                    minimizing[window.id] = nil
                    let surfaceID = UInt64(window.surfaceObjectId)
                    authoring("restore window", surfaceID: surfaceID) {
                        try author.restore(
                            surfaceID: surfaceID, from: minimizeTarget(window), spring: Self.spring)
                    }
                }
            }
            wereMinimized = minimized
            let windows = sceneWindows()
            publishOrder(sceneOrder(windows).map { UInt64($0.surfaceObjectId) })
            for window in windows where window.visibleInScene() {
                updateSurfaceMembership(window: window, extent: extent(of: window))
            }
        }
    }

    /// Author the window's layout from the model. A frame change carries its
    /// motion; everything else sets the model and leaves a motion running.
    private func publishLayout(_ window: Window, motion: WindowFrameMotion?, focused: Bool) {
        let surfaceID = UInt64(window.surfaceObjectId)
        let transition: WindowLayoutTransition
        switch motion {
        case .animated?:
            transition = .spring(Self.spring)
        case .follow?:
            transition =
                author.motionExtent(surfaceID: surfaceID) != nil ? .spring(Self.spring) : .immediate
        case .immediate?:
            transition = .immediate
        case nil:
            transition = .model
        }
        let frame = window.frame
        // Both the live tree and the resize snapshot scale this layer with
        // the viewport. Its bounds are the whole surface in points, including
        // CSD margins. Only the texture sample uses buffer pixels.
        let surface = compositor?.surface(id: window.surfaceObjectId)
        let width = surface?.committedLogicalWidth ?? window.committedLogicalSize.w
        let height = surface?.committedLogicalHeight ?? window.committedLogicalSize.h
        let offset = window.contentOffsetInSlot
        let insets = window.chromeInsets
        authoring("apply window layout", surfaceID: surfaceID) {
            try author.applyLayout(
                surfaceID: surfaceID,
                frame: GeometryRect(
                    x: frame.x, y: frame.y, width: frame.width,
                    height: frame.height),
                // The full committed surface, shifted by the negated geometry
                // origin so the visible sub-rect aligns with the content viewport.
                backingFrame: GeometryRect(
                    x: offset.x, y: offset.y,
                    width: max(1, width), height: max(1, height)),
                chromeInsets: CompositorWindowScene.WindowEdgeInsets(
                    top: insets.top, left: insets.left, bottom: insets.bottom,
                    right: insets.right),
                chromeFocused: focused,
                isFullscreen: window.activeFullscreen,
                transition: transition)
        }
        windowContentChanged(surfaceID: surfaceID)
    }

    /// Scale and fade a minimized window into its taskbar rectangle, else the
    /// bottom center of its output; it leaves the order when the animation
    /// ends.
    private func beginMinimize(_ window: Window) {
        let surfaceID = window.surfaceObjectId
        let windowID = window.id
        minimizing[windowID] = surfaceID
        let target = minimizeTarget(window)
        let animated = authoring("minimize window", surfaceID: UInt64(surfaceID)) {
            try author.minimize(
                surfaceID: UInt64(surfaceID), toward: target, spring: Self.spring
            ) { [weak self] in
                guard let self, self.minimizing[windowID] == surfaceID else { return }
                self.minimizing[windowID] = nil
                RenderBridge.requestFrame(server: self.server, forWindowID: windowID)
            }
        }
        if !animated { minimizing[windowID] = nil }
    }

    /// Where a minimized window goes: the rectangle the shell set for it with
    /// `zwlr_foreign_toplevel_handle_v1.set_rectangle`, else the bottom center
    /// of its output.
    private func minimizeTarget(_ window: Window) -> GeometryRect {
        if let rectangle = window.minimizeRectangle,
            let panel = server.windows.window(bySurfaceObjectId: rectangle.surfaceObjectId)
        {
            let content = panel.contentRect()
            let offset = panel.contentOffsetInSlot
            return GeometryRect(
                x: content.x + offset.x + Double(rectangle.x),
                y: content.y + offset.y + Double(rectangle.y),
                width: Double(max(1, rectangle.width)), height: Double(max(1, rectangle.height)))
        }
        let output =
            window.currentOutputID.flatMap { server.layout.display(id: $0) }
            ?? server.layout.displays.first
        let rect = output?.logicalRect ?? LogicalRect(x: 0, y: 0, width: 1, height: 1)
        return GeometryRect(
            x: rect.x + rect.width / 2, y: rect.y + rect.height, width: 1, height: 1)
    }

    /// Publish the back-to-front order of `surfaceIDs`, keeping each departing
    /// scene where it stood relative to the windows that remain.
    private func publishOrder(_ surfaceIDs: [UInt64]) {
        var order = surfaceIDs
        for (index, key) in publishedOrder.enumerated() where departures[key] != nil {
            let following = publishedOrder[(index + 1)...].first { order.contains($0) }
            if let following, let position = order.firstIndex(of: following) {
                order.insert(key, at: position)
            } else {
                order.append(key)
            }
        }
        for key in departures.keys.sorted() where !order.contains(key) { order.append(key) }
        publishedOrder = order
        authoring("set window order") { try author.setWindowOrder(order) }
    }

    private static func isApplicationWindow(_ window: Window) -> Bool {
        (window.source == .xdg || window.source == .xwayland) && window.isManagedAppWindow()
    }

    /// Repaint a window's traffic-light cluster (keyed by its root surface id) for a
    /// chrome hover/press transition, independent of layout. The input
    /// dispatch drives this directly.
    func setChromeButtonState(rootSurfaceID: UInt64, hovered: UInt32, pressed: UInt32) {
        authoring("update chrome buttons", surfaceID: rootSurfaceID) {
            try author.setChromeButtonState(
                surfaceID: rootSurfaceID, hovered: hovered, pressed: pressed)
        }
    }

    /// The layer-context ids of the mapped ext-session-lock surfaces on `outputID` (a
    /// surface with no resolved output is included as a defensive fallback).
    ///
    /// This is the enumeration for the session-lock security boundary: the render core
    /// restricts a locked output's scanout to exactly these contexts over an opaque
    /// ground, at the single composition choke point, independent of every scene
    /// authority that wrote to the tree (windows, overlay, cursor, …). Context ids
    /// round-trip unchanged through the layers→render-model lowering, so the render
    /// walk matches surfaces by the same id the author minted. The author-time filter
    /// in `authorFrame` is a complementary efficiency measure — it keeps hidden windows
    /// from being animated — not the boundary. An empty set blanks the output.
    func lockSurfaceContexts(outputID: UInt64) -> Set<UInt32> {
        var contexts: Set<UInt32> = []
        for window in server.windows.windows
        where window.source == .lock && window.mapped && window.surfaceObjectId != 0 {
            let onOutput = window.currentOutputID == nil || window.currentOutputID == outputID
            guard onOutput,
                let context = author.contextID(forSurface: UInt64(window.surfaceObjectId))
            else { continue }
            contexts.insert(context.rawValue)
        }
        return contexts
    }

    /// Publish a surface's freshly-uploaded GPU content (an client surface id) as its
    /// backing-layer content. Replaces option-b's `nucleus_render_layer_set_content`
    /// `@c` round-trip with a direct author call — the author resolves the surface's
    /// backing layer from its scene map.
    func surfaceContent(
        surfaceID: UInt32,
        clientSurfaceID: UInt32,
        sample: ContentSample? = nil,
        damage: [GeometryRect]? = nil
    ) {
        guard clientSurfaceID != 0 else { return }
        authoring("publish content", surfaceID: UInt64(surfaceID)) {
            try author.setContent(
                surfaceID: UInt64(surfaceID),
                content: .external(ClientSurfaceContent(handle: UInt64(clientSurfaceID))),
                contentDamage: damage,
                contentSample: sample)
        }
        windowContentChanged(surfaceID: UInt64(surfaceID))
    }

    /// Clear a detached surface's backing without tearing down its topology. Root
    /// window scenes may be removed immediately afterward; subsurfaces remain
    /// attached and can map again on a later buffer commit.
    func surfaceContentDetached(surfaceID: UInt32) {
        authoring("detach content", surfaceID: UInt64(surfaceID)) {
            try author.setContent(
                surfaceID: UInt64(surfaceID), content: .none,
                contentSample: ContentSample())
        }
    }

    func surfaceContentOpacity(
        surfaceID: UInt32,
        opacity: Double
    ) {
        authoring(
            "publish content opacity",
            surfaceID: UInt64(surfaceID)
        ) {
            try author.setContentOpacity(
                surfaceID: UInt64(surfaceID),
                opacity: opacity)
        }
    }

    /// Publish a subsurface's committed content: ensure its backing layer exists
    /// under the parent window's content viewport, position/size it at the
    /// subsurface offset, then set its content. Idempotent attach, so safe to call
    /// on every subsurface commit. No-ops until the parent window has a scene.
    func subsurfaceCommitted(
        surfaceID: UInt32, parentSurfaceID: UInt32,
        x: Double, y: Double, width: Double, height: Double,
        clientSurfaceID: UInt32, sample: ContentSample? = nil,
        damage: [GeometryRect]? = nil
    ) {
        guard clientSurfaceID != 0 else { return }
        let frame = GeometryRect(x: x, y: y, width: max(1, width), height: max(1, height))
        authoring("commit subsurface", surfaceID: UInt64(surfaceID)) {
            try author.childSurfaceAttached(
                surfaceID: UInt64(surfaceID), parentSurfaceID: UInt64(parentSurfaceID),
                kind: .subsurface, frame: frame)
            try author.layoutChildSurface(surfaceID: UInt64(surfaceID), frame: frame)
            try author.setContent(
                surfaceID: UInt64(surfaceID),
                content: .external(ClientSurfaceContent(handle: UInt64(clientSurfaceID))),
                contentDamage: damage, contentSample: sample)
        }
        windowContentChanged(surfaceID: UInt64(surfaceID))
    }

    /// Publish an xdg popup's committed content: ensure its backing layer exists
    /// under the parent window's popup layer (above the window content), position it
    /// at the parent-local placement, then set its content. Idempotent attach.
    func popupCommitted(
        surfaceID: UInt32, parentSurfaceID: UInt32,
        x: Double, y: Double, width: Double, height: Double,
        clientSurfaceID: UInt32, sample: ContentSample? = nil,
        damage: [GeometryRect]? = nil
    ) {
        guard clientSurfaceID != 0 else { return }
        let frame = GeometryRect(x: x, y: y, width: max(1, width), height: max(1, height))
        authoring("commit popup", surfaceID: UInt64(surfaceID)) {
            try author.childSurfaceAttached(
                surfaceID: UInt64(surfaceID), parentSurfaceID: UInt64(parentSurfaceID),
                kind: .popup, frame: frame)
            try author.layoutChildSurface(surfaceID: UInt64(surfaceID), frame: frame)
            try author.setContent(
                surfaceID: UInt64(surfaceID),
                content: .external(ClientSurfaceContent(handle: UInt64(clientSurfaceID))),
                contentDamage: damage, contentSample: sample)
        }
        windowContentChanged(surfaceID: UInt64(surfaceID))
    }

    /// Tear down a child surface's (subsurface/popup) backing layer. No-ops for a
    /// window or unknown id, so it is safe to call on every surface destruction.
    func childSurfaceDestroyed(surfaceID: UInt32) {
        authoring("detach child surface", surfaceID: UInt64(surfaceID)) {
            try author.childSurfaceDetached(surfaceID: UInt64(surfaceID))
        }
    }

    /// Compute the displays `extent` overlaps, update the window's router
    /// surface's entered-output set (the surface owns the enter/leave diff and
    /// the preferred-scale recompute), and record the dominant (largest-overlap)
    /// output on a managed window. A layer-shell window keeps its pinned output.
    private func updateSurfaceMembership(window: Window, extent: WindowRect) {
        var ids: Set<UInt64> = []
        var dominantID: UInt64?
        var dominantArea = 0.0
        for display in server.layout.displays {
            let r = display.logicalRect
            let area = Self.overlapArea(
                x: extent.x, y: extent.y, w: Double(extent.width), h: Double(extent.height),
                rx: r.x, ry: r.y, rw: r.width, rh: r.height)
            guard area > 0 else { continue }
            ids.insert(display.id)
            if area > dominantArea {
                dominantArea = area
                dominantID = display.id
            } else if area == dominantArea,
                display.id == window.currentOutputID
            {
                // An exact boundary tie retains affinity so tiny coordinate
                // changes cannot oscillate a window between displays.
                dominantID = display.id
            }
        }
        if window.isManagedAppWindow() { window.currentOutputID = dominantID }
        if let surface = compositor?.surface(id: window.surfaceObjectId) {
            surface.updateEnteredOutputs(ids)
        }
    }

    /// Intersection area of two logical rects (0 when disjoint).
    private static func overlapArea(
        x: Double, y: Double, w: Double, h: Double,
        rx: Double, ry: Double, rw: Double, rh: Double
    ) -> Double {
        let ix = max(0, min(x + w, rx + rw) - max(x, rx))
        let iy = max(0, min(y + h, ry + rh) - max(y, ry))
        // A surface sized to an output's whole points overhangs it by under
        // a point; that sliver does not put it on the next output.
        guard ix >= 1, iy >= 1 else { return 0 }
        return ix * iy
    }

    func backgroundBlurRegionUpdated(surfaceID: UInt32, region: RegionSnapshot?) {
        model.traceProtocol(
            "ext-background-effect surface=\(surfaceID) "
                + "rectangles=\(region?.rectangleCount ?? 0)")
        authoring("update background effect", surfaceID: UInt64(surfaceID)) {
            try author.setBackgroundEffect(
                surfaceID: UInt64(surfaceID),
                enabled: region != nil,
                regions: Self.backgroundEffectRegions(from: region))
        }
    }

    func kdeBlurUpdated(
        _ surface: WlSurface,
        region: RegionSnapshot?,
        wholeSurface: Bool
    ) {
        let surfaceID = surface.objectId
        model.traceProtocol(
            "kde-blur surface=\(surfaceID) whole=\(wholeSurface) "
                + "rectangles=\(region?.rectangleCount ?? 0)")
        authoring("update KDE blur", surfaceID: UInt64(surfaceID)) {
            try author.setBackgroundEffect(
                surfaceID: UInt64(surfaceID),
                enabled: true,
                regions: wholeSurface
                    ? BackgroundEffectRegions(
                        rects: [], wholeSurface: true)
                    : Self.backgroundEffectRegions(from: region))
        }
    }

    func kdeBlurCleared(_ surface: WlSurface) {
        let surfaceID = surface.objectId
        model.traceProtocol("kde-blur-clear surface=\(surfaceID)")
        authoring("clear KDE blur", surfaceID: UInt64(surfaceID)) {
            try author.setBackgroundEffect(
                surfaceID: UInt64(surfaceID),
                enabled: false,
                regions: BackgroundEffectRegions())
        }
    }

    private static func backgroundEffectRegions(from region: RegionSnapshot?)
        -> BackgroundEffectRegions
    {
        guard let region else { return BackgroundEffectRegions() }
        let rects = region.rectangles.map { rect in
            BackgroundEffectRect(
                x: Float(rect.x), y: Float(rect.y),
                width: Float(rect.width), height: Float(rect.height))
        }
        return BackgroundEffectRegions(rects: rects, wholeSurface: false)
    }
}
