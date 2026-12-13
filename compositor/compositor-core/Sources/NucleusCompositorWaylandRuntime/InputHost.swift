// InputHost — the Swift owner of the compositor's input devices: the libseat
// session and the libinput context. It feeds every device event to the router's
// InputDispatch, which owns the keymap and routing without needing a seat.
// It is the input analog of XwaylandHost: the bring-up + reactor loop drive it
// through ordinary Swift calls, and the reactor loop borrows its seat for
// DRM-primary opens.
//
// Single-threaded on the compositor main actor; the loop handlers run on that
// thread, so callback thunks assume isolation. The libinput restricted opens go
// through the seat; the DRM connector-hotplug udev monitor is Swift-owned too,
// sharing libinput's udev context (the reactor borrows its fd and drives the drain).

import NucleusDiagnostics
import Glibc
import NucleusCompositorInputC
internal import NucleusCompositorServer
package import NucleusCompositorServerTypes
package import NucleusConfig

// The composition root owns process exit + VT session lifecycle. The area DAG
// forbids the input host (`.nucleus_compositor_substrate`) from importing the runtime
// (`.nucleus_compositor_runtime`), so it reaches them through the inverted
// runtime server's `sessionControl` seam the root installs at bring-up.

@MainActor
final class InputHost {
    private struct DeviceCapabilities: Equatable {
        var pointer = false
        var keyboard = false
        var touch = false
        var tabletTool = false
        var tabletPad = false

        static func | (lhs: Self, rhs: Self) -> Self {
            Self(
                pointer: lhs.pointer || rhs.pointer,
                keyboard: lhs.keyboard || rhs.keyboard,
                touch: lhs.touch || rhs.touch,
                tabletTool: lhs.tabletTool || rhs.tabletTool,
                tabletPad: lhs.tabletPad || rhs.tabletPad)
        }
    }

    /// One live device: its capabilities, and a retained handle so a
    /// configuration reload can re-apply settings to hardware that is already
    /// connected. libinput hands out no device enumeration, so the only way to
    /// revisit a device later is to have held a reference to it.
    /// `@safe` because the record's whole job is to make the handle's lifetime
    /// an invariant of `InputHost`: it is reffed on the way in, unreffed on
    /// removal and on teardown, and never escapes. Individual uses of the
    /// handle are still marked `unsafe` at their call sites.
    @safe private struct DeviceRecord {
        var capabilities: DeviceCapabilities
        /// Retained with `libinput_device_ref`; released on removal.
        var device: OpaquePointer
    }

    let seat: SeatSession
    /// The udev seat whose input devices libinput takes.
    let seatName: String
    let dispatch: InputDispatch
    private var libinput: LibinputBackend?
    /// DRM connector-hotplug monitor over libinput's udev context. Released before
    /// the backend that owns that context (udev refcounting makes the order safe).
    private var drmHotplug: UdevMonitor?
    private var devices: [NormalizedGestureDeviceID: DeviceRecord] = [:]
    private var gestureNormalizer = GestureSequenceNormalizer()
    private var tabletNormalizer = TabletSequenceNormalizer()
    private var advertisedCapabilities = DeviceCapabilities()
    private(set) var active = false
    /// Settings applied to every device on arrival and on reload. Defaults hold
    /// until the composition root loads a configuration file.
    private var inputConfiguration = InputConfig.defaults

    private var graph: WaylandRouterRuntime { dispatch.graph }
    private var server: NucleusCompositorServer { dispatch.server }

    private init(
        seat: SeatSession,
        seatName: String,
        dispatch: InputDispatch,
        configuration: InputConfig
    ) {
        self.seat = seat
        self.seatName = seatName
        self.dispatch = dispatch
        self.inputConfiguration = configuration
    }

    /// Open the libseat session feeding `dispatch`, for the udev seat
    /// `seatName`. The session is not active until libseat fires enable;
    /// `waitForActivation` pumps the FD until it does. Returns nil if no
    /// libseat backend is available.
    static func open(
        seatName: String, dispatch: InputDispatch, configuration: InputConfig = .defaults
    ) -> InputHost? {
        guard let seat = SeatSession.open() else { return nil }
        let inputHost = InputHost(
            seat: seat, seatName: seatName, dispatch: dispatch, configuration: configuration)
        seat.onEnable = { [weak inputHost] in inputHost?.handleSeatEnable() }
        seat.onDisable = { [weak inputHost] in inputHost?.handleSeatDisable() ?? true }
        return inputHost
    }

