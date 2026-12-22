package import CompositorServerTypes
package import Layers
package import RenderModel

/// A change to the observable desktop model — the typed stream the external-shell
/// management protocols (and any other consumer) project. Identity is by id;
/// `windowChanged` is coarse (some projected-relevant property changed) and the
/// observer re-reads the current `Window`, which is idempotent on the wire.
/// Observers must tolerate a change for an id they do not know.
package enum DesktopChange: Sendable, Equatable {
    case windowAdded(WindowID)
    case windowRemoved(WindowID)
    case windowChanged(WindowID)
    case focusChanged(WindowID?)
    case spaceAdded(SpaceID)
    case spaceRemoved(SpaceID)
    case spaceChanged(SpaceID)
    case spaceActivated(output: DisplayID, space: SpaceID)
    case windowSpaceChanged(window: WindowID, space: SpaceID?)
}

package enum OutputAvailability: Sendable, Equatable {
    case available
    case suspendedNoOutputs
}

@MainActor
package protocol DesktopModelObserver: AnyObject {
    /// One coalesced batch per per-iteration drain. On registration the observer
    /// is replayed the current model state as synthetic `*Added`/`focusChanged`
    /// changes through this same method, so it has a single apply path.
    func desktopModelDidChange(_ changes: [DesktopChange])
}

@MainActor
package final class Connection {
    package let id: UInt64
    package var contextID: Layers.ContextID?

    package init(id: UInt64, contextID: Layers.ContextID? = nil) {
        self.id = id
        self.contextID = contextID
    }
}

@MainActor
package final class EventServer {
    private struct PointerBounds {
        var minX: Double
        var minY: Double
        var maxX: Double
        var maxY: Double

        init(wireValue c: WirePointerBounds) {
            minX = c.minX
            minY = c.minY
            maxX = c.maxX
            maxY = c.maxY
        }

        func clamped(x: Double, y: Double) -> (Double, Double) {
            (max(minX, min(x, maxX)), max(minY, min(y, maxY)))
        }
    }

    private struct StreamState {
        var cursorX: Double = 0
        var cursorY: Double = 0
        var flags: UInt64 = 0
        var leftButtonDown: Bool = false
        var rightButtonDown: Bool = false
        var otherButtonCount: UInt8 = 0

        var snapshot: WireEventStateSnapshot {
            var s = WireEventStateSnapshot()
            s.cursorX = cursorX
            s.cursorY = cursorY
            s.flags = flags
            s.leftButtonDown = leftButtonDown
            s.rightButtonDown = rightButtonDown
            s.otherButtonCount = otherButtonCount
            s.reserved0 = 0
            return s
        }

        mutating func resetInput() {
            flags = 0
            leftButtonDown = false
            rightButtonDown = false
            otherButtonCount = 0
        }

        mutating func apply(_ event: inout WireEventRecord, bounds: PointerBounds)
            -> WireEventStateChange
        {
            var change = WireEventStateChange()
            switch event.kind {
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                let oldX = cursorX
                let oldY = cursorY
                let clamped = bounds.clamped(x: event.x, y: event.y)
                event.x = clamped.0
                event.y = clamped.1
                cursorX = clamped.0
                cursorY = clamped.1
                change.cursorMoved = (oldX != cursorX || oldY != cursorY)
            case .leftMouseDown, .rightMouseDown, .otherMouseDown,
                .leftMouseUp, .rightMouseUp, .otherMouseUp:
                applyButton(
                    button: UInt32(truncatingIfNeeded: event.data0), down: isButtonDown(event.kind))
                event.x = cursorX
                event.y = cursorY
                change.buttonChanged = true
            case .flagsChanged, .keyDown, .keyUp:
                flags = event.flags
                change.flagsChanged = true
            default:
                break
            }
            return change
        }

        private mutating func applyButton(button: UInt32, down: Bool) {
            switch button {
            case 272:
                leftButtonDown = down
            case 273:
                rightButtonDown = down
            default:
                if down {
                    if otherButtonCount < UInt8.max { otherButtonCount += 1 }
                } else if otherButtonCount > 0 {
                    otherButtonCount -= 1
                }
            }
        }

        private func isButtonDown(_ kind: WireEventKind) -> Bool {
            kind == .leftMouseDown || kind == .rightMouseDown || kind == .otherMouseDown
        }
    }

    private var state = StreamState()

    package init() {}

    package func dispatch(_ event: WireEventRecord, bounds: WirePointerBounds)
        -> WireEventDispatchDecision
    {
        var accepted = event
        let pointerBounds = PointerBounds(wireValue: bounds)

        let change = state.apply(&accepted, bounds: pointerBounds)

        var decision = WireEventDispatchDecision()
        decision.action = .route
        decision.dispatchValue = 0
        decision.event = accepted
        decision.state = state.snapshot
        decision.change = change
        return decision
    }

    package func resetInputState() {
        state.resetInput()
    }

    package func setFlags(_ flags: UInt64) {
        state.flags = flags
    }

    package func setCursor(x: Double, y: Double) {
        state.cursorX = x
        state.cursorY = y
    }

    /// The accepted cursor position (the hardware cursor-plane path reads this).
    package var cursorX: Double { state.cursorX }
    package var cursorY: Double { state.cursorY }

    package func reset() {
        state = StreamState()
    }
}

