// Touch, trackpad gestures, and pen tablets on the seat, as role-neutral
// input records.
//
// A touch point is a sequence from `wl_touch.down` to its `up` or `cancel`,
// identified by a sequence the seat never reuses, since the compositor's
// touch ids are slots it hands out again. A pinch from
// `zwp_pointer_gestures_v1` reports its change in scale and angle per update;
// a hold, fingers resting on the pad, is a scroll that may begin, the phase
// AppKit gives a resting touch. A tablet tool's events gather until the
// tool's `frame` and are emitted together, in the order a pointer's would be:
// entering, moving, then pressing or releasing, then leaving.

#if os(Linux)
import BitmeadowGeometry
import BitmeadowApplicationEvents
import WaylandClientDispatch
import WaylandProtocolTypes

@MainActor
final class WindowClientTouchListener: WlTouchEvents {
    // Weak, as in `WindowClientPointerListener`.
    private weak var seat: BitmeadowDesktopSeat?

    init(seat: BitmeadowDesktopSeat) {
        self.seat = seat
    }

    func down(
        _ proxy: WaylandBorrowedProxy<WlTouchClient>, serial: UInt32, time: UInt32,
        surface: WaylandBorrowedProxy<WlSurfaceClient>, id: Int32, x: Double, y: Double
    ) {
        guard let seat else { return }
        seat.noteInputSerial(serial)
        let location = Point(x: x, y: y)
        let sequence = seat.beginTouchSequence()
        seat.touchPoints[id] = (surface.identity, sequence, location)
        emit(
            .touchDown, at: time, seat: seat, surface: surface.identity, sequence: sequence,
            at: location)
    }

    func up(
        _ proxy: WaylandBorrowedProxy<WlTouchClient>, serial: UInt32, time: UInt32, id: Int32
    ) {
        guard let seat, let point = seat.touchPoints.removeValue(forKey: id) else { return }
        emit(
            .touchUp, at: time, seat: seat, surface: point.surface, sequence: point.sequence,
            at: point.location)
    }

    func motion(
        _ proxy: WaylandBorrowedProxy<WlTouchClient>, time: UInt32, id: Int32, x: Double,
        y: Double
    ) {
        guard let seat, var point = seat.touchPoints[id] else { return }
        point.location = Point(x: x, y: y)
        seat.touchPoints[id] = point
        emit(
            .touchMotion, at: time, seat: seat, surface: point.surface, sequence: point.sequence,
            at: point.location)
    }

    func frame(_ proxy: WaylandBorrowedProxy<WlTouchClient>) {}

    func cancel(_ proxy: WaylandBorrowedProxy<WlTouchClient>) {
        seat?.cancelTouches()
    }

    func shape(
        _ proxy: WaylandBorrowedProxy<WlTouchClient>, id: Int32, major: Double, minor: Double
    ) {}

    func orientation(
        _ proxy: WaylandBorrowedProxy<WlTouchClient>, id: Int32, orientation: Double
    ) {}

    private func emit(
        _ kind: InputEventKind, at time: UInt32, seat: BitmeadowDesktopSeat, surface: UInt,
        sequence: UInt64, at location: Point
    ) {
        var event = seat.makeEvent(kind, at: time)
        event.surfaceID = seat.surfaceID(surface)
        event.sequenceID = InputSequenceID(rawValue: sequence)
        event.location = location
        event.pointerTool = .finger
        seat.emit(event)
    }
}

