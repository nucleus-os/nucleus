internal import CompositorInput
import CompositorServerTypes
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

@MainActor
@safe final class VirtualKeyboardManager: ZwpVirtualKeyboardManagerV1Requests {
    let seat: WlSeat
    private let textInput: TextInputSeat
    private let actsAsUser: (WaylandClientID) -> Bool
    /// Input routing, attached once input is configured.
    weak var input: InputDispatch?

    init(
        seat: WlSeat, textInput: TextInputSeat,
        actsAsUser: @escaping (WaylandClientID) -> Bool
    ) {
        self.seat = seat
        self.textInput = textInput
        self.actsAsUser = actsAsUser
    }

    var hasInputMethod: Bool { textInput.inputMethod != nil }

    /// Whether `client` is the seat's input method.
    func isInputMethod(_ client: WaylandClientID) -> Bool {
        textInput.inputMethod?.clientID == client
    }

    func createVirtualKeyboard(
        _ request: WaylandRequest<ZwpVirtualKeyboardManagerV1Server>,
        seat borrowedSeat: WaylandBorrowedObject<WlSeatServer>,
        id: WlNewId<ZwpVirtualKeyboardV1Server>
    ) {
        guard borrowedSeat.clientID == id.clientID,
            borrowedSeat.owner(as: SeatBinding.self)?.seat === seat
        else {
            request.postError(.unauthorized, message: "seat is not owned by this client")
            return
        }
        let role: VirtualKeyboard.Role
        if actsAsUser(id.clientID) {
            role = .device
        } else if textInput.hasInputMethod(id.clientID) {
            role = .inputMethod(id.clientID)
        } else {
            request.postError(
                .unauthorized, message: "only an input method may have a virtual keyboard")
            return
        }
        _ = id.create(
            owner: { handle in
                VirtualKeyboard(resource: handle, manager: self, role: role)
            })
    }
}

@MainActor
@safe final class VirtualKeyboard: ZwpVirtualKeyboardV1Requests {
    /// What the keyboard's keys are.
    enum Role {
        /// The user's, as from any keyboard of the seat.
        case device
        /// Those an input method took and hands on to the client typed in, or
        /// makes for it. They never reach the desktop's shortcuts, the input
        /// method itself, or the seat's own keys and keymap.
        case inputMethod(WaylandClientID)
    }

    private let resource: WaylandResourceHandle<ZwpVirtualKeyboardV1Server>
    // Strong: an `isolated deinit` released off the main actor runs later, as a
    // queued job, and reads the manager's input then.
    private let manager: VirtualKeyboardManager
    private let role: Role
    private var hasKeymap = false
    /// The keyboard as a device of the seat, which keeps the keys it holds;
    /// nil once it retires, or while the seat has no input.
    private var device: InputDeviceID?

    init(
        resource: WaylandResourceHandle<ZwpVirtualKeyboardV1Server>,
        manager: VirtualKeyboardManager,
        role: Role
    ) {
        self.resource = resource
        self.manager = manager
        self.role = role
        if case .device = role { device = manager.input?.inputBoundary.addVirtual() }
    }

    isolated deinit { retire() }

    func keymap(
        _ request: WaylandRequest<ZwpVirtualKeyboardV1Server>,
        format: UInt32,
        fd: consuming WaylandOwnedFileDescriptor,
        size: UInt32
    ) {
        // XKB_V1 is the only format defined by the protocol.
        hasKeymap = false
        guard format == 1, size > 0, size <= PreparedKeymap.maximumSize else {
            request.postError(.noKeymap, message: "a non-empty XKB_V1 keymap is required")
            return
        }
        // An input method hands on keys by the codes it was given, so clients
        // read them by the seat's keymap whatever it sends here.
        if case .inputMethod = role {
            hasKeymap = true
            return
        }
        // Installing the keymap into the compositor's one seat state also
        // republishes it to every keyboard client, preserving one
        // interpretation of subsequent key codes.
        guard let input = manager.input else {
            request.postError(.noKeymap, message: "the seat has no keyboard")
            return
        }
        let generation = input.model.sessionLockGate.generation
        guard
            request.readFile(
                fd, reserving: Int(size) + PreparedKeymap.maximumSize,
                work: { PreparedKeymap.read(descriptor: $0, size: size) },
                finish: { [weak self, weak input] handle, map, storage in
                    guard let self, self.device != nil, let input, self.manager.input === input
                    else {
                        return
                    }
                    guard input.model.sessionLockGate.generation == generation else {
                        handle.postError(
                            code: ZwpVirtualKeyboardV1Error.noKeymap.rawValue,
                            message: "session lock changed during keymap preparation")
                        return
                    }
                    guard let map, input.installVirtualKeymap(map, storage: storage) else {
                        handle.postError(
                            code: ZwpVirtualKeyboardV1Error.noKeymap.rawValue,
                            message: "invalid XKB_V1 keymap")
                        return
                    }
                    self.hasKeymap = true
                })
        else { request.postNoMemory(); return }
    }