@MainActor
package final class CursorServer {
    package var imageHandle: UInt64 = 0
    package var hotSpotX: Int32 = 0
    package var hotSpotY: Int32 = 0
    package var width: UInt32 = 0
    package var height: UInt32 = 0

    /// The current cursor's ARGB8888 pixels (tightly packed, `width * height * 4`
    /// bytes, row stride `width * 4`), retained so the hardware cursor-plane path can
    /// upload them. Empty until a cursor image is applied.
    package private(set) var pixels: [UInt8] = []
    /// Bumps on every image change. The cursor-plane feed re-uploads the KMS cursor BO
    /// only when this changes, so per-frame position updates cost no re-upload.
    package private(set) var generation: UInt64 = 0

    /// The theme name of the current cursor, or nil when it is a client-provided image
    /// (`wl_pointer.set_cursor`) or hidden. The theme path (`cursorApplyNamed`) dedupes
    /// against this to skip redundant reloads; a client image clears it so a following
    /// theme apply is not skipped.
    package private(set) var themeName: String?

    package init() {}

    /// Replace the current cursor with a client-provided image (`set_cursor`), retaining
    /// its pixels + hotspot and clearing the theme-name marker. `pixels` is
    /// tightly-packed ARGB8888 (`width * height * 4`).
    package func setImage(
        pixels: [UInt8], width: UInt32, height: UInt32, hotSpotX: Int32, hotSpotY: Int32
    ) {
        self.pixels = pixels
        self.width = width
        self.height = height
        self.hotSpotX = hotSpotX
        self.hotSpotY = hotSpotY
        self.imageHandle = 0
        self.themeName = nil
        generation &+= 1
    }

    /// Apply a named theme cursor's image, tagging it with `name` so a repeat apply of
    /// the same name is a no-op for the caller to skip.
    package func applyTheme(
        name: String, pixels: [UInt8], width: UInt32, height: UInt32, hotSpotX: Int32,
        hotSpotY: Int32
    ) {
        setImage(
            pixels: pixels, width: width, height: height, hotSpotX: hotSpotX, hotSpotY: hotSpotY)
        self.themeName = name
    }

    /// Hide the cursor (client passed a nil surface to `set_cursor`): an empty image the
    /// cursor plane renders as fully transparent.
    package func hide() {
        setImage(pixels: [], width: 0, height: 0, hotSpotX: 0, hotSpotY: 0)
    }

    package func reset() {
        imageHandle = 0
        hotSpotX = 0
        hotSpotY = 0
        width = 0
        height = 0
        pixels = []
        themeName = nil
        generation &+= 1
    }
}

