// wl_seat on the router — the seat mints each client's wl_pointer / wl_keyboard /
// wl_touch device resources and owns the encoding of every pointer/keyboard/touch
// event. The focus + grab mechanism (hit-testing, implicit grab, button tracking)
// stays out of here and drives the seat through the send methods below. Because the
// device resources live only here, there is no separate device list or bridge.
//
// keyboard_shortcuts_inhibit lives here too: an inhibitor is scoped to a
// (client, surface) and goes active/inactive exactly as that surface gains/loses
// keyboard focus — which the seat already drives through keyboardEnter/Leave.
//
// Typed senders encode version-gated events and transfer the keymap descriptor.

internal import CompositorServer
import CompositorServerTypes
import LinuxPrimitives
import WaylandProtocolTypes
@unsafe import WaylandServer
import WaylandServerDispatch

/// Owner bound to each wl_seat resource (Rule 9). Routes get_pointer / get_keyboard
/// / get_touch back to the shared WlSeat.
@MainActor
@safe final class SeatBinding {
    // Weak: an `isolated deinit` released off the main actor runs later, as a
    // queued job, possibly after the object it reports to has been freed. Every
    // reference a deinit reads must survive that.
    weak var seat: WlSeat?
    private let resource: WaylandResourceHandle<WlSeatServer>
    init(
        resource: WaylandResourceHandle<WlSeatServer>,
        seat: WlSeat
    ) {
        self.resource = resource
        self.seat = seat
    }
    isolated deinit {
        seat?.unregisterSeatResource(resource)
    }
}

@MainActor
@safe final class WlSeat {
    let inputState: any SeatInputState

    private let display: WaylandDisplay

    /// wl_seat capability bits: pointer=1, keyboard=2, touch=4. History is
    /// retained because get_* is valid while a capability is absent only when
    /// that seat advertised it previously.
    private(set) var capabilities: UInt32 = 0
    private var capabilityHistory: UInt32 = 0
    private var seatResources: [WaylandResourceHandle<WlSeatServer>] = []

    /// xkb keymap memfd shared with clients via wl_keyboard.keymap (format xkb_v1).
    /// Owned by the input subsystem; the seat only borrows the fd to send it. Set by
    /// the owner before clients bind (a fixture provides a synthetic one).
    private var keymapDescriptor: LinuxOwnedFileDescriptor?
    private(set) var keymapSize: UInt32 = 0
    /// Key repeat, in repeats per second and milliseconds before the first
    /// repeat. Sent to each wl_keyboard on bind and rebroadcast on reload.
    fileprivate var repeatRate: Int32 = 25
    fileprivate var repeatDelay: Int32 = 600

    // Every live device resource eligible in the current capability epoch, keyed
    // by wl_client. On capability removal the maps are cleared: v5+ objects made
    // before a later re-add must remain inert, while clients mint fresh objects.
    private var pointers: [WaylandClientID: [WaylandResourceHandle<WlPointerServer>]] = [:]
    private var keyboards: [WaylandClientID: [WaylandResourceHandle<WlKeyboardServer>]] = [:]
    private var touches: [WaylandClientID: [WaylandResourceHandle<WlTouchServer>]] = [:]
    private let serials = SeatSerialLedger()

    // The seat owns relative-pointer emission and pointer-constraint application:
    // every absolute motion also emits zwp_relative_pointer_v1.relative_motion for
    // the focused client, and a locked constraint suppresses the absolute motion
    // (relative still flows). The managers are retained by the router's global set;
    // the seat holds them to reach the delivery semantics. The input dispatch
    // decides which constraint is active.
    var relativePointer: RelativePointerManager?
    var pointerConstraints: PointerConstraintsManager?
    weak var pointerGestures: PointerGestureManager?
    weak var dataDeviceManager: WlDataDeviceManager?
    weak var textInputSeat: TextInputSeat?
    private weak var pointerFocusSurface: WlSurface?
    /// Where the pointer is on `pointerFocusSurface`.
    private var pointerPlace = (x: 0.0, y: 0.0)
    /// The surface keyboard focus was given to.
    private weak var keySurface: WlSurface?
    /// The surface the keyboard entered: a menu that grabbed it, else
    /// `keySurface`.
    private(set) weak var keyboardFocusSurface: WlSurface?
    /// The keyboard entered another surface, or left one for none.
    var keyboardFocusChanged: (() -> Void)?
    /// The keys held down whose press went to the input method.
    private var grabbedKeys: Set<UInt32> = []
    /// The keys the input method holds down in the client typed in.
    private var forwardedKeys: Set<UInt32> = []
    private let popupGrabs = PopupGrabState()
    /// A menu took the seat, or gave it back.
    var popupGrabChanged: (() -> Void)?

    // set_cursor validation: the protocol honors wl_pointer.set_cursor only from the
    // client that currently holds pointer focus, and only when its `serial` matches the
    // latest wl_pointer.enter serial that client received. Track that (serial, client)
    // pair; it is set on enter and cleared on leave so a stale or wrong-client request
    // (a common way clients race a cursor set against a focus change) is dropped.
    private var lastPointerEnterSerial: UInt32 = 0
    private var pointerFocusClientKey: WaylandClientID?

    // keyboard_shortcuts_inhibit: scoped to (client, surface), active while that
    // surface holds keyboard focus. Keyed by the inhibitor's own (client, objectId)
    // so teardown is O(1); the surface + active state ride the entry.
    @safe private struct Inhibitor {
        let clientKey: WaylandClientID
        let surfaceId: UInt32
        let resource: WaylandResourceHandle<ZwpKeyboardShortcutsInhibitorV1Server>
        var active: Bool
    }
    private var inhibitors: [InhibitorKey: Inhibitor] = [:]
    private struct InhibitorKey: Hashable {
        let clientKey: WaylandClientID
        let objectId: UInt32
    }