    /// Pump the seat FD until the initial enable arrives (libseat activates async).
    /// A backend that enables the seat as it dispatches, with nothing more to
    /// read, is seen without waiting: a wait on its descriptor would last the
    /// whole timeout.
    func waitForActivation() {
        guard seat.dispatch(timeoutMs: 0) >= 0 else { return }
        var spins = 0
        while !active && spins < 1000 {
            if seat.dispatch(timeoutMs: 1000) < 0 { break }
            spins += 1
        }
    }

    private func handleSeatEnable() {
        active = true
        if let sessionControl = server.sessionControl,
            !sessionControl.sessionResume()
        {
            active = false
            return
        }
        // Modifier keys, focus, or implicit grabs may have changed on the other VT.
        graph.seat.invalidateSerialsForSessionTransition()
        cancelGestureSequences()
        cancelTabletSequences()
        dispatch.resetSessionState()
        graph.seatDriver.sessionActivated()
        // Resuming re-adds every device into libinput's queue. Nothing makes
        // its descriptor readable for events already queued, so drain them
        // now; otherwise the devices arrive with the next input event.
        libinput?.resume()
        drainLibinput()
    }

    private func handleSeatDisable() -> Bool {
        active = false
        graph.seat.invalidateSerialsForSessionTransition()
        cancelGestureSequences()
        cancelTabletSequences()
        dispatch.resetSessionState()
        graph.seatDriver.sessionDeactivated()
        let canAcknowledge =
            server.sessionControl?.sessionPause()
            ?? true
        libinput?.suspend()
        return canAcknowledge
    }

    func completeSessionPause() {
        seat.completeDisableAcknowledgement()
    }

    /// Create the libinput context (its device opens mediated through the seat) and
    /// publish the keymap to the router seat. Returns false on libinput failure.
    func startLibinput() -> Bool {
        guard let li = LibinputBackend.create(seat: seat, seatName: seatName) else { return false }
        libinput = li
        // The DRM connector-hotplug monitor shares libinput's udev context (one
        // netlink monitor filtered to the "drm" subsystem). Swift owns it now; the
        // reactor borrows its fd and drives `drainDrmHotplug` on readiness.
        drmHotplug = unsafe UdevMonitor(udev: li.udevContext, subsystem: "drm")
        dispatch.publishKeymap()
        return true
    }

    /// Adopt a new input configuration.
    ///
    /// Applies to every device already connected, not only to ones that arrive
    /// afterwards — a reload that only affected future hardware would look like
    /// it had silently failed. Key repeat goes to the seat, which rebroadcasts
    /// it to bound keyboards.
    ///
    /// The xkb rule set is deliberately *not* recompiled here. A new keymap
    /// invalidates every client's key state, so it belongs with the session
    /// transition path that already resets modifiers and grabs, not in the
    /// middle of a settings reload.
    func updateInputConfiguration(_ configuration: InputConfig) {
        inputConfiguration = configuration
        for record in devices.values {
            unsafe InputDeviceConfiguration.apply(
                configuration, to: record.device)
        }
        dispatch.updateKeyboardRepeat(configuration.keyboard)
    }

    /// The rule set the keymap should be compiled from. Read at bring-up, where
    /// a fresh keymap costs nothing because no client is bound yet.
    nonisolated static func xkbRules(
        for configuration: InputConfig
    ) -> XkbRules {
        let xkb = configuration.keyboard.xkb
        return XkbRules(
            rules: xkb.rules,
            model: xkb.model,
            layout: xkb.layout,
            variant: xkb.variant,
            options: xkb.options)
    }

    isolated deinit {
        // libinput devices are retained so a reload can revisit them; release
        // them with the host that holds them.
        for record in devices.values {
            _ = unsafe libinput_device_unref(record.device)
        }
    }

    var seatFd: Int32 { seat.fd }
    var libinputFd: Int32 { libinput?.fd ?? -1 }
    var drmHotplugFd: Int32 { drmHotplug?.fd ?? -1 }

    func dispatchSeat() { seat.dispatch() }