@MainActor
package final class SeatFocus {
    package private(set) var pointerSurfaceID: UInt64 = 0
    package private(set) var keyboardSurfaceID: UInt64 = 0
    package private(set) var buttonCount: UInt32 = 0
    package private(set) var lastPointerButtonSerial: UInt32 = 0
    package private(set) var lastPointerButtonSurfaceID: UInt64 = 0

    package init() {}

    package func setPointerFocus(surfaceID: UInt64) {
        pointerSurfaceID = surfaceID
    }

    package func clearPointerFocus() {
        pointerSurfaceID = 0
    }

    package func setKeyboardFocus(surfaceID: UInt64) {
        keyboardSurfaceID = surfaceID
    }

    package func clearKeyboardFocus() {
        keyboardSurfaceID = 0
    }

    package func recordPointerButton(state: UInt32, serial: UInt32, focusedSurfaceID: UInt64) {
        if state == 1 {
            buttonCount &+= 1
        } else if buttonCount > 0 {
            buttonCount -= 1
        }
        if state == 1 && serial != 0 {
            lastPointerButtonSerial = serial
            lastPointerButtonSurfaceID = focusedSurfaceID
        }
    }

    package func resetPointerButtons() {
        buttonCount = 0
        lastPointerButtonSerial = 0
        lastPointerButtonSurfaceID = 0
    }

    package func invalidateSurface(id: UInt64) {
        if pointerSurfaceID == id { pointerSurfaceID = 0 }
        if keyboardSurfaceID == id { keyboardSurfaceID = 0 }
        if lastPointerButtonSurfaceID == id { resetPointerButtons() }
    }

    package var snapshot: WireSeatFocusSnapshot {
        var snapshot = WireSeatFocusSnapshot()
        snapshot.pointerSurfaceId = pointerSurfaceID
        snapshot.keyboardSurfaceId = keyboardSurfaceID
        snapshot.buttonCount = buttonCount
        snapshot.lastPointerButtonSerial = lastPointerButtonSerial
        snapshot.lastPointerButtonSurfaceId = lastPointerButtonSurfaceID
        return snapshot
    }

    package func reset() {
        pointerSurfaceID = 0
        keyboardSurfaceID = 0
        resetPointerButtons()
    }
}

@MainActor
package final class DisplayServer {
    package let layout: DesktopLayout

    package init(layout: DesktopLayout) {
        self.layout = layout
    }
}

package struct LayerGeometry: Sendable, Equatable {
    package var layerID: UInt64
    package var rect: RenderRect
}

@MainActor
package final class Composition {
    package private(set) var rootLayerID: UInt64 = 0
    package private(set) var shellOverlayHostLayerID: UInt64 = 0
    private var nextLayerID: UInt64 = 1

    package init() {}

    package func allocLayerID() -> UInt64 {
        let id = nextLayerID
        nextLayerID &+= 1
        if nextLayerID == 0 { nextLayerID = 1 }
        return id
    }

    package func ensureRoots() {
        if rootLayerID == 0 { rootLayerID = allocLayerID() }
        if shellOverlayHostLayerID == 0 { shellOverlayHostLayerID = allocLayerID() }
    }

    package func reset() {
        rootLayerID = 0
        shellOverlayHostLayerID = 0
        nextLayerID = 1
    }
}

/// The compositor-owned result of a keybind dispatch, decoupled from the shell's
/// wire `KeybindDecision` so the seam protocol carries no `.shell`/overlay-ABI
/// types into the `.server` layer. `kind`: pass/consume/deferred; `action`/`value`
/// follow the shell keybind-action table (the compositor executes compositor-owned
/// actions, the shell executes its own through the seam's other methods).
package struct KeybindOutcome: Sendable {
    package enum Kind: UInt8, Sendable {
        case pass = 0
        case consume = 1
        case deferred = 2
    }
    package var kind: Kind
    package var action: UInt8
    package var configurationIndex: UInt32
    package var value: UInt32
    package init(
        kind: Kind,
        action: UInt8,
        configurationIndex: UInt32 = .max,
        value: UInt32
    ) {
        self.kind = kind
        self.action = action
        self.configurationIndex = configurationIndex
        self.value = value
    }
}

package struct GesturePolicyTarget: Sendable, Equatable {
    package let surfaceID: WlSurfaceID?
    package let outputID: DisplayID

    package init(surfaceID: WlSurfaceID?, outputID: DisplayID) {
        self.surfaceID = surfaceID
        self.outputID = outputID
    }
}