    init(inputState: any SeatInputState, display: WaylandDisplay) {
        self.inputState = inputState
        self.display = display
    }

    private func nextSerial() -> UInt32 {
        display.nextSerial()
    }

    // MARK: device registry (called by the get_* handlers / device deinit)

    func registerSeatResource(
        _ resource: WaylandResourceHandle<WlSeatServer>
    ) {
        seatResources.append(resource)
    }

    fileprivate func unregisterSeatResource(
        _ resource: WaylandResourceHandle<WlSeatServer>
    ) {
        let clientKey = resource.clientID
        seatResources.removeAll { $0.identifiesSameObject(as: resource) }
        if let clientKey,
            !seatResources.contains(where: { $0.clientID == clientKey })
        {
            serials.invalidate(clientKey: clientKey)
        }
    }

    fileprivate func registerPointer(
        _ key: WaylandClientID,
        _ res: WaylandResourceHandle<WlPointerServer>
    ) {
        pointers[key, default: []].append(res)
    }
    fileprivate func registerKeyboard(
        _ key: WaylandClientID,
        _ res: WaylandResourceHandle<WlKeyboardServer>
    ) {
        keyboards[key, default: []].append(res)
    }
    fileprivate func registerTouch(
        _ key: WaylandClientID,
        _ res: WaylandResourceHandle<WlTouchServer>
    ) {
        touches[key, default: []].append(res)
    }

    fileprivate func unregisterPointer(
        _ key: WaylandClientID,
        _ res: WaylandResourceHandle<WlPointerServer>
    ) {
        pointers[key]?.removeAll { $0.identifiesSameObject(as: res) }
        if pointers[key]?.isEmpty == true { pointers[key] = nil }
    }
    fileprivate func unregisterKeyboard(
        _ key: WaylandClientID,
        _ res: WaylandResourceHandle<WlKeyboardServer>
    ) {
        keyboards[key]?.removeAll { $0.identifiesSameObject(as: res) }
        if keyboards[key]?.isEmpty == true { keyboards[key] = nil }
    }
    fileprivate func unregisterTouch(
        _ key: WaylandClientID,
        _ res: WaylandResourceHandle<WlTouchServer>
    ) {
        touches[key]?.removeAll { $0.identifiesSameObject(as: res) }
        if touches[key]?.isEmpty == true { touches[key] = nil }
    }

    func updateCapabilities(pointer: Bool, keyboard: Bool, touch: Bool) {
        let next =
            (pointer ? UInt32(1) : 0)
            | (keyboard ? UInt32(2) : 0)
            | (touch ? UInt32(4) : 0)
        guard next != capabilities else { return }
        let removed = capabilities & ~next
        if removed & (1 | 4) != 0 {
            dataDeviceManager?.cancelActiveDrag(
                notifySource: true)
        }
        if removed & 1 != 0 {
            // As with the keyboard below, the surface under the pointer keeps
            // focus, for the pointers its client binds later.
            if let focused = pointerFocusSurface {
                pointerLeave(focused)
                pointerFocusSurface = focused
            }
            pointers.removeAll(keepingCapacity: true)
            serials.invalidate(kind: .pointerEnter)
            serials.invalidate(kind: .pointerButton)
            lastPointerEnterSerial = 0
            pointerFocusClientKey = nil
        }
        if removed & 2 != 0 {
            // The focused surface keeps focus; its client's keyboards go, and
            // the keyboards it binds when the capability returns enter it.
            if let keyboardFocusSurface {
                sendKeyboardLeave(keyboardFocusSurface)
            }
            keyboards.removeAll(keepingCapacity: true)
            serials.invalidate(kind: .keyboardKey)
        }
        if removed & 4 != 0 {
            for resources in touches.values {
                for resource in resources { resource.sendCancel() }
            }
            touches.removeAll(keepingCapacity: true)
            serials.invalidate(kind: .touchDown)
        }
        capabilities = next
        capabilityHistory |= next
        for resource in seatResources {
            resource.sendCapabilities(
                capabilities: WlSeatCapability(rawValue: capabilities))
        }
    }

    fileprivate func hasEverAdvertised(_ capability: UInt32) -> Bool {
        capabilityHistory & capability != 0
    }

    fileprivate func currentlyAdvertises(_ capability: UInt32) -> Bool {
        capabilities & capability != 0
    }

    func updateKeymap(
        descriptor: consuming LinuxOwnedFileDescriptor,
        size: UInt32
    ) {
        keymapDescriptor = consume descriptor
        keymapSize = size
        for resources in keyboards.values {
            for resource in resources {
                sendKeymap(to: resource)
            }
        }
        textInputSeat?.refreshInputMethodKeymap()
    }

    /// Adopt new key repeat timing and push it to every bound keyboard.
    ///
    /// A rate of 0 disables repeat entirely, which is what the protocol
    /// specifies and what accessibility settings rely on.
    func updateRepeatInfo(rate: Int32, delay: Int32) {
        let clampedRate = max(0, min(rate, 1000))
        let clampedDelay = max(0, delay)
        guard clampedRate != repeatRate || clampedDelay != repeatDelay else {
            return
        }
        repeatRate = clampedRate
        repeatDelay = clampedDelay
        for resources in keyboards.values {
            for resource in resources where resource.supportsRepeatInfo {
                resource.sendRepeatInfo(rate: clampedRate, delay: clampedDelay)
            }
        }
        textInputSeat?.refreshInputMethodRepeatInfo()
    }

