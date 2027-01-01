internal import CompositorInput
internal import WaylandServer
// InputDispatch — the compositor's central input-routing orchestration,
// incorporating the EventShortcutTap session tap. It is the spine that turns a
// normalized WireEventRecord into focus
// changes, Wayland-seat delivery, and compositor policy, calling the already-Swift
// owners directly: EventServer + SeatFocus (BitmeadowCompositorServer), the router WlSeat (via
// SeatDelivery), the window driver, the hit-test, the keybind seam, and the xkb
// keyboard state.
//
// Single-threaded on the compositor main actor; processes one event end-to-end
// before the next. It keeps a cached copy
// of the accepted stream state (cursor/flags/buttons) so pre-dispatch reads (the
// pointer-constraint clamp) see the last-accepted cursor.
//
// Chrome interaction (titlebar drag/resize/control buttons/traffic lights/window
// menu) and overlay-input arbitration call Swift owners directly or through
// Swift-owned C entries. The only remaining bitmeadow_input_* exports are owned by
// InputHost for seat/libinput bring-up while the reactor
// still drives those lifecycle edges.

import Glibc
internal import CompositorServer
import CompositorServerTypes
internal import CompositorWindowManager
internal import BitmeadowConfig

// Cursor mechanism and accepted shell-action publication run through the
// server-owned `CompositorPolicy` seam. No shell module is loaded here.

/// Left/right evdev pointer button codes the chrome path keys on.
package let btnLeft: UInt32 = 0x110
package let btnRight: UInt32 = 0x111
package let doubleClickIntervalMsec: UInt32 = 400

enum CursorIntent: Equatable {
    case named(String)
    case client
}

func resolveCursorIntent(
    resizeName: String?, clientOwnsCursor: Bool, shellControl: Bool
) -> CursorIntent {
    if let resizeName { return .named(resizeName) }
    if clientOwnsCursor { return .client }
    if shellControl { return .named("pointer") }
    return .named("default")
}

@MainActor
final class InputDispatch {
    /// The result the compositor loop acts on after a dispatched event.
    enum Result {
        case delivered
        case consumed
        case exitRequested
        case switchVT(Int32)
    }

    /// Where an event entered the pipeline; only hid/session run the shortcut tap.
    enum TapLocation {
        case hid
        case session
        case annotatedSession
    }

    let xkb: XkbKeyboard
    /// What each of the seat's devices holds, physical or virtual; only a
    /// key's or button's first press and last release among them reach
    /// clients.
    let inputBoundary = SeatInputBoundary()
    /// The router graph input is delivered through.
    let graph: WaylandRouterRuntime
    var model: RouterModel { graph.model }
    var server: BitmeadowCompositorServer { graph.model.server }
    var windowManager: WindowManager { graph.model.windowManager }
    /// The input devices, attached once the seat opens; VT switches go there.
    private(set) weak var inputHost: InputHost?
    /// The running Xwayland integration, attached once it is brought up; an X
    /// client's cursor is applied through it.
    private(set) weak var xwaylandHost: XwaylandHost?
    package let seatDelivery: SeatDelivery
    package let clientPolicy: InputClientPolicy

    // Cached accepted stream state (mirror of EventServer's, for pre-dispatch reads
    // and the libinput→record normalization snapshot).
    package var cursorX: Double = 0
    package var cursorY: Double = 0
    package var streamFlags: UInt64 = 0
    package var leftButtonDown = false
    package var rightButtonDown = false
    package var otherButtonCount: UInt8 = 0

    // Cursor-focus tracking (the xwayland/default cursor-swap state machine).
    package var pointerFocusWasXwayland = false
    /// What the pointer was over when it was last targeted.
    var pointerHit: HitResult?
    package var cursorFromXwayland = false
    package var cursorOverShellControl = false
    package var inputRouteDiagnosticsRemaining = 24

    package struct TouchGrab {
        var surfaceID: UInt64
        /// Where the finger is on the desktop.
        var x: Double
        var y: Double
        var localOffsetX: Double
        var localOffsetY: Double
    }
    package var touchGrabs: [Int32: TouchGrab] = [:]
    /// The surfaces touched since the last touch frame, which ends what they
    /// heard. One whose last finger lifted is among them.
    var touchedSurfaces: Set<UInt64> = []
    /// The connector the configuration maps touches to, or empty.
    var touchOutput = ""

    // Chrome interaction state.
    /// The finger or pen that holds the armed button or the grab; nil while
    /// the pointer does, or nothing.
    var contact: WindowContact?
    /// A press that holds the titlebar of a maximized or tiled window, and the
    /// frame it pressed. The window leaves its place once the press has moved.
    var layoutHold: (x: Double, y: Double, frame: WindowRect)?
    package var armedChromeButton: (windowID: UInt64, region: ChromeRegion)?
    package var lastTitlebarPress: (windowID: UInt64, timeMsec: UInt32)?
    package var chromeButtonVisual:
        (windowID: UInt64, rootSurface: UInt64, hovered: UInt32, pressed: UInt32)?

    /// Key repeat, as the configuration sets it.
    private var keyboardRepeat = (rate: Int32(25), delay: Int32(600))

    /// Hand the compiled keymap and key repeat to the router seat, which
    /// relays `wl_keyboard.keymap` and `repeat_info` to clients. Re-callable
    /// at router activation, the first moment a client could bind a keyboard.
    func publishKeymap() {
        guard let descriptor = xkb.duplicateKeymapDescriptor() else { return }
        let seat = graph.seat
        seat.updateKeymap(descriptor: consume descriptor, size: xkb.keymapSize)
        seat.updateRepeatInfo(rate: keyboardRepeat.rate, delay: keyboardRepeat.delay)
    }