package enum GesturePolicyOutcome: Sendable, Equatable {
    case client
    case compositor(redrawOutputID: DisplayID?)
}

/// The authoritative server-policy seam used by physical input dispatch.
///
/// It owns chord matching and cursor image mechanism. Shell-owned effects leave
/// the process through `acceptedShellAction`; no shell implementation module is
/// loaded into the compositor.
@MainActor
package protocol CompositorPolicy: AnyObject {
    func dispatchKeybind(keycode: UInt32, modifiers: UInt64, pressed: Bool) -> KeybindOutcome
    func dispatchGesture(
        _ event: NormalizedGestureEvent,
        target: GesturePolicyTarget?
    ) -> GesturePolicyOutcome
    func cancelActiveGesture()
    func gestureOutputWillRemove(_ outputID: DisplayID)
    func cursorApplyDefault()
    func cursorApplyNamed(_ name: String)
    func acceptedShellAction(
        action: UInt8,
        configurationIndex: UInt32,
        value: UInt32)
    func showWindowMenu(
        windowID: UInt64,
        x: Double,
        y: Double,
        capabilities: UInt32)
}

/// The compositor session-control seam: the input host (`.nucleus_compositor_substrate`)
/// reaches the composition root's session lifecycle (`.nucleus_compositor_runtime`) — VT
/// switch resume/pause and process-exit — without importing it (the area DAG
/// forbids substrate → runtime). The runtime conforms + installs the instance.
@MainActor
package protocol CompositorSessionControl: AnyObject {
    func sessionResume() -> Bool
    /// Begin VT deactivation. The composition root acknowledges it to libseat
    /// in a later turn, once the display retired its DRM state.
    func sessionPause()
    func requestExit()
}

/// Input-side hooks the display model needs during output lifetime changes. The
/// implementation lives with the Swift input dispatcher; the server only knows
/// the policy-level fact that an output is leaving.
@MainActor
package protocol CompositorInputControl: AnyObject {
    func displayWillRemove(hasFallbackDisplay: Bool)
    /// Run a window-menu verb (close/minimize/maximize/fullscreen/move/resize) the
    /// overlay reported back to the shell, against the router window model. The shell
    /// (`.shell`) reaches the input dispatch (`.nucleus_compositor_substrate`) through this seam
    /// since the build stage forbids the reverse import.
    func windowMenuSelected(windowID: UInt64, verb: Int32)

    /// The evdev keycodes currently held down, so the seat can report correct key
    /// state in wl_keyboard.enter when a surface gains focus mid-press.
    func currentPressedEvdevKeys() -> [UInt32]
}