    fileprivate func sendKeymap(
        to resource: WaylandResourceHandle<WlKeyboardServer>
    ) {
        keymapDescriptor?.withBorrowedDescriptor {
            _ = resource.sendKeymap(
                format: .xkbV1,
                fd: $0.rawValue,
                size: keymapSize)
        }
    }

    func sendInputMethodKeymap(
        to resource: WaylandResourceHandle<ZwpInputMethodKeyboardGrabV2Server>
    ) {
        keymapDescriptor?.withBorrowedDescriptor {
            _ = resource.sendKeymap(
                format: .xkbV1,
                fd: $0.rawValue,
                size: keymapSize)
        }
    }

    var inputMethodRepeatInfo: (rate: Int32, delay: Int32) {
        (repeatRate, repeatDelay)
    }

    func nextInputMethodSerial() -> UInt32 {
        nextSerial()
    }

    var pointerGestureFocus:
        (
            clientID: WaylandClientID,
            surface: WaylandResourceHandle<WlSurfaceServer>
        )?
    {
        guard let pointerFocusSurface,
            let resource = pointerFocusSurface.protocolResource,
            let clientID = resource.clientID
        else { return nil }
        return (clientID, resource)
    }

    func nextPointerGestureSerial() -> UInt32 {
        nextSerial()
    }

    func nextTabletSerial() -> UInt32 {
        nextSerial()
    }

    /// The serial of a pen's tip pressing `surface` or lifting off it.
    func tipSerial(down: Bool, on surface: WlSurface) -> UInt32 {
        let serial = nextSerial()
        guard let (key, _) = client(of: surface) else { return serial }
        let input = SeatInputSerial(rawValue: serial)
        if down {
            serials.record(
                serial: input, kind: .penTip, clientKey: key, surfaceID: surface.objectId)
        } else {
            serials.release(
                kind: .penTip, clientKey: key, serial: input, surfaceID: surface.objectId)
        }
        return serial
    }

    /// Start a new serial-validity epoch. Session loss invalidates every user-intent
    /// token, even if the display serial itself continues increasing.
    func invalidateSerialsForSessionTransition() {
        dataDeviceManager?.cancelActiveDrag(
            notifySource: true)
        cancelPopupGrabs()
        serials.beginNewSession()
        lastPointerEnterSerial = 0
        pointerFocusClientKey = nil
    }

    func beginPopupGrab(_ popup: XdgPopup) {
        popupGrabs.begin(popup)
        popupGrabMoved()
    }

    /// The topmost menu that holds the seat.
    var popupGrab: XdgPopup? { popupGrabs.top }

    /// The menu on screen that keys go to.
    var popupGrabKeyboardSurface: WlSurface? { popupGrabs.keyboardSurface }

    /// Whether `surface` may have the pointer or a touch: while a menu holds
    /// the seat, only its client's surfaces do.
    func popupGrabAdmits(_ surface: WlSurface?) -> Bool {
        guard let popup = popupGrabs.top else { return true }
        // The candidates for text typed in the menu.
        if surface?.placeInWindow.popup is InputPopupSurfaceV2 { return true }
        return surface?.protocolResource?.clientID == popup.clientID
    }

    func endPopupGrab(_ popup: XdgPopup) {
        popupGrabs.end(popup)
        popupGrabMoved()
    }

    /// Close every menu that holds the seat.
    func cancelPopupGrabs() {
        guard popupGrabs.top != nil else { return }
        popupGrabs.cancel()
        popupGrabMoved()
    }

    /// The menus that hold the seat, or those of them on screen, changed.
    func popupGrabMoved() {
        routeKeyboard()
        popupGrabChanged?()
    }

    /// Serial authority for requests scoped to a client rather than one exact
    /// surface, such as clipboard selection.
    func authorize(
        serial: UInt32,
        clientKey: WaylandClientID,
        surfaceID: UInt32? = nil,
        kinds: Set<SeatSerialKind>,
        held: Bool = true,
        consume: Bool = true
    ) -> Bool {
        serials.authorizes(
            serial: SeatInputSerial(rawValue: serial),
            kinds: kinds,
            clientKey: clientKey,
            surfaceID: surfaceID,
            held: held,
            consume: consume)
    }

    // MARK: pointer sends

    private func client(
        of surface: WlSurface
    ) -> (
        key: WaylandClientID,
        surface: WaylandResourceHandle<WlSurfaceServer>
    )? {
        guard let resource = surface.protocolResource,
            let client = resource.clientID
        else { return nil }
        return (client, resource)
    }

    /// `surface` takes pointer focus. The seat records it whether or not its
    /// client holds a `wl_pointer` yet: a pointer the client binds later
    /// enters it then. Returns the enter's serial, or 0 when none was sent.
    @discardableResult
    func pointerEnter(_ surface: WlSurface, surfaceX: Double, surfaceY: Double) -> UInt32 {
        guard let (key, _) = client(of: surface) else { return 0 }
        if pointerFocusSurface !== surface {
            pointerGestures?.pointerFocusChanged()
        }
        pointerFocusSurface = surface
        pointerPlace = (surfaceX, surfaceY)
        guard let resources = pointers[key], !resources.isEmpty else {
            pointerFocusClientKey = nil
            return 0
        }
        grantPointerEnter(surface, to: key)
        sendPointerEnter(surface, to: resources)
        return lastPointerEnterSerial
    }