    /// Drain queued DRM udev hotplug events; returns true if any DRM event was
    /// seen so the caller re-enumerates outputs. Draining stops the fd signalling
    /// readable until the next event.
    func drainDrmHotplug() -> Bool {
        guard let mon = drmHotplug else { return false }
        var sawDrm = false
        while let ev = mon.receive() {
            guard ev.subsystem == "drm" else { continue }
            sawDrm = true
        }
        return sawDrm
    }

    /// Drain the libinput event queue: translate each event to a wire record and run
    /// it through the dispatch, applying any exit / VT-switch the dispatch returns.
    func drainLibinput() {
        guard let li = libinput else { return }
        li.dispatch()
        while let event = unsafe li.nextEvent() {
            if unsafe consumeDeviceLifecycle(event) {
                unsafe libinput_event_destroy(event)
                continue
            }
            if let sample = unsafe InputGestureNormalize.translate(event) {
                let events = gestureNormalizer.normalize(sample)
                unsafe libinput_event_destroy(event)
                events.forEach { dispatch.dispatch($0) }
                continue
            }
            if let sample = unsafe InputTabletNormalize.translate(
                event, coordinateSpace: tabletCoordinateSpace())
            {
                let events = tabletNormalizer.normalize(sample)
                unsafe libinput_event_destroy(event)
                events.forEach { graph.tablet.handle($0) }
                continue
            }
            let snapshot = dispatch.currentSnapshot()
            let scale = server.displayFractionalScaleAt(
                x: snapshot.cursorX, y: snapshot.cursorY)
            let touchSpace = server.layout.displays.first.map {
                TouchCoordinateSpace(
                    x: $0.logicalRect.x, y: $0.logicalRect.y,
                    width: $0.state.wholePointSize.width,
                    height: $0.state.wholePointSize.height)
            }
            let batch = unsafe InputEventNormalize.translate(
                event, snapshot: snapshot, scale: scale, touchSpace: touchSpace)
            unsafe libinput_event_destroy(event)
            for record in batch.records {
                guard dispatch.dispatchHID(record) else { return }
            }
            if batch.needsPointerFrame { dispatch.deliverPointerFrame() }
        }
    }

    /// Consume libinput's device inventory events before normal event
    /// translation. Capabilities are an aggregate of live physical devices, not a
    /// hard-coded promise made by the Wayland seat.
    @unsafe private func consumeDeviceLifecycle(_ event: OpaquePointer) -> Bool {
        let type = unsafe libinput_event_get_type(event)
        guard type == LIBINPUT_EVENT_DEVICE_ADDED || type == LIBINPUT_EVENT_DEVICE_REMOVED,
            let device = unsafe libinput_event_get_device(event)
        else { return false }

        let key = unsafe NormalizedGestureDeviceID(
            rawValue: UInt64(UInt(bitPattern: UnsafeRawPointer(device))))
        if type == LIBINPUT_EVENT_DEVICE_ADDED {
            // Configure before the device is announced, so its first event is
            // already produced under the user's settings.
            unsafe InputDeviceConfiguration.apply(
                inputConfiguration, to: device)
            _ = unsafe libinput_device_ref(device)
            unsafe devices[key] = DeviceRecord(
                capabilities: DeviceCapabilities(
                    pointer: unsafe libinput_device_has_capability(
                        device, LIBINPUT_DEVICE_CAP_POINTER) != 0,
                    keyboard: unsafe libinput_device_has_capability(
                        device, LIBINPUT_DEVICE_CAP_KEYBOARD) != 0,
                    touch: unsafe libinput_device_has_capability(
                        device, LIBINPUT_DEVICE_CAP_TOUCH) != 0,
                    tabletTool: unsafe libinput_device_has_capability(
                        device, LIBINPUT_DEVICE_CAP_TABLET_TOOL) != 0,
                    tabletPad: unsafe libinput_device_has_capability(
                        device, LIBINPUT_DEVICE_CAP_TABLET_PAD) != 0),
                device: device)
            if let record = devices[key] {
                NucleusLogger(subsystem: "input").info(
                    "added \(unsafe String(cString: libinput_device_get_name(device))) "
                        + "keyboard=\(record.capabilities.keyboard) "
                        + "pointer=\(record.capabilities.pointer) touch=\(record.capabilities.touch)"
                )
            }
            let tabletDescriptor = unsafe InputTabletNormalize.deviceDescriptor(device)
            if devices[key]?.capabilities.tabletTool == true {
                graph.tablet.addTablet(tabletDescriptor)
            }
            if devices[key]?.capabilities.tabletPad == true {
                graph.tablet.addPad(
                    unsafe InputTabletNormalize.padDescriptor(device))
            }
        } else {
            if let cancellation = gestureNormalizer.deviceRemoved(key) {
                dispatch.dispatch(cancellation)
            }
            let tabletID = TabletDeviceID(rawValue: key.rawValue)
            tabletNormalizer.deviceRemoved(tabletID).forEach {
                graph.tablet.handle($0)
            }
            graph.tablet.removeDevice(tabletID)
            if let record = devices.removeValue(forKey: key) {
                _ = unsafe libinput_device_unref(record.device)
            }
        }

        let next = devices.values.reduce(DeviceCapabilities()) {
            $0 | $1.capabilities
        }
        guard next != advertisedCapabilities else { return true }
        if (advertisedCapabilities.pointer && !next.pointer)
            || (advertisedCapabilities.keyboard && !next.keyboard)
            || (advertisedCapabilities.touch && !next.touch)
        {
            // Clear focus, implicit grabs, pressed keys, and active touches before
            // withdrawing the corresponding capability.
            dispatch.resetSessionState()
        }
        advertisedCapabilities = next
        graph.seat.updateCapabilities(
            pointer: next.pointer, keyboard: next.keyboard, touch: next.touch)
        return true
    }