@MainActor
package final class NucleusCompositorServer {
    package weak var policy: (any CompositorPolicy)?
    package weak var inputControl: (any CompositorInputControl)?
    /// The composition root's session lifecycle, injected at bring-up (the input
    /// host's VT enable/disable + exit reach it through here).
    package weak var sessionControl: (any CompositorSessionControl)?
    /// The render service installed after successful GPU bring-up. The server
    /// retains it, and it holds no reference back, so every buffer release
    /// reaches a live renderer while the server lives.
    package var renderService: (any CompositorRenderService)?
    /// The names of the snapshots the scene's layers show, which the render
    /// service fills in.
    package let snapshots: SnapshotService
    /// What each render device can do, by its renderer's place, installed
    /// with the render service: one per GPU that renders for a display. Places
    /// follow the order GPUs joined in and are never reused. The primary GPU's
    /// is the first, and it stays for the session; any other GPU's comes and
    /// goes with its displays.
    package var renderDevices: [Int: RenderDeviceFacts] = [:]

    /// What the primary GPU's render device can do; nil without a renderer.
    package var primaryRenderDevice: RenderDeviceFacts? {
        renderDevices.min { $0.key < $1.key }?.value
    }
    /// Client synchronization on the render node, installed with the render
    /// service and independent of it.
    package var clientSynchronization: (any ClientSynchronization)?
    /// Publishes the scene for the render requests no frame carries.
    package weak var scenePublisher: (any CurrentScenePublisher)?
    /// The backend's display planes, once its outputs can come up.
    package weak var displayPlanes: (any DisplayPlanes)?
    /// The color temperature night light shifts every output's white to, in
    /// kelvin, which every frame carries; nil when night light is off.
    package private(set) var nightLightKelvin: Double?
    package private(set) var outputAvailability: OutputAvailability =
        .suspendedNoOutputs

    package let layout = DesktopLayout()
    package let windows = WindowList()
    package let spaces = Spaces()
    package let composition = Composition()
    package let events = EventServer()
    package let cursor = CursorServer()
    package let seatFocus = SeatFocus()
    package let dataExchange = DataExchangeService()
    package lazy var displayServer = DisplayServer(layout: layout)

    private var nextWindowID: WindowID = 1
    private var lastClientSurfaceID: UInt32 = 0

    /// A name for the content of a surface that shows none yet. The renderer
    /// knows it from the first import that carries it, until
    /// `releaseClientSurface`.
    package func makeClientSurfaceID() -> UInt32 {
        lastClientSurfaceID &+= 1
        if lastClientSurfaceID == 0 { lastClientSurfaceID = 1 }
        return lastClientSurfaceID
    }

    private var lastRenderRequestID: UInt64 = 0

    /// A name for one copy or read asked of the render service, never used
    /// again.
    package func makeRenderRequestID() -> UInt64 {
        lastRenderRequestID += 1
        return lastRenderRequestID
    }

    /// The render device that draws `outputID`, or the primary GPU's when
    /// `outputID` is nil or no renderer draws it; nil without a renderer.
    package func renderDevice(drawing outputID: UInt64?) -> RenderDeviceFacts? {
        if let outputID, let place = renderService?.renderDevice(drawing: outputID),
            let device = renderDevices[place]
        {
            return device
        }
        return primaryRenderDevice
    }

    private var lastCursorCommit: UInt64 = 0

    /// A name for the next commit of a cursor plane alone.
    func makeCursorCommitID() -> CursorCommitID {
        lastCursorCommit += 1
        return CursorCommitID(serial: lastCursorCommit)
    }

    /// Shift every output's white to `kelvin` from its next frame, which this
    /// asks for; nil turns night light off.
    package func setNightLight(kelvin: Double?) {
        guard nightLightKelvin != kelvin else { return }
        nightLightKelvin = kelvin
        for display in layout.displays { display.requestRedraw(.outputChange) }
    }

    // MARK: Observation

    private struct WeakObserver { weak var value: (any DesktopModelObserver)? }
    private var observers: [WeakObserver] = []
    private var pendingChanges: [DesktopChange] = []

    /// - Parameter snapshots: The snapshots of the store the server's scenes
    ///   commit to. A server without a renderer keeps its own.
    package init(snapshots: SnapshotService = SnapshotService()) {
        self.snapshots = snapshots
        windows.onChange = { [weak self] change in self?.recordChange(change) }
        spaces.onChange = { [weak self] change in
            guard let self else { return }
            // A workspace state change (assignment / active-space switch) can hide or
            // reveal windows, so refresh the per-window spaceHidden mirror the scene +
            // input read before recording the change for observers.
            refreshSpaceHiddenMirror()
            recordChange(change)
            switch change {
            case .spaceActivated(let outputID, _):
                onShownWorkspaceChange?(outputID)
            case .windowSpaceChanged(let windowID, _)
            where windows.focusedWindow?.id == windowID && spaces.isSpaceHidden(window: windowID):
                if let space = spaces.space(ofWindow: windowID) {
                    onShownWorkspaceChange?(space.outputID)
                }
            default: break
            }
        }
    }

    /// Called with an output that shows another workspace, or whose focused
    /// window went to one it does not show, once the windows know whether
    /// they show. The keyboard and the pointer follow.
    package var onShownWorkspaceChange: ((DisplayID) -> Void)?

    @discardableResult
    package func transitionOutputAvailability(
        to availability: OutputAvailability
    ) -> Bool {
        guard outputAvailability != availability else { return false }
        outputAvailability = availability
        return true
    }

    /// Keep a window's workspace in step with the window. A mapped application
    /// window is on a workspace of its output, and no other window is on any:
    /// shell panels belong to the output itself. A window that maps or arrives
    /// from another output joins the workspace that shows there. One that
    /// covers no output for now keeps its own.
    private func updateWorkspace(of window: Window) {
        guard window.mapped, window.isManagedAppWindow() else {
            spaces.unassign(window: window.id)
            return
        }
        guard let outputID = window.currentOutputID else { return }
        spaces.assignToActiveSpace(window: window.id, outputID: outputID)
    }

    /// Mirror the authoritative `Spaces.isSpaceHidden` onto each window's cached
    /// `spaceHidden` (read by `visibleInScene`/`eligibleForInput`). Without this the
    /// field stays permanently false and windows are never hidden by workspace.
    private func refreshSpaceHiddenMirror() {
        for window in windows.windows {
            window.spaceHidden = spaces.isSpaceHidden(window: window.id)
        }
    }

    /// Record a model change for the next per-iteration drain. No-op when nothing
    /// observes — a freshly registered observer is replayed the full snapshot, so
    /// changes from before its registration are irrelevant to it.
    package func recordChange(_ change: DesktopChange) {
        guard !observers.isEmpty else { return }
        pendingChanges.append(change)
    }

    package func addObserver(_ observer: any DesktopModelObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
        observers.append(WeakObserver(value: observer))
        observer.desktopModelDidChange(snapshotChanges())
    }

    package func removeObserver(_ observer: any DesktopModelObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
    }

    /// Dispatch the coalesced pending changes to every observer. Called once per
    /// event-loop iteration, after dispatch settles and before the client flush.
    package func drainChanges() {
        observers.removeAll { $0.value == nil }
        guard !pendingChanges.isEmpty else { return }
        let batch = Self.coalesce(pendingChanges)
        pendingChanges.removeAll(keepingCapacity: true)
        for observer in observers { observer.value?.desktopModelDidChange(batch) }
    }

    /// The current model state as synthetic `*Added`/`focusChanged` changes, so a
    /// newly registered observer reconciles through the same apply path the live
    /// stream uses.
    private func snapshotChanges() -> [DesktopChange] {
        var changes: [DesktopChange] = []
        for space in spaces.spaces { changes.append(.spaceAdded(space.id)) }
        for window in windows.windows { changes.append(.windowAdded(window.id)) }
        if let focused = windows.focusedWindow { changes.append(.focusChanged(focused.id)) }
        return changes
    }

    /// Collapse repeated `windowChanged(id)` within a batch to one — the common
    /// title+app-id+state burst in a single iteration — leaving lifecycle/focus
    /// events in order. Observers tolerate a change for an unknown id, so add/remove
    /// races within a batch need no further collapsing.
    private static func coalesce(_ changes: [DesktopChange]) -> [DesktopChange] {
        var seenChanged: Set<WindowID> = []
        var result: [DesktopChange] = []
        result.reserveCapacity(changes.count)
        for change in changes {
            if case .windowChanged(let id) = change, !seenChanged.insert(id).inserted {
                continue
            }
            result.append(change)
        }
        return result
    }

    @discardableResult
    package func createWindow(source: WindowSource, id requestedID: WindowID = 0) -> Window {
        let id = requestedID == 0 ? nextWindowID : requestedID
        nextWindowID = max(nextWindowID, id + 1)
        if let existing = windows.window(id: id) { return existing }
        let window = Window(id: id, source: source)
        window.changeRecorder = { [weak self] change in self?.recordChange(change) }
        window.onPlacementChange = { [weak self] window in self?.updateWorkspace(of: window) }
        // Windows start borderless; server chrome is applied only once a client
        // negotiates it through xdg-decoration (DecorationPolicy forces server-side
        // for any client that binds the protocol). A client that never binds it
        // (e.g. a GTK app that always draws its own client-side titlebar) is left
        // undecorated so the compositor does not double-decorate it. xwayland and
        // layer-shell surfaces likewise stay borderless.
        windows.add(window)
        return window
    }

    @discardableResult
    package func destroyWindow(id: WindowID) -> Bool {
        guard let window = windows.remove(id: id) else { return false }
        window.changeRecorder = nil
        window.onPlacementChange = nil
        spaces.unassign(window: id)
        return true
    }

    package func window(id: WindowID) -> Window? {
        windows.window(id: id)
    }

    package func reset() {
        for window in windows.windows {
            window.changeRecorder = nil
            window.onPlacementChange = nil
        }
        windows.reset()
        nextWindowID = 1
        while let display = layout.displays.first {
            _ = layout.removeDisplay(id: display.id)
        }
        spaces.reset()
        events.reset()
        cursor.reset()
        seatFocus.reset()
        composition.reset()
        outputAvailability = .suspendedNoOutputs
        pendingChanges.removeAll(keepingCapacity: true)
        observers.removeAll()
    }
}