    /// Record a new enter's serial and client, so a later set_cursor from this
    /// client can be validated against the focus it was granted.
    private func grantPointerEnter(_ surface: WlSurface, to key: WaylandClientID) {
        lastPointerEnterSerial = nextSerial()
        pointerFocusClientKey = key
        serials.invalidate(kind: .pointerEnter)
        serials.record(
            serial: SeatInputSerial(rawValue: lastPointerEnterSerial),
            kind: .pointerEnter, clientKey: key,
            surfaceID: surface.objectId)
    }

    /// Send the enter last granted for `surface` to `resources`, each complete
    /// by itself.
    private func sendPointerEnter(
        _ surface: WlSurface, to resources: [WaylandResourceHandle<WlPointerServer>]
    ) {
        guard let (_, sres) = client(of: surface) else { return }
        for pointer in resources {
            pointer.sendEnter(
                serial: lastPointerEnterSerial, surface: sres,
                surface_x: pointerPlace.x, surface_y: pointerPlace.y)
            if pointer.supportsFrame { pointer.sendFrame() }
        }
    }

    /// A client bound a `wl_pointer` while the pointer is over one of its
    /// surfaces: the new pointer enters that surface. It shares the serial of
    /// the client's other pointers, whose cursor requests stay valid.
    fileprivate func pointerBound(
        _ key: WaylandClientID, _ resource: WaylandResourceHandle<WlPointerServer>
    ) {
        guard let surface = pointerFocusSurface, client(of: surface)?.key == key else { return }
        if pointerFocusClientKey != key { grantPointerEnter(surface, to: key) }
        sendPointerEnter(surface, to: [resource])
    }

    func pointerLeave(_ surface: WlSurface) {
        let leavingClientKey = client(of: surface)?.key
        if pointerFocusSurface === surface {
            pointerGestures?.pointerFocusChanged()
            pointerFocusSurface = nil
            // Focus left this client: its enter serial no longer authorizes a cursor set.
            pointerFocusClientKey = nil
            if let leavingClientKey {
                serials.invalidate(kind: .pointerEnter, clientKey: leavingClientKey)
                serials.invalidate(kind: .pointerButton, clientKey: leavingClientKey)
            }
        }
        guard let (key, sres) = client(of: surface),
            let resources = pointers[key]
        else { return }
        let serial = nextSerial()
        for pointer in resources {
            pointer.sendLeave(serial: serial, surface: sres)
        }
        // The input's own frame goes to the surface that has the pointer next,
        // which can be another client's or none.
        pointerFrame(clientKey: key)
    }

    /// Whether a wl_pointer.set_cursor from `client` carrying `serial` is authorized:
    /// the client must currently hold pointer focus and the serial must match the enter
    /// event that granted it. Mismatches (wrong client, stale serial) are ignored per
    /// the protocol rather than applied.
    func acceptsCursorRequest(
        client key: WaylandClientID,
        serial: UInt32
    ) -> Bool {
        pointerFocusClientKey == key
            && serial == lastPointerEnterSerial
            && serials.authorizes(
                serial: SeatInputSerial(rawValue: serial),
                kinds: [.pointerEnter], clientKey: key,
                surfaceID: pointerFocusSurface?.objectId, consume: false)
    }

    /// Pure set_cursor authorization: a request is honored only when a client currently
    /// holds pointer focus (`focusClient != 0`), the request comes from that same client,
    /// and its serial matches the enter event that granted focus. `focusClient == 0`
    /// means no client has focus, so every request is rejected. Isolation-free/tested.
    nonisolated static func cursorRequestAuthorized(
        requestClient: UInt, requestSerial: UInt32, focusClient: UInt, enterSerial: UInt32
    ) -> Bool {
        focusClient != 0 && requestClient == focusClient && requestSerial == enterSerial
    }

    /// Deliver one motion sample for the focused surface: emit relative_motion for
    /// the client (always, even while locked), then the absolute wl_pointer.motion
    /// unless a locked constraint is active for the surface. The input dispatch clamps the
    /// cursor (confined) / freezes it (locked) before this, so the absolute coords
    /// are already constraint-consistent.
    func pointerMotionRaw(
        _ surface: WlSurface, clientKey key: WaylandClientID, timeMsec: UInt32,
        surfaceX: Double, surfaceY: Double,
        dx: Double, dy: Double, dxUnaccel: Double, dyUnaccel: Double
    ) {
        if surface === pointerFocusSurface { pointerPlace = (surfaceX, surfaceY) }
        guard let resources = pointers[key] else { return }
        // A window can move under a pointer that rests.
        if dx != 0 || dy != 0 || dxUnaccel != 0 || dyUnaccel != 0 {
            relativePointer?.emitRelativeMotion(
                clientKey: key, timestampUs: UInt64(timeMsec) &* 1000,
                dx: dx, dy: dy, dxUnaccel: dxUnaccel, dyUnaccel: dyUnaccel)
        }
        if let active = pointerConstraints?.active, active.kind == .locked,
            active.surface === surface
        {
            return
        }
        for pointer in resources {
            pointer.sendMotion(
                time: timeMsec,
                surface_x: surfaceX,
                surface_y: surfaceY)
        }
    }