    fileprivate func cancelGestureSequences() {
        gestureNormalizer.cancelAll().forEach { dispatch.dispatch($0) }
    }

    fileprivate func cancelTabletSequences() {
        tabletNormalizer.cancelAll().forEach { graph.tablet.handle($0) }
        graph.tablet.cancelAll()
    }

    private func tabletCoordinateSpace() -> TabletCoordinateSpace? {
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

    // Seat-mediated device opens for the DRM backend.
    func switchSession(to vt: Int32) { seat.switchSession(to: vt) }
}

/// Opens and closes devices through the libseat session. It retains the
/// session, so a device opened through it closes through the seat even after
/// the input host that opened the seat is released.
@MainActor
package struct SeatDeviceOperations {
    fileprivate let seat: SeatSession

    package func open(_ path: UnsafePointer<CChar>) -> Int32 {
        unsafe seat.openDevice(path: path)
    }

    package func close(_ fileDescriptor: Int32) {
        seat.closeDevice(fd: fileDescriptor)
    }
}

// MARK: - composition-root lifecycle

extension WaylandRuntime {
    /// Open the seat and compile the keymap under a configuration.
    ///
    /// The configuration arrives here rather than being applied afterwards
    /// because the xkb rule set is an input to keymap compilation, and the
    /// keymap is built exactly once, before any client can bind a keyboard.
    /// Open the udev seat `seatName` and wait until it is active: libinput
    /// takes that seat's input devices, and display devices open through it.
    package func openSeat(_ seatName: String, configuration: InputConfig = .defaults) -> Bool {
        guard host.input != nil || configureInput(configuration),
            let dispatch = host.input,
            let inputHost = InputHost.open(
                seatName: seatName, dispatch: dispatch, configuration: configuration)
        else { return false }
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
        host.attach(input: dispatch)
        host.server.inputControl = dispatch
        dispatch.publishKeymap()
        return true
    }

    /// Adopt a configuration after bring-up, applying it to connected devices.
    package func updateInputConfiguration(_ configuration: InputConfig) {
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
    package var drmHotplugFileDescriptor: Int32 { host.inputHost?.drmHotplugFd ?? -1 }
    package func drainDrmHotplug() -> Bool { host.inputHost?.drainDrmHotplug() ?? false }
    package func drainLibinput() { host.inputHost?.drainLibinput() }

    /// The seat's device operations, for a DRM node opened through it. Nil
    /// until the seat opens.
    package var seatDeviceOperations: SeatDeviceOperations? {
        host.inputHost.map { SeatDeviceOperations(seat: $0.seat) }
    }

    package func completeSessionPause() {
        host.inputHost?.completeSessionPause()
    }
}