// MARK: - Fullscreen occlusion (the authoritative predicate the renderer, input
// dispatch, and scanout planning query).

extension NucleusCompositorServer {
    /// The front-most managed, fullscreen, visible window whose policy output is
    /// `output`, or nil.
    package func fullscreenOwner(onOutput output: DisplayID) -> Window? {
        for window in windows.windowsFrontToBack {
            guard window.isManagedAppWindow(), window.activeFullscreen,
                window.visibleInScene(),
                spaces.policyOutputID(for: window, layout: layout) == output
            else { continue }
            return window
        }
        return nil
    }

    /// Whether `window` is fully occluded by its output's fullscreen owner: the
    /// cross-level rule decides, with same-level cases tie-broken by back-to-front
    /// z-order (a window behind the owner is occluded).
    package func isOccludedByFullscreen(_ window: Window) -> Bool {
        guard
            let output = spaces.policyOutputID(
                for: window,
                layout: layout)
        else { return false }
        return isOccludedByFullscreen(window, owner: fullscreenOwner(onOutput: output))
    }

    /// The occlusion decision against an already-resolved output fullscreen `owner`
    /// (nil = none). Lets a caller that tests many windows resolve owners once (see
    /// `fullscreenOccludedWindowIDs`) instead of rescanning per window.
    package func isOccludedByFullscreen(_ window: Window, owner: Window?) -> Bool {
        guard let owner else { return false }
        if let decided = window.occludedByFullscreen(at: owner) { return decided }
        guard let windowIndex = windows.backToFrontIndex(of: window.id),
            let ownerIndex = windows.backToFrontIndex(of: owner.id)
        else { return false }
        return windowIndex < ownerIndex
    }