    func key(
        _ request: WaylandRequest<ZwpVirtualKeyboardV1Server>,
        time: UInt32,
        key: UInt32,
        state: UInt32
    ) {
        guard requireKeymap(request) else { return }
        guard state <= 1 else {
            request.postError(code: 0, message: "invalid virtual-keyboard key state")
            return
        }
        if case .inputMethod(let client) = role {
            guard manager.isInputMethod(client) else { return }
            manager.seat.forwardKey(timeMsec: time, keycode: key, keyState: state)
            return
        }
        // Only the seat's own transitions reach clients: a key another
        // keyboard already holds is not pressed again.
        guard let device, let input = manager.input,
            input.inputBoundary.key(key, pressed: state == 1, from: device)
        else { return }
        dispatchKey(key, pressed: state == 1, time: time)
    }

    func modifiers(
        _ request: WaylandRequest<ZwpVirtualKeyboardV1Server>,
        mods_depressed: UInt32,
        mods_latched: UInt32,
        mods_locked: UInt32,
        group: UInt32
    ) {
        guard requireKeymap(request) else { return }
        if case .inputMethod(let client) = role {
            guard manager.isInputMethod(client) else { return }
            manager.seat.forwardModifiers(
                SeatModifiers(
                    depressed: mods_depressed, latched: mods_latched, locked: mods_locked,
                    group: group))
            return
        }
        manager.input?.applySyntheticModifiers(
            depressed: mods_depressed,
            latched: mods_latched,
            locked: mods_locked,
            group: group)
    }

    func destroy(_ request: WaylandRequest<ZwpVirtualKeyboardV1Server>) {
        retire()
        request.destroy()
    }

    private func requireKeymap(
        _ request: WaylandRequest<ZwpVirtualKeyboardV1Server>
    ) -> Bool {
        guard hasKeymap else {
            request.postError(.noKeymap, message: "keymap must precede keyboard events")
            return false
        }
        return true
    }

    private func dispatchKey(_ key: UInt32, pressed: Bool, time: UInt32) {
        guard let dispatch = manager.input else { return }
        var event = WireEventRecord(
            kind: pressed ? .keyDown : .keyUp,
            flags: dispatch.streamFlags,
            timestampNs: UInt64(time) * 1_000_000,
            x: dispatch.cursorX,
            y: dispatch.cursorY)
        event.data0 = UInt64(key)
        _ = dispatch.dispatch(event, location: .annotatedSession)
    }

    /// Release the keys only this keyboard held, and leave the seat.
    private func retire() {
        let now = UInt32(truncatingIfNeeded: InputDispatch.monotonicNowNs() / 1_000_000)
        if case .inputMethod(let client) = role {
            // An input method that is gone altogether has no successor yet.
            if manager.isInputMethod(client) || !manager.hasInputMethod {
                manager.seat.releaseForwardedKeys(timeMsec: now)
            }
            return
        }
        guard let device else { return }
        self.device = nil
        guard let release = manager.input?.inputBoundary.remove(device) else { return }
        for key in release.keys {
            dispatchKey(key, pressed: false, time: now)
        }
    }
}

@MainActor
@safe final class VirtualPointerManager: ZwlrVirtualPointerManagerV1Requests {
    private let seat: WlSeat
    /// Input routing, attached once input is configured.
    weak var input: InputDispatch?

    init(seat: WlSeat) {
        self.seat = seat
    }

    func createVirtualPointer(
        _ request: WaylandRequest<ZwlrVirtualPointerManagerV1Server>,
        seat borrowedSeat: WaylandBorrowedObject<WlSeatServer>?,
        id: WlNewId<ZwlrVirtualPointerV1Server>
    ) {
        create(request, seat: borrowedSeat, output: nil, id: id)
    }