    @discardableResult
    func pointerButton(
        clientKey key: WaylandClientID,
        surface: WlSurface? = nil,
        timeMsec: UInt32,
        button: UInt32,
        state: UInt32
    ) -> UInt32 {
        guard let resources = pointers[key], !resources.isEmpty else { return 0 }
        let serial = nextSerial()
        if state != 0 {
            serials.record(
                serial: SeatInputSerial(rawValue: serial),
                kind: .pointerButton, clientKey: key,
                surfaceID: surface?.objectId)
        } else {
            serials.release(
                kind: .pointerButton, clientKey: key,
                serial: SeatInputSerial(rawValue: serial), surfaceID: surface?.objectId)
        }
        for pointer in resources {
            pointer.sendButton(
                serial: serial, time: timeMsec, button: button,
                state: WlPointerButtonState(rawValue: state))
        }
        return serial
    }

    /// The version-gated axis sequence, ported from the retired sendPointerAxis:
    /// axis_source → [axis_value120 | axis_discrete] → axis | axis_stop.
    func pointerAxis(
        clientKey key: WaylandClientID, timeMsec: UInt32, axis: UInt32, delta: Double,
        value120: Int32, source: UInt32
    ) {
        guard let resources = pointers[key] else { return }
        for pointer in resources {
            if pointer.supportsAxisSource {
                pointer.sendAxisSource(
                    axis_source: WlPointerAxisSource(rawValue: source))
            }
            if delta == 0.0 {
                if pointer.supportsAxisStop, source == 1 {
                    pointer.sendAxisStop(
                        time: timeMsec,
                        axis: WlPointerAxis(rawValue: axis))
                }
                continue
            }
            if value120 != 0 {
                if pointer.supportsAxisValue120 {
                    pointer.sendAxisValue120(
                        axis: WlPointerAxis(rawValue: axis),
                        value120: value120)
                } else if pointer.supportsAxisDiscrete {
                    let discrete = value120 / 120
                    if discrete != 0 {
                        pointer.sendAxisDiscrete(
                            axis: WlPointerAxis(rawValue: axis),
                            discrete: discrete)
                    }
                }
            }
            pointer.sendAxis(
                time: timeMsec,
                axis: WlPointerAxis(rawValue: axis),
                value: delta)
        }
    }

    func pointerFrame(clientKey key: WaylandClientID) {
        guard let resources = pointers[key] else { return }
        for pointer in resources where pointer.supportsFrame {
            pointer.sendFrame()
        }
    }

    // MARK: touch sends

    @discardableResult
    func touchDown(
        _ surface: WlSurface, timeMsec: UInt32, id: Int32, surfaceX: Double, surfaceY: Double
    ) -> UInt32 {
        guard let (key, sres) = client(of: surface),
            let resources = touches[key], !resources.isEmpty
        else { return 0 }
        let serial = nextSerial()
        serials.record(
            serial: SeatInputSerial(rawValue: serial),
            kind: .touchDown, clientKey: key,
            surfaceID: surface.objectId)
        for touch in resources {
            touch.sendDown(
                serial: serial, time: timeMsec, surface: sres, id: id,
                x: surfaceX, y: surfaceY)
        }
        return serial
    }

    func touchUp(clientKey key: WaylandClientID, timeMsec: UInt32, id: Int32) {
        guard let resources = touches[key] else { return }
        let serial = nextSerial()
        for touch in resources {
            touch.sendUp(serial: serial, time: timeMsec, id: id)
        }
        serials.release(
            kind: .touchDown, clientKey: key, serial: SeatInputSerial(rawValue: serial),
            surfaceID: nil)
    }

    func touchMotion(
        clientKey key: WaylandClientID, timeMsec: UInt32, id: Int32, x: Double, y: Double
    ) {
        guard let resources = touches[key] else { return }
        for touch in resources {
            touch.sendMotion(time: timeMsec, id: id, x: x, y: y)
        }
    }

    func touchFrame(clientKey key: WaylandClientID) {
        guard let resources = touches[key] else { return }
        for touch in resources { touch.sendFrame() }
    }

    func touchCancel(clientKey key: WaylandClientID) {
        if let resources = touches[key] {
            for touch in resources { touch.sendCancel() }
        }
        serials.invalidate(kind: .touchDown, clientKey: key)
    }

    // MARK: keyboard sends

    /// `surface` takes keyboard focus. The seat records it whether or not its
    /// client holds a `wl_keyboard` yet: a keyboard the client binds later
    /// enters it then.
    func keyboardEnter(_ surface: WlSurface) {
        keySurface = surface
        routeKeyboard()
    }

    /// Have the keyboard on the menu that grabbed it, else where focus is.
    private func routeKeyboard() {
        let target = popupGrabs.keyboardSurface ?? keySurface
        guard target !== keyboardFocusSurface else { return }
        if let old = keyboardFocusSurface {
            textInputSeat?.keyboardLeave(old)
            keyboardFocusSurface = nil
            sendKeyboardLeave(old)
        }
        if let target { enterKeyboard(target) }
        keyboardFocusChanged?()
    }

    private func enterKeyboard(_ surface: WlSurface) {
        textInputSeat?.keyboardEnter(surface)
        keyboardFocusSurface = surface
        guard let (key, _) = client(of: surface) else { return }
        // The client learns the selection before its keyboard enters, so
        // what was copied elsewhere is there to paste.
        dataDeviceManager?.deliverSelection(toClient: key)
        guard let resources = keyboards[key], !resources.isEmpty else { return }
        sendKeyboardEnter(surface, to: resources)
        // An inhibitor on the surface gaining focus goes active (after enter).
        setInhibitorActive(clientKey: key, surfaceId: surface.objectId, true)
    }

