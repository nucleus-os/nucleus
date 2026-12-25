package import CompositorInput
package import CompositorServerTypes
package import NucleusConfig
internal import CompositorServer

extension InputDispatch: InputRouting {
    func resumeSession() -> Bool { server.sessionControl?.sessionResume() ?? true }
    func pauseSession() -> Bool {
        // Nobody to wait for, so the pause is complete.
        guard let control = server.sessionControl else { return true }
        control.sessionPause()
        return false
    }
    func invalidateSerials() { graph.seat.invalidateSerialsForSessionTransition() }
    func sessionActivated() { graph.seatDriver.sessionActivated() }
    func sessionDeactivated() { graph.seatDriver.sessionDeactivated() }
    func updateCapabilities(pointer: Bool, keyboard: Bool, touch: Bool) {
        graph.seat.updateCapabilities(pointer: pointer, keyboard: keyboard, touch: touch)
    }
    func addTablet(_ descriptor: TabletDeviceDescriptor) { graph.tablet.addTablet(descriptor) }
    func addPad(_ descriptor: TabletPadDescriptor) { graph.tablet.addPad(descriptor) }
    func handle(_ event: NormalizedTabletEvent) {
        if case .tip(_, _, _, down: true, let axes) = event, let x = axes.x, let y = axes.y,
            !lockActive()
        {
            focusAndRaiseWindow(under: graph.hitTester.hitTest(sx: x, sy: y).surfaceId)
        }
        graph.tablet.handle(event)
    }
    func removeDevice(_ id: TabletDeviceID) { graph.tablet.removeDevice(id) }
    func cancelTablets() { graph.tablet.cancelAll() }
    func touchSpace(output: String?) -> TouchCoordinateSpace? {
        let displays = server.layout.displays
        let named = [touchOutput, output ?? ""].lazy.compactMap { name in
            displays.first { !name.isEmpty && $0.state.name == name }
        }
        return (named.first ?? displays.first).map {
            TouchCoordinateSpace(
                x: $0.logicalRect.x, y: $0.logicalRect.y,
                width: $0.state.wholePointSize.width,
                height: $0.state.wholePointSize.height)
        }
    }

    func tabletCoordinateSpace() -> TabletCoordinateSpace? {
        let displays = server.layout.displays
        guard let first = displays.first else { return nil }
        var minX = first.logicalRect.x
        var minY = first.logicalRect.y
        var maxX = first.logicalRect.x + first.logicalRect.width
        var maxY = first.logicalRect.y + first.logicalRect.height
        for display in displays.dropFirst() {
            minX = min(minX, display.logicalRect.x)
            minY = min(minY, display.logicalRect.y)
            maxX = max(maxX, display.logicalRect.x + display.logicalRect.width)
            maxY = max(maxY, display.logicalRect.y + display.logicalRect.height)
        }
        return TabletCoordinateSpace(
            x: minX, y: minY,
            width: UInt32(max(1, (maxX - minX).rounded())),
            height: UInt32(max(1, (maxY - minY).rounded())))
    }
}

extension WaylandRuntime {
    /// Open the seat and compile the keymap under a configuration.
    ///
    /// The configuration arrives here rather than being applied afterwards
    /// because the xkb rule set is an input to keymap compilation, and the
    /// keymap is built exactly once, before any client can bind a keyboard.
    /// Open the udev seat `seatName` and wait until it is active: libinput
    /// takes that seat's input devices, and display devices open through it.
    /// `limits` bound the input queue and what each turn of the loop serves.
    /// `onLidChanged` hears whether a lid of the seat is closed change.
    package func openSeat(
        _ seatName: String, configuration: InputConfig = .defaults,
        limits: InputServiceLimits = .standard,
        onLidChanged: (@MainActor (Bool) -> Void)? = nil
    ) -> Bool {
        guard host.input != nil || configureInput(configuration),
            let dispatch = host.input,
            let inputHost = InputHost.open(
                seatName: seatName, dispatch: dispatch, configuration: configuration,
                limits: limits)
        else { return false }
        inputHost.onLidChanged = onLidChanged
        host.attach(inputHost: inputHost)
        inputHost.waitForActivation()
        return inputHost.active
    }

    /// Compile the keymap under `configuration` and start routing input,
    /// with or without a seat: every input source feeds the routing this
    /// creates. Returns false when the keymap does not compile.
    package func configureInput(_ configuration: InputConfig = .defaults) -> Bool {
        guard host.input == nil else { return true }
        guard let xkb = XkbKeyboard(rules: InputHost.xkbRules(for: configuration)) else {
            return false
        }
        let dispatch = InputDispatch(xkb: xkb, graph: host.runtime)
        dispatch.updateKeyboardRepeat(configuration.keyboard)
        dispatch.touchOutput = configuration.touch.mapToOutput
        host.attach(input: dispatch)
        host.server.inputControl = dispatch
        dispatch.publishKeymap()
        return true
    }

    /// Adopt a configuration after bring-up, applying it to connected devices.
    package func updateInputConfiguration(_ configuration: InputConfig) {
        host.input?.touchOutput = configuration.touch.mapToOutput
        if let inputHost = host.inputHost {
            inputHost.updateInputConfiguration(configuration)
        } else {
            host.input?.updateKeyboardRepeat(configuration.keyboard)
        }
    }

    /// Advertise the devices a session without libinput feeds itself, as
    /// libinput's inventory would: the seat's pointer, keyboard, and touch.
    package func declareVirtualDevices(pointer: Bool, keyboard: Bool, touch: Bool) {
        host.runtime.seat.updateCapabilities(pointer: pointer, keyboard: keyboard, touch: touch)
    }

    /// Run a trackpad gesture as libinput's normalizer reports one.
    package func dispatchGesture(_ event: NormalizedGestureEvent) {
        host.input?.dispatch(event)
    }

    /// Add a pen tablet a session without libinput feeds itself.
    package func addTablet(_ descriptor: TabletDeviceDescriptor) {
        host.runtime.tablet.addTablet(descriptor)
    }

    /// Run a tablet tool's event as libinput's normalizer reports one.
    package func dispatchTablet(_ event: NormalizedTabletEvent) {
        host.runtime.tablet.handle(event)
    }

    package func startLibinput() -> Bool { host.inputHost?.startLibinput() ?? false }
    package func publishKeymap() { host.input?.publishKeymap() }
    package var seatFileDescriptor: Int32 { host.inputHost?.seatFd ?? -1 }
    package var libinputFileDescriptor: Int32 { host.inputHost?.libinputFd ?? -1 }
    package func dispatchSeat() { host.inputHost?.dispatchSeat() }
    /// Read what the input devices reported, when their descriptor is readable.
    package func readInput() { host.inputHost?.readInput() }
    /// Interpret up to a turn's input. Returns whether input still waits.
    package func serveInput() -> Bool { host.inputHost?.serveInput() ?? false }
    /// Whether input waits that the next turn serves without waiting for the
    /// input descriptor.
    package var inputWaits: Bool { host.inputHost?.inputWaits ?? false }

    /// The seat's device operations, for a DRM node opened through it. Nil
    /// until the seat opens.
    package var seatDeviceOperations: SeatDeviceOperations? {
        host.inputHost?.deviceOperations
    }

    /// Ask the seat for the session on virtual terminal `vt`.
    package func switchSession(to vt: Int32) {
        host.inputHost?.switchSession(to: vt)
    }

    package func completeSessionPause() {
        host.inputHost?.completeSessionPause()
    }
}