@MainActor
final class WindowClientGestureListener: ZwpPointerGesturePinchV1Events,
    ZwpPointerGestureHoldV1Events
{
    // Weak, as in `WindowClientPointerListener`.
    private weak var seat: BitmeadowDesktopSeat?
    /// The surface the pinch in progress began on.
    private var pinchSurface: UInt = 0
    /// The pinch's scale at its last update, relative to its beginning.
    private var pinchScale = 1.0

    init(seat: BitmeadowDesktopSeat) {
        self.seat = seat
    }

    func begin(
        _ proxy: WaylandBorrowedProxy<ZwpPointerGesturePinchV1Client>, serial: UInt32,
        time: UInt32, surface: WaylandBorrowedProxy<WlSurfaceClient>, fingers: UInt32
    ) {
        pinchSurface = surface.identity
        pinchScale = 1
        emitPinch(.began, at: time, magnification: 0, rotation: 0)
    }

    /// `scale` is relative to the pinch's beginning and `rotation` a change
    /// in degrees clockwise; a pinch event carries its change in scale, and
    /// its angle counterclockwise.
    func update(
        _ proxy: WaylandBorrowedProxy<ZwpPointerGesturePinchV1Client>, time: UInt32,
        dx: Double, dy: Double, scale: Double, rotation: Double
    ) {
        guard scale > 0, scale.isFinite else { return }
        let magnification = scale / pinchScale - 1
        pinchScale = scale
        emitPinch(.changed, at: time, magnification: magnification, rotation: -rotation)
    }

    func end(
        _ proxy: WaylandBorrowedProxy<ZwpPointerGesturePinchV1Client>, serial: UInt32,
        time: UInt32, cancelled: Int32
    ) {
        emitPinch(cancelled != 0 ? .cancelled : .ended, at: time, magnification: 0, rotation: 0)
        pinchSurface = 0
    }

    func begin(
        _ proxy: WaylandBorrowedProxy<ZwpPointerGestureHoldV1Client>, serial: UInt32,
        time: UInt32, surface: WaylandBorrowedProxy<WlSurfaceClient>, fingers: UInt32
    ) {
        guard let seat else { return }
        var event = seat.makeEvent(.pointerAxis, at: time)
        event.surfaceID = seat.surfaceID(surface.identity)
        event.location = Point(x: seat.pointerPosition.x, y: seat.pointerPosition.y)
        event.scrollSource = .finger
        event.scrollPhase = .mayBegin
        event.pointerTool = .finger
        seat.emit(event)
    }

    /// A hold ends when the fingers lift or start a scroll or pinch, which
    /// reports itself.
    func end(
        _ proxy: WaylandBorrowedProxy<ZwpPointerGestureHoldV1Client>, serial: UInt32,
        time: UInt32, cancelled: Int32
    ) {}

    private func emitPinch(
        _ phase: InputScrollPhase, at time: UInt32, magnification: Double, rotation: Double
    ) {
        guard let seat, pinchSurface != 0 else { return }
        var event = seat.makeEvent(.pinch, at: time)
        event.surfaceID = seat.surfaceID(pinchSurface)
        event.location = Point(x: seat.pointerPosition.x, y: seat.pointerPosition.y)
        event.scrollPhase = phase
        event.magnification = magnification
        event.rotation = rotation
        event.pointerTool = .finger
        seat.emit(event)
    }
}

/// The seat's tablets: each tool the compositor adds gets a listener, which
/// keeps its proxy for the tool's life.
@MainActor
final class WindowClientTabletListener: ZwpTabletSeatV2Events {
    // Weak, as in `WindowClientPointerListener`.
    private weak var seat: BitmeadowDesktopSeat?
    private var tools: [WindowClientTabletToolListener] = []
    private var tablets: [WaylandProxy<ZwpTabletV2Client>] = []
    private var pads: [WaylandProxy<ZwpTabletPadV2Client>] = []

    init(seat: BitmeadowDesktopSeat) {
        self.seat = seat
    }

    func tabletAdded(
        _ proxy: WaylandBorrowedProxy<ZwpTabletSeatV2Client>, id: WaylandProxy<ZwpTabletV2Client>
    ) {
        tablets.append(id)
    }

    func toolAdded(
        _ proxy: WaylandBorrowedProxy<ZwpTabletSeatV2Client>,
        id: WaylandProxy<ZwpTabletToolV2Client>
    ) {
        guard let seat else { return }
        let tool = WindowClientTabletToolListener(seat: seat, proxy: id) { [weak self] removed in
            self?.tools.removeAll { $0 === removed }
        }
        if (try? id.installListener(tool)) != nil {
            tools.append(tool)
        }
    }

    /// Pads, their buttons, rings, and strips, carry no pointer input.
    func padAdded(
        _ proxy: WaylandBorrowedProxy<ZwpTabletSeatV2Client>, id: WaylandProxy<ZwpTabletPadV2Client>
    ) {
        pads.append(id)
    }

    func releaseTools() {
        for tool in tools { tool.release() }
        tools.removeAll()
        for tablet in tablets { try? tablet.destroy() }
        tablets.removeAll()
        for pad in pads { try? pad.destroy() }
        pads.removeAll()
    }
}

@MainActor
final class WindowClientTabletToolListener: ZwpTabletToolV2Events {
    private weak var seat: BitmeadowDesktopSeat?
    private let proxy: WaylandProxy<ZwpTabletToolV2Client>
    private let onRemoved: (WindowClientTabletToolListener) -> Void
    private var tool: PointerToolKind = .stylus
    /// The surface the tool is over, and where.
    private var surface: UInt = 0
    private var location = Point()
    private var pressure = 0.0
    private var isDown = false
    private var buttons: Set<UInt32> = []
    /// This frame's events, emitted together at its end.
    private var entered = false
    private var moved = false
    private var left = false
    private var tip: Bool?
    private var buttonChanges: [(code: UInt32, pressed: Bool)] = []