    /// Adopt `keyboard`'s key repeat, rebroadcast to bound keyboards.
    func updateKeyboardRepeat(_ keyboard: KeyboardConfig) {
        keyboardRepeat = (
            Int32(clamping: keyboard.repeatRate), Int32(clamping: keyboard.repeatDelay)
        )
        graph.seat.updateRepeatInfo(rate: keyboardRepeat.rate, delay: keyboardRepeat.delay)
    }

    /// Run one input device's event, applying an exit or VT switch it
    /// returns. Returns false when the session is exiting.
    func dispatchHID(_ record: WireEventRecord) -> Bool {
        switch dispatch(record, location: .hid) {
        case .exitRequested:
            server.sessionControl?.endSession()
            return false
        case .switchVT(let vt):
            server.sessionControl?.switchSession(to: vt)
        default:
            break
        }
        return true
    }

    private var mapStorage: WaylandCharge?

    /// Install a virtual keyboard's keymap and publish it.
    func installVirtualKeymap(_ map: PreparedKeymap, storage: WaylandCharge) -> Bool {
        guard xkb.installKeymap(map) else { return false }
        mapStorage = storage
        publishKeymap()
        return true
    }

    init(xkb: XkbKeyboard, graph: WaylandRouterRuntime) {
        self.xkb = xkb
        self.graph = graph
        let seatDelivery = SeatDelivery(compositor: graph.compositor, seat: graph.seat)
        self.seatDelivery = seatDelivery
        self.clientPolicy = InputClientPolicy(seatDelivery: seatDelivery) {
            [driver = graph.windowDriver, policy = graph.model.windowManager] surface in
            let id = driver.windowId(forSurfaceId: surface)
            return id == 0 || policy.nativeCommandPolicy(windowID: id)
        }
        graph.seat.popupGrabChanged = { [weak self] in self?.retargetPointer() }
        graph.seat.keyboardFocusChanged = { [weak self] in self?.updatePointerConstraint() }
        graph.pointerConstraints.changed = { [weak self] in self?.updatePointerConstraint() }
    }

    func attach(inputHost: InputHost?) { self.inputHost = inputHost }

    func attach(xwayland: XwaylandHost?) { xwaylandHost = xwayland }

    // MARK: - entry

    /// Dispatch one event. `location` selects whether the shortcut tap runs.
    func dispatch(_ record: WireEventRecord, location: TapLocation = .hid) -> Result {
        var submitted = record
        InputLatencyMetrics.beginHidEvent()
        graph.idle.noteUserInput(
            atMs: Self.monotonicNowNs() / 1_000_000)

        if isKey(submitted.kind) { updateKeyboardStateForEvent(&submitted) }
        applyPointerConstraints(&submitted)

        if location == .hid || location == .session {
            switch runShortcutTap(&submitted) {
            case .pass: break
            case .suppress: return .consumed
            case .replace(let replacement): submitted = replacement
            case .dispatch(let result): return result
            }
        }

        let decision = server.events.dispatch(submitted, bounds: pointerBounds())
        cacheState(decision.state)
        if decision.change.cursorMoved {
            model.pointerCursorSurface.followPointer(in: graph.compositor)
            server.updateCursor()
        }

        switch decision.action {
        case .route: return route(decision.event)
        case .delivered: return .delivered
        case .consumed: return .consumed
        case .exitRequested: return .exitRequested
        case .switchVt: return .switchVT(decision.dispatchValue)
        @unknown default: return .consumed
        }
    }

    /// Admit a normalized physical gesture to the central input stream. Policy
    /// owns or forwards the complete sequence before pointer-gestures delivery,
    /// so libinput is never decoded twice and ownership cannot change midway.
    func dispatch(_ gesture: NormalizedGestureEvent) {
        graph.idle.noteUserInput(
            atMs: gesture.timestampNs / 1_000_000)
        guard let policy = server.policy else {
            seatDelivery.pointerGesture(gesture)
            return
        }
        switch policy.dispatchGesture(gesture, target: gesturePolicyTarget()) {
        case .client:
            seatDelivery.pointerGesture(gesture)
        case .compositor(let redrawOutputID):
            if let redrawOutputID {
                RenderBridge.requestFrame(
                    server: server,
                    outputId: redrawOutputID)
            }
        }
    }

    private func gesturePolicyTarget() -> GesturePolicyTarget? {
        let focusedSurface = pointerFocusID()
        let surfaceID =
            focusedSurface == 0
            ? nil
            : WlSurfaceID(UInt32(truncatingIfNeeded: focusedSurface))
        var outputID =
            focusedSurface == 0
            ? 0
            : windowDriver?.windowOutput(
                forSurfaceId: UInt32(truncatingIfNeeded: focusedSurface)) ?? 0
        if outputID == 0 {
            outputID = server.displayOutputForPoint(x: cursorX, y: cursorY)
        }
        if outputID == 0 {
            outputID =
                server.layout.primaryDisplayID()
                ?? server.layout.displays.first?.id ?? 0
        }
        guard outputID != 0 else { return nil }
        return GesturePolicyTarget(surfaceID: surfaceID, outputID: outputID)
    }

    package func route(_ event: WireEventRecord) -> Result {
        switch event.kind {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            processCursorMotion(event)
            return .delivered
        case .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseUp, .rightMouseUp, .otherMouseUp:
            handleMouseButton(event)
            return .delivered
        case .scrollWheel:
            handleScroll(event)
            return .delivered
        case .keyDown, .keyUp:
            return handleKey(event)
        case .touchDown, .touchUp, .touchMotion, .touchCancel, .touchFrame:
            handleTouch(event)
            return .delivered
        default:
            return .delivered
        }
    }

}