    /// Enter `surface` afresh: leave it first if it holds focus now, so its
    /// keyboards see one leave and one enter with a new serial.
    func reenterKeyboardFocus(_ surface: WlSurface) {
        keyboardLeave(surface)
        keyboardEnter(surface)
    }

    /// Send `wl_keyboard.enter` for `surface` to `resources`, one serial for all.
    private func sendKeyboardEnter(
        _ surface: WlSurface, to resources: [WaylandResourceHandle<WlKeyboardServer>]
    ) {
        guard let (_, sres) = client(of: surface) else { return }
        // Report the currently-held evdev keys, so a surface gaining keyboard focus
        // while a key is physically down sees correct key state instead of an empty
        // set (which desyncs the client's repeat/stuck-key handling). The release
        // of one the input method took goes to it, so the client never hears of it.
        let pressed = inputState.pressedKeys().filter { !grabbedKeys.contains($0) }
        let serial = nextSerial()
        for keyboard in resources {
            keyboard.sendEnter(
                serial: serial, surface: sres, keys: pressed)
        }
        sendModifiers(inputState.modifiers(), to: resources)
    }

    /// A client bound a `wl_keyboard` while one of its surfaces holds focus,
    /// as it does each time the seat regains its keyboard capability: the new
    /// keyboard enters that surface, after its keymap.
    fileprivate func keyboardBound(
        _ key: WaylandClientID, _ resource: WaylandResourceHandle<WlKeyboardServer>
    ) {
        guard let surface = keyboardFocusSurface, client(of: surface)?.key == key else {
            return
        }
        sendKeyboardEnter(surface, to: [resource])
        setInhibitorActive(clientKey: key, surfaceId: surface.objectId, true)
    }

    func keyboardLeave(_ surface: WlSurface) {
        if keySurface === surface { keySurface = nil }
        routeKeyboard()
    }

    /// Send `wl_keyboard.leave` for `surface` to its client's keyboards.
    private func sendKeyboardLeave(_ surface: WlSurface) {
        // Leaving releases every key the client held.
        forwardedKeys.removeAll()
        guard let (key, sres) = client(of: surface),
            let resources = keyboards[key]
        else { return }
        let serial = nextSerial()
        for keyboard in resources {
            keyboard.sendLeave(serial: serial, surface: sres)
        }
        // An inhibitor on the surface losing focus goes inactive (after leave).
        setInhibitorActive(clientKey: key, surfaceId: surface.objectId, false)
        serials.invalidate(kind: .keyboardKey, clientKey: key)
    }

    func keyboardKey(
        clientKey key: WaylandClientID, timeMsec: UInt32, keycode: UInt32, keyState: UInt32
    ) {
        // A release goes where its press went, whether an input method took
        // the keyboard or let it go in between.
        let taken = grabbedKeys.remove(keycode) != nil
        if keyState != 0 || taken,
            textInputSeat?.keyboardGrab?.sendKey(
                timeMsec: timeMsec, keycode: keycode, keyState: keyState) == true
        {
            if keyState != 0 { grabbedKeys.insert(keycode) }
            return
        }
        // The input method that took the press has gone. The client holds the
        // key only if it was forwarded.
        if keyState == 0, taken, forwardedKeys.remove(keycode) == nil { return }
        sendKey(clientKey: key, timeMsec: timeMsec, keycode: keycode, keyState: keyState)
    }

    /// A key the input method took and gives the client typed in, or makes.
    func forwardKey(timeMsec: UInt32, keycode: UInt32, keyState: UInt32) {
        guard textInputSeat?.admitsInputMethod == true, let surface = keyboardFocusSurface,
            let (key, _) = client(of: surface),
            keyState != 0
                ? forwardedKeys.insert(keycode).inserted : forwardedKeys.remove(keycode) != nil
        else { return }
        sendKey(clientKey: key, timeMsec: timeMsec, keycode: keycode, keyState: keyState)
    }

    /// The modifiers the input method has the client typed in use.
    func forwardModifiers(_ modifiers: SeatModifiers) {
        guard textInputSeat?.admitsInputMethod == true else { return }
        sendModifiersToFocus(modifiers)
    }

    /// The input method's keyboard went away: release what it holds.
    func releaseForwardedKeys(timeMsec: UInt32) {
        for keycode in forwardedKeys.sorted() {
            forwardKey(timeMsec: timeMsec, keycode: keycode, keyState: 0)
        }
    }

    /// The input method let the keyboard go. The client typed in heard nothing
    /// of the modifiers meanwhile.
    func inputMethodGrabEnded() {
        guard textInputSeat?.keyboardGrab == nil else { return }
        sendModifiersToFocus(inputState.modifiers())
    }

    private func sendModifiersToFocus(_ modifiers: SeatModifiers) {
        guard let surface = keyboardFocusSurface, let (key, _) = client(of: surface),
            let resources = keyboards[key]
        else { return }
        sendModifiers(modifiers, to: resources)
    }

    private func sendKey(
        clientKey key: WaylandClientID, timeMsec: UInt32, keycode: UInt32, keyState: UInt32
    ) {
        guard let resources = keyboards[key] else { return }
        let serial = nextSerial()
        if keyState != 0 {
            serials.record(
                serial: SeatInputSerial(rawValue: serial),
                kind: .keyboardKey, clientKey: key,
                surfaceID: keyboardFocusSurface?.objectId)
        } else {
            serials.release(
                kind: .keyboardKey, clientKey: key, serial: SeatInputSerial(rawValue: serial),
                surfaceID: keyboardFocusSurface?.objectId)
        }
        for keyboard in resources {
            keyboard.sendKey(
                serial: serial, time: timeMsec, key: keycode,
                state: WlKeyboardKeyState(rawValue: keyState))
        }
    }