    func createVirtualPointerWithOutput(
        _ request: WaylandRequest<ZwlrVirtualPointerManagerV1Server>,
        seat borrowedSeat: WaylandBorrowedObject<WlSeatServer>?,
        output borrowedOutput: WaylandBorrowedObject<WlOutputServer>?,
        id: WlNewId<ZwlrVirtualPointerV1Server>
    ) {
        let output: WlOutput?
        if let borrowedOutput {
            guard borrowedOutput.clientID == id.clientID,
                let ownedOutput = borrowedOutput.output
            else { return }
            output = ownedOutput
        } else {
            output = nil
        }
        create(request, seat: borrowedSeat, output: output, id: id)
    }

    private func create(
        _ request: WaylandRequest<ZwlrVirtualPointerManagerV1Server>,
        seat borrowedSeat: WaylandBorrowedObject<WlSeatServer>?,
        output: WlOutput?,
        id: WlNewId<ZwlrVirtualPointerV1Server>
    ) {
        guard
            borrowedSeat == nil
                || (borrowedSeat?.clientID == id.clientID
                    && borrowedSeat?.owner(as: SeatBinding.self)?.seat === seat)
        else { return }
        _ = id.create(
            owner: { handle in
                VirtualPointer(resource: handle, manager: self, output: output)
            })
    }
}

@MainActor
@safe final class VirtualPointer: ZwlrVirtualPointerV1Requests {
    private let resource: WaylandResourceHandle<ZwlrVirtualPointerV1Server>
    // Strong: an `isolated deinit` released off the main actor runs later, as a
    // queued job, and reads the manager's input then.
    private let manager: VirtualPointerManager
    private weak var output: WlOutput?
    private var currentAxisSource: UInt32 = 0
    /// The pointer as a device of the seat, which keeps the buttons it
    /// holds; nil once it retires, or while the seat has no input.
    private var device: InputDeviceID?

    init(
        resource: WaylandResourceHandle<ZwlrVirtualPointerV1Server>,
        manager: VirtualPointerManager,
        output: WlOutput?
    ) {
        self.resource = resource
        self.manager = manager
        self.output = output
        device = manager.input?.inputBoundary.addVirtual()
    }

    isolated deinit { retire() }

    func motion(
        _ request: WaylandRequest<ZwlrVirtualPointerV1Server>,
        time: UInt32,
        dx: Double,
        dy: Double
    ) {
        guard dx.isFinite, dy.isFinite, let dispatch = manager.input else { return }
        let snapshot = dispatch.currentSnapshot()
        var event = pointerRecord(
            kind: snapshot.dragKind,
            time: time,
            x: snapshot.cursorX + dx,
            y: snapshot.cursorY + dy,
            dispatch: dispatch)
        event.data0 = dx.bitPattern
        event.data1 = dy.bitPattern
        event.data2 = dx.bitPattern
        event.data3 = dy.bitPattern
        _ = dispatch.dispatch(event, location: .annotatedSession)
    }

    func motionAbsolute(
        _ request: WaylandRequest<ZwlrVirtualPointerV1Server>,
        time: UInt32,
        x: UInt32,
        y: UInt32,
        x_extent: UInt32,
        y_extent: UInt32
    ) {
        guard x_extent > 0, y_extent > 0,
            x <= x_extent, y <= y_extent,
            let dispatch = manager.input
        else { return }
        let bounds = absoluteBounds(dispatch: dispatch)
        let width = max(0, bounds.maxX - bounds.minX)
        let height = max(0, bounds.maxY - bounds.minY)
        let destinationX = bounds.minX + width * Double(x) / Double(x_extent)
        let destinationY = bounds.minY + height * Double(y) / Double(y_extent)
        let dx = destinationX - dispatch.cursorX
        let dy = destinationY - dispatch.cursorY
        var event = pointerRecord(
            kind: dispatch.currentSnapshot().dragKind,
            time: time,
            x: destinationX,
            y: destinationY,
            dispatch: dispatch)
        event.data0 = dx.bitPattern
        event.data1 = dy.bitPattern
        event.data2 = dx.bitPattern
        event.data3 = dy.bitPattern
        _ = dispatch.dispatch(event, location: .annotatedSession)
    }

    func button(
        _ request: WaylandRequest<ZwlrVirtualPointerV1Server>,
        time: UInt32,
        button: UInt32,
        state: WlPointerButtonState
    ) {
        guard state.rawValue <= 1 else { return }
        let pressed = state.rawValue == 1
        // Only the seat's own transitions reach clients: a button another
        // pointer already holds is not pressed again.
        guard let device, let input = manager.input,
            input.inputBoundary.button(button, pressed: pressed, from: device)
        else { return }
        dispatchButton(button, pressed: pressed, time: time)
    }