    /// One pass over the model: the ids of all windows fully occluded by their
    /// output's fullscreen owner. O(n) for a caller (hit-test, render) that would
    /// otherwise call `isOccludedByFullscreen` — each an O(n) owner rescan — per
    /// window. Empty when no output has a fullscreen owner.
    package func fullscreenOccludedWindowIDs() -> Set<WindowID> {
        fullscreenOcclusion().reduce(into: []) { $0.formUnion($1.occluded) }
    }

    /// Each output's fullscreen owner, the output, and the windows the owner
    /// fully occludes there. One pass over the model; empty when no output has
    /// a fullscreen owner.
    package func fullscreenOcclusion() -> [(
        owner: Window, output: DisplayID, occluded: Set<WindowID>
    )] {
        // Front-most fullscreen owner per output, in one front-to-back pass (the
        // first qualifying window for an output is its front-most = its owner).
        var owners: [DisplayID: Window] = [:]
        for window in windows.windowsFrontToBack {
            guard window.isManagedAppWindow(), window.activeFullscreen,
                window.visibleInScene()
            else { continue }
            guard
                let output = spaces.policyOutputID(
                    for: window,
                    layout: layout)
            else { continue }
            if owners[output] == nil { owners[output] = window }
        }
        guard !owners.isEmpty else { return [] }
        var occluded: [DisplayID: Set<WindowID>] = [:]
        for window in windows.windows {
            guard
                let output = spaces.policyOutputID(
                    for: window,
                    layout: layout),
                isOccludedByFullscreen(window, owner: owners[output])
            else { continue }
            occluded[output, default: []].insert(window.id)
        }
        return owners.sorted { $0.key < $1.key }.map {
            (owner: $0.value, output: $0.key, occluded: occluded[$0.key] ?? [])
        }
    }
}