    func keyboardModifiers(
        clientKey key: WaylandClientID, depressed: UInt32, latched: UInt32, locked: UInt32,
        group: UInt32
    ) {
        if textInputSeat?.keyboardGrab?.sendModifiers(
            depressed: depressed, latched: latched, locked: locked, group: group) == true
        {
            return
        }
        guard let resources = keyboards[key] else { return }
        sendModifiers(
            SeatModifiers(depressed: depressed, latched: latched, locked: locked, group: group),
            to: resources)
    }

    private func sendModifiers(
        _ modifiers: SeatModifiers, to resources: [WaylandResourceHandle<WlKeyboardServer>]
    ) {
        let serial = nextSerial()
        for keyboard in resources {
            keyboard.sendModifiers(
                serial: serial,
                mods_depressed: modifiers.depressed,
                mods_latched: modifiers.latched,
                mods_locked: modifiers.locked,
                group: modifiers.group)
        }
    }

    // MARK: keyboard_shortcuts_inhibit registry

    /// Whether (clientKey, surface) already holds an inhibitor — the
    /// `already_inhibited` protocol-error guard.
    fileprivate func hasInhibitor(clientKey key: WaylandClientID, surfaceId: UInt32) -> Bool {
        inhibitors.values.contains { $0.clientKey == key && $0.surfaceId == surfaceId }
    }

    fileprivate func registerInhibitor(
        clientKey key: WaylandClientID, objectId: UInt32, surfaceId: UInt32,
        resource:
            WaylandResourceHandle<ZwpKeyboardShortcutsInhibitorV1Server>
    ) {
        inhibitors[InhibitorKey(clientKey: key, objectId: objectId)] =
            Inhibitor(
                clientKey: key, surfaceId: surfaceId,
                resource: resource, active: false)
    }

    fileprivate func unregisterInhibitor(clientKey key: WaylandClientID, objectId: UInt32) {
        inhibitors[InhibitorKey(clientKey: key, objectId: objectId)] = nil
    }

    /// Whether the surface currently has an active inhibitor — consulted by the
    /// shortcut path to suppress a compositor chord.
    func isInhibited(clientKey key: WaylandClientID, surfaceId: UInt32) -> Bool {
        inhibitors.values.contains { $0.clientKey == key && $0.surfaceId == surfaceId && $0.active }
    }

    private func setInhibitorActive(
        clientKey key: WaylandClientID, surfaceId: UInt32, _ active: Bool
    ) {
        // Collect the slots that actually change first, so the mutation pass isn't
        // iterating `inhibitors` while writing it.
        let staleKeys = inhibitors.compactMap { k, e in
            e.clientKey == key && e.surfaceId == surfaceId && e.active != active ? k : nil
        }
        for k in staleKeys {
            guard var entry = inhibitors[k] else { continue }
            entry.active = active
            inhibitors[k] = entry
            if active {
                entry.resource.sendActive()
            } else {
                entry.resource.sendInactive()
            }
        }
    }

}

// MARK: - wl_seat global + device handlers

// Each seat binding creates typed device resources.
extension SeatBinding: WlSeatRequests {
    func getPointer(
        _ request: WaylandRequest<WlSeatServer>,
        id: WlNewId<WlPointerServer>
    ) {
        guard let me = seat else { return }
        guard me.hasEverAdvertised(1) else {
            request.postError(
                .missingCapability, message: "seat has never advertised pointer capability")
            return
        }
        _ = id.create(
            owner: { handle in
                WlPointer(
                    resource: handle, seat: me, clientKey: id.clientID)
            },
            installed: { owner in
                guard me.currentlyAdvertises(1) else { return }
                me.registerPointer(id.clientID, owner.resource)
                me.pointerBound(id.clientID, owner.resource)
            })
    }

    func getKeyboard(
        _ request: WaylandRequest<WlSeatServer>,
        id: WlNewId<WlKeyboardServer>
    ) {
        guard let me = seat else { return }
        guard me.hasEverAdvertised(2) else {
            request.postError(
                .missingCapability, message: "seat has never advertised keyboard capability")
            return
        }
        _ = id.create(
            owner: { handle in
                WlKeyboard(
                    resource: handle, seat: me, clientKey: id.clientID)
            },
            installed: { owner in
                me.sendKeymap(to: owner.resource)
                if owner.resource.supportsRepeatInfo {
                    owner.resource.sendRepeatInfo(
                        rate: me.repeatRate, delay: me.repeatDelay)
                }
                if me.currentlyAdvertises(2) {
                    me.registerKeyboard(id.clientID, owner.resource)
                    me.keyboardBound(id.clientID, owner.resource)
                }
            })
    }

    func getTouch(
        _ request: WaylandRequest<WlSeatServer>,
        id: WlNewId<WlTouchServer>
    ) {
        guard let me = seat else { return }
        guard me.hasEverAdvertised(4) else {
            request.postError(
                .missingCapability, message: "seat has never advertised touch capability")
            return
        }
        _ = id.create(
            owner: { handle in
                WlTouch(
                    resource: handle, seat: me, clientKey: id.clientID)
            },
            installed: { owner in
                guard me.currentlyAdvertises(4) else { return }
                me.registerTouch(id.clientID, owner.resource)
            })
    }
}

// MARK: - zwp_keyboard_shortcuts_inhibit_manager_v1 + inhibitor