    func axis(
        _ request: WaylandRequest<ZwlrVirtualPointerV1Server>,
        time: UInt32,
        axis: WlPointerAxis,
        value: Double
    ) {
        guard value.isFinite else { return }
        dispatchAxis(request, time: time, axis: axis, value: value, discrete: 0)
    }

    func axisDiscrete(
        _ request: WaylandRequest<ZwlrVirtualPointerV1Server>,
        time: UInt32,
        axis: WlPointerAxis,
        value: Double,
        discrete: Int32
    ) {
        guard value.isFinite else { return }
        dispatchAxis(
            request, time: time, axis: axis, value: value,
            discrete: discrete.multipliedReportingOverflow(by: 120).partialValue)
    }

    func axisStop(
        _ request: WaylandRequest<ZwlrVirtualPointerV1Server>,
        time: UInt32,
        axis: WlPointerAxis
    ) {
        dispatchAxis(request, time: time, axis: axis, value: 0, discrete: 0)
    }

    func axisSource(
        _ request: WaylandRequest<ZwlrVirtualPointerV1Server>,
        axis_source: WlPointerAxisSource
    ) {
        guard axis_source.rawValue <= 3 else {
            request.postError(.invalidAxisSource, message: "invalid virtual-pointer axis source")
            return
        }
        currentAxisSource = axis_source.rawValue
    }

    func frame(_ request: WaylandRequest<ZwlrVirtualPointerV1Server>) {
        manager.input?.deliverPointerFrame()
    }

    func destroy(_ request: WaylandRequest<ZwlrVirtualPointerV1Server>) {
        retire()
        request.destroy()
    }

    private func dispatchAxis(
        _ request: WaylandRequest<ZwlrVirtualPointerV1Server>,
        time: UInt32,
        axis: WlPointerAxis,
        value: Double,
        discrete: Int32
    ) {
        guard axis.rawValue <= 1 else {
            request.postError(.invalidAxis, message: "invalid virtual-pointer axis")
            return
        }
        guard let dispatch = manager.input else { return }
        var event = pointerRecord(
            kind: .scrollWheel,
            time: time,
            x: dispatch.cursorX,
            y: dispatch.cursorY,
            dispatch: dispatch)
        event.data0 = value.bitPattern
        event.data1 = UInt64(UInt32(bitPattern: discrete))
        event.data2 = UInt64(axis.rawValue)
        event.data3 = UInt64(currentAxisSource)
        _ = dispatch.dispatch(event, location: .annotatedSession)
    }

    private func dispatchButton(_ button: UInt32, pressed: Bool, time: UInt32) {
        guard let dispatch = manager.input else { return }
        let kind: WireEventKind
        switch button {
        case btnLeft: kind = pressed ? .leftMouseDown : .leftMouseUp
        case btnRight: kind = pressed ? .rightMouseDown : .rightMouseUp
        default: kind = pressed ? .otherMouseDown : .otherMouseUp
        }
        var event = pointerRecord(
            kind: kind,
            time: time,
            x: dispatch.cursorX,
            y: dispatch.cursorY,
            dispatch: dispatch)
        event.data0 = UInt64(button)
        event.data1 = 1
        _ = dispatch.dispatch(event, location: .annotatedSession)
    }

    private func pointerRecord(
        kind: WireEventKind,
        time: UInt32,
        x: Double,
        y: Double,
        dispatch: InputDispatch
    ) -> WireEventRecord {
        WireEventRecord(
            kind: kind,
            flags: dispatch.streamFlags,
            timestampNs: UInt64(time) * 1_000_000,
            x: x,
            y: y)
    }

    private func absoluteBounds(dispatch: InputDispatch) -> WirePointerBounds {
        guard let output else { return dispatch.pointerBounds() }
        let rect = output.logicalRect
        return WirePointerBounds(
            minX: Double(rect.x),
            minY: Double(rect.y),
            maxX: Double(rect.x + max(1, rect.width) - 1),
            maxY: Double(rect.y + max(1, rect.height) - 1))
    }

    /// Release the buttons only this pointer held, and leave the seat.
    private func retire() {
        guard let device else { return }
        self.device = nil
        guard let release = manager.input?.inputBoundary.remove(device) else { return }
        let now = UInt32(truncatingIfNeeded: InputDispatch.monotonicNowNs() / 1_000_000)
        for button in release.buttons {
            dispatchButton(button, pressed: false, time: now)
        }
    }
}
