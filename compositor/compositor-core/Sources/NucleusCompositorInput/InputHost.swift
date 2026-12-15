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
package import NucleusCompositorServerTypes
package import NucleusConfig

/// The host owns native device lifetimes. Only values and ordered session
/// transitions cross into the interaction router.
@MainActor
package protocol InputRouting: AnyObject {
    func resumeSession() -> Bool
    func pauseSession() -> Bool
    func invalidateSerials()
    func resetSessionState()
    func sessionActivated()
    func sessionDeactivated()
    func publishKeymap()
    func updateKeyboardRepeat(_ keyboard: KeyboardConfig)
    func currentSnapshot() -> InputStreamSnapshot
    func scale(at snapshot: InputStreamSnapshot) -> Double
    func touchSpace() -> TouchCoordinateSpace?
    func tabletCoordinateSpace() -> TabletCoordinateSpace?
    func dispatch(_ gesture: NormalizedGestureEvent)
    func dispatchHID(_ record: WireEventRecord) -> Bool
    func deliverPointerFrame()
    func addTablet(_ descriptor: TabletDeviceDescriptor)
    func addPad(_ descriptor: TabletPadDescriptor)
    func handle(_ event: NormalizedTabletEvent)
    func removeDevice(_ id: TabletDeviceID)
    func cancelTablets()
    func updateCapabilities(pointer: Bool, keyboard: Bool, touch: Bool)
}

@MainActor
package final class InputHost {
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
    let dispatch: any InputRouting
    private var libinput: LibinputBackend?
    /// DRM connector-hotplug monitor over libinput's udev context. Released before
    /// the backend that owns that context (udev refcounting makes the order safe).
    private var drmHotplug: UdevMonitor?
    private var devices: [NormalizedGestureDeviceID: DeviceRecord] = [:]
    private var gestureNormalizer = GestureSequenceNormalizer()
    private var tabletNormalizer = TabletSequenceNormalizer()
    private var advertisedCapabilities = DeviceCapabilities()
    package private(set) var active = false
    /// Settings applied to every device on arrival and on reload. Defaults hold
    /// until the composition root loads a configuration file.
    private var inputConfiguration = InputConfig.defaults

    package var deviceOperations: SeatDeviceOperations { SeatDeviceOperations(seat: seat) }

    private init(
        seat: SeatSession,
        seatName: String,
        dispatch: any InputRouting,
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
    package static func open(
        seatName: String, dispatch: any InputRouting, configuration: InputConfig = .defaults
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
    package func waitForActivation() {
        guard seat.dispatch(timeoutMs: 0) >= 0 else { return }
        var spins = 0
        while !active && spins < 1000 {
            if seat.dispatch(timeoutMs: 1000) < 0 { break }
            spins += 1
        }
    }

    private func handleSeatEnable() {
        active = true
        if !dispatch.resumeSession() {
            active = false
            return
        }
        // Modifier keys, focus, or implicit grabs may have changed on the other VT.
        dispatch.invalidateSerials()
        cancelGestureSequences()
        cancelTabletSequences()
        dispatch.resetSessionState()
        dispatch.sessionActivated()
        // Resuming re-adds every device into libinput's queue. Nothing makes
        // its descriptor readable for events already queued, so drain them
        // now; otherwise the devices arrive with the next input event.
        libinput?.resume()
        drainLibinput()
    }

    private func handleSeatDisable() -> Bool {
        active = false
        dispatch.invalidateSerials()
        cancelGestureSequences()
        cancelTabletSequences()
        dispatch.resetSessionState()
        dispatch.sessionDeactivated()
        let canAcknowledge = dispatch.pauseSession()
        libinput?.suspend()
        return canAcknowledge
    }

    package func completeSessionPause() {
        seat.completeDisableAcknowledgement()
    }

    /// Create the libinput context (its device opens mediated through the seat) and
    /// publish the keymap to the router seat. Returns false on libinput failure.
    package func startLibinput() -> Bool {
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
    package func updateInputConfiguration(_ configuration: InputConfig) {
        inputConfiguration = configuration
        for record in devices.values {
            unsafe InputDeviceConfiguration.apply(
                configuration, to: record.device)
        }
        dispatch.updateKeyboardRepeat(configuration.keyboard)
    }

    /// The rule set the keymap should be compiled from. Read at bring-up, where
    /// a fresh keymap costs nothing because no client is bound yet.
    package nonisolated static func xkbRules(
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

    package var seatFd: Int32 { seat.fd }
    package var libinputFd: Int32 { libinput?.fd ?? -1 }
    package var drmHotplugFd: Int32 { drmHotplug?.fd ?? -1 }

    package func dispatchSeat() { seat.dispatch() }

    /// Drain queued DRM udev hotplug events; returns true if any DRM event was
    /// seen so the caller re-enumerates outputs. Draining stops the fd signalling
    /// readable until the next event.
    package func drainDrmHotplug() -> Bool {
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
    package func drainLibinput() {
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
                event, coordinateSpace: dispatch.tabletCoordinateSpace())
            {
                let events = tabletNormalizer.normalize(sample)
                unsafe libinput_event_destroy(event)
                events.forEach { dispatch.handle($0) }
                continue
            }
            let snapshot = dispatch.currentSnapshot()
            let scale = dispatch.scale(at: snapshot)
            let touchSpace = dispatch.touchSpace()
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
                dispatch.addTablet(tabletDescriptor)
            }
            if devices[key]?.capabilities.tabletPad == true {
                dispatch.addPad(
                    unsafe InputTabletNormalize.padDescriptor(device))
            }
        } else {
            if let cancellation = gestureNormalizer.deviceRemoved(key) {
                dispatch.dispatch(cancellation)
            }
            let tabletID = TabletDeviceID(rawValue: key.rawValue)
            tabletNormalizer.deviceRemoved(tabletID).forEach {
                dispatch.handle($0)
            }
            dispatch.removeDevice(tabletID)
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
        dispatch.updateCapabilities(
            pointer: next.pointer, keyboard: next.keyboard, touch: next.touch)
        return true
    }

    fileprivate func cancelGestureSequences() {
        gestureNormalizer.cancelAll().forEach { dispatch.dispatch($0) }
    }

    fileprivate func cancelTabletSequences() {
        tabletNormalizer.cancelAll().forEach { dispatch.handle($0) }
        dispatch.cancelTablets()
    }

    // Seat-mediated device opens for the DRM backend.
    package func switchSession(to vt: Int32) { seat.switchSession(to: vt) }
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