// The minted zwp_keyboard_shortcuts_inhibitor_v1 uses generated destroy dispatch.
extension WlSeat: ZwpKeyboardShortcutsInhibitManagerV1Requests {
    func inhibitShortcuts(
        _ request: WaylandRequest<ZwpKeyboardShortcutsInhibitManagerV1Server>,
        id: WlNewId<ZwpKeyboardShortcutsInhibitorV1Server>,
        surface surfaceRes: WaylandBorrowedObject<WlSurfaceServer>,
        seat seatRes: WaylandBorrowedObject<WlSeatServer>
    ) {
        guard let surface = surfaceRes.owner(as: WlSurface.self) else { return }
        let key = id.clientID
        // already_inhibited (code 0): one inhibitor per (surface, seat) — a fatal error.
        guard !hasInhibitor(clientKey: key, surfaceId: surface.objectId) else {
            request.postError(.alreadyInhibited, message: "shortcuts already inhibited for surface")
            return
        }
        _ = id.create(
            owner: { handle in
                WlShortcutsInhibitor(
                    resource: handle,
                    seat: self,
                    clientKey: key,
                    objectId: id.id)
            },
            installed: { owner in
                self.registerInhibitor(
                    clientKey: key,
                    objectId: id.id,
                    surfaceId: surface.objectId,
                    resource: owner.resource)
            })
    }
}

// MARK: - device + inhibitor resource owners (Rule 9)

/// wl_pointer resource owner. Unregisters from the seat on destruction so the seat
/// stops delivering to a gone device.
@MainActor
@safe final class WlPointer {
    weak var seat: WlSeat?
    let clientKey: WaylandClientID
    fileprivate let resource: WaylandResourceHandle<WlPointerServer>

    init(
        resource: WaylandResourceHandle<WlPointerServer>,
        seat: WlSeat,
        clientKey: WaylandClientID
    ) {
        self.resource = resource
        self.seat = seat
        self.clientKey = clientKey
    }
    func authorizesCursor(serial: UInt32) -> Bool {
        seat?.acceptsCursorRequest(client: clientKey, serial: serial) == true
    }
    isolated deinit {
        seat?.unregisterPointer(clientKey, resource)
    }
}

extension WlPointer: CursorShapeAuthorizationSource {}

extension WlPointer: WlPointerRequests {
    /// The client sets its cursor: bind the given surface as the cursor image (its
    /// committed SHM buffer becomes the cursor, updated on every commit) with the given
    /// hotspot, or hide the cursor when the surface is nil. The binding is cleared when
    /// pointer focus leaves the client (InputDispatch restores the default cursor).
    func setCursor(
        _ request: WaylandRequest<WlPointerServer>, serial: UInt32,
        surface: WaylandBorrowedObject<WlSurfaceServer>?, hotspot_x: Int32, hotspot_y: Int32
    ) {
        guard let seat,
            seat.acceptsCursorRequest(client: clientKey, serial: serial)
        else { return }
        guard let surfaceObject = surface?.owner(as: WlSurface.self)
        else {
            seat.inputState.hideCursor(for: clientKey)
            return
        }
        guard surfaceObject.claimCursorRole() else {
            request.postError(.role, message: "cursor surface already has an incompatible role")
            return
        }
        seat.inputState.showCursor(surfaceObject, hotspotX: hotspot_x, hotspotY: hotspot_y)
    }
}

@MainActor
@safe final class WlKeyboard {
    private weak var seat: WlSeat?
    private let clientKey: WaylandClientID
    fileprivate let resource: WaylandResourceHandle<WlKeyboardServer>

    init(
        resource: WaylandResourceHandle<WlKeyboardServer>,
        seat: WlSeat,
        clientKey: WaylandClientID
    ) {
        self.resource = resource
        self.seat = seat
        self.clientKey = clientKey
    }
    isolated deinit {
        seat?.unregisterKeyboard(clientKey, resource)
    }
}

@MainActor
@safe final class WlTouch {
    private weak var seat: WlSeat?
    private let clientKey: WaylandClientID
    fileprivate let resource: WaylandResourceHandle<WlTouchServer>

    init(
        resource: WaylandResourceHandle<WlTouchServer>,
        seat: WlSeat,
        clientKey: WaylandClientID
    ) {
        self.resource = resource
        self.seat = seat
        self.clientKey = clientKey
    }
    isolated deinit {
        seat?.unregisterTouch(clientKey, resource)
    }
}

/// zwp_keyboard_shortcuts_inhibitor_v1 resource owner. Drops the seat's registry
/// entry on destruction.
@MainActor
final class WlShortcutsInhibitor {
    fileprivate let resource: WaylandResourceHandle<ZwpKeyboardShortcutsInhibitorV1Server>
    private weak var seat: WlSeat?
    private let clientKey: WaylandClientID
    private let objectId: UInt32

    init(
        resource:
            WaylandResourceHandle<ZwpKeyboardShortcutsInhibitorV1Server>,
        seat: WlSeat,
        clientKey: WaylandClientID,
        objectId: UInt32
    ) {
        self.resource = resource
        self.seat = seat
        self.clientKey = clientKey
        self.objectId = objectId
    }
    isolated deinit {
        seat?.unregisterInhibitor(clientKey: clientKey, objectId: objectId)
    }
}

@MainActor
protocol SeatInputState: AnyObject {
    func pressedKeys() -> [UInt32]
    func modifiers() -> SeatModifiers
    func hideCursor(for client: WaylandClientID?)
    func showCursor(_ surface: WlSurface, hotspotX: Int32, hotspotY: Int32)
}