    init(
        seat: BitmeadowDesktopSeat, proxy: WaylandProxy<ZwpTabletToolV2Client>,
        onRemoved: @escaping (WindowClientTabletToolListener) -> Void
    ) {
        self.seat = seat
        self.proxy = proxy
        self.onRemoved = onRemoved
    }

    func release() {
        try? proxy.destroy()
    }

    func type(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, tool_type: ZwpTabletToolV2Type)
    {
        tool = tool_type == .eraser ? .eraser : .stylus
    }

    func hardwareSerial(
        _ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, hardware_serial_hi: UInt32,
        hardware_serial_lo: UInt32
    ) {}

    func hardwareIdWacom(
        _ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, hardware_id_hi: UInt32,
        hardware_id_lo: UInt32
    ) {}

    func capability(
        _ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>,
        capability: ZwpTabletToolV2Capability
    ) {}

    func done(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>) {}

    func removed(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>) {
        release()
        onRemoved(self)
    }

    func proximityIn(
        _ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, serial: UInt32,
        tablet: WaylandBorrowedProxy<ZwpTabletV2Client>,
        surface: WaylandBorrowedProxy<WlSurfaceClient>
    ) {
        self.surface = surface.identity
        entered = true
    }

    func proximityOut(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>) {
        left = true
    }

    func down(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, serial: UInt32) {
        tip = true
    }

    func up(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>) {
        tip = false
    }

    func motion(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, x: Double, y: Double) {
        location = Point(x: x, y: y)
        moved = true
    }

    /// Pressure from 0 to 65535.
    func pressure(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, pressure: UInt32) {
        self.pressure = Double(pressure) / 65535
        moved = true
    }

    func distance(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, distance: UInt32) {}

    func tilt(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, tilt_x: Double, tilt_y: Double)
    {}

    func rotation(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, degrees: Double) {}

    func slider(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, position: Int32) {}

    func wheel(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, degrees: Double, clicks: Int32)
    {}

    func button(
        _ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, serial: UInt32, button: UInt32,
        state: ZwpTabletToolV2ButtonState
    ) {
        buttonChanges.append((button, state == .pressed))
    }

    func frame(_ proxy: WaylandBorrowedProxy<ZwpTabletToolV2Client>, time: UInt32) {
        defer {
            entered = false
            moved = false
            left = false
            tip = nil
            buttonChanges.removeAll()
            if !isDown && buttons.isEmpty && surface == 0 { pressure = 0 }
        }
        guard let seat, surface != 0 else { return }
        if entered { emit(.tabletToolEnter, at: time, seat: seat) }
        if moved { emit(.tabletToolMotion, at: time, seat: seat) }
        if let tip, tip != isDown {
            isDown = tip
            emit(
                tip ? .tabletToolButtonDown : .tabletToolButtonUp, at: time, seat: seat,
                button: .left)
        }
        for change in buttonChanges where buttons.contains(change.code) != change.pressed {
            if change.pressed {
                buttons.insert(change.code)
            } else {
                buttons.remove(change.code)
            }
            emit(
                change.pressed ? .tabletToolButtonDown : .tabletToolButtonUp, at: time, seat: seat,
                button: Self.button(change.code))
        }
        if left {
            if isDown {
                isDown = false
                emit(.tabletToolButtonUp, at: time, seat: seat, button: .left)
            }
            for code in buttons.sorted() {
                buttons.remove(code)
                emit(.tabletToolButtonUp, at: time, seat: seat, button: Self.button(code))
            }
            emit(.tabletToolLeave, at: time, seat: seat)
            surface = 0
        }
    }

    /// A stylus's lower button clicks as a mouse's right button does, and
    /// its upper button as the middle one.
    private static func button(_ code: UInt32) -> PointerButtonCode {
        switch code {
        case 0x14b: .right  // BTN_STYLUS
        case 0x14c: .middle  // BTN_STYLUS2
        default: .left
        }
    }

    private func emit(
        _ kind: InputEventKind, at time: UInt32, seat: BitmeadowDesktopSeat,
        button: PointerButtonCode = .left
    ) {
        var event = seat.makeEvent(kind, at: time)
        event.surfaceID = seat.surfaceID(surface)
        event.location = location
        event.pointerTool = tool
        event.pressure = isDown ? pressure : 0
        event.button = button
        var active: PointerButtonSet = isDown ? .button(.left) : []
        for code in buttons {
            active.formUnion(.button(Self.button(code)))
        }
        event.activeButtons = active
        seat.emit(event)
    }
}
#endif
