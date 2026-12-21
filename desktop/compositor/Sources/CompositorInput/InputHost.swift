// InputHost — the Swift owner of the compositor's input devices: the libseat
// session and the libinput context. Its source acquires each device event as
// an owned record, and its seat input interprets the records, a bounded
// number each turn, into the router's InputDispatch, which owns the keymap and
// routing without needing a seat. It is the input analog of XwaylandHost: the
// bring-up + reactor loop drive it through ordinary Swift calls, and the
// reactor loop borrows its seat for DRM-primary opens.
//
// Single-threaded on the compositor main actor; the loop handlers run on that
// thread, so callback thunks assume isolation. The libinput restricted opens go
// through the seat; the DRM connector-hotplug udev monitor is Swift-owned too,
// sharing libinput's udev context (the reactor borrows its fd and drives the drain).

import NucleusDiagnostics
import Glibc
import CompositorInputC
package import CompositorServerTypes
package import NucleusConfig

/// The host owns native device lifetimes. Only values and ordered session
/// transitions cross into the interaction router.
@MainActor
package protocol InputRouting: AnyObject {
    /// The seat's account of what each of its devices holds, which its
    /// physical and virtual input share.
    var inputBoundary: SeatInputBoundary { get }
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
    let seat: SeatSession
    /// The udev seat whose input devices libinput takes.
    let seatName: String
    let dispatch: any InputRouting
    /// The seat's libinput events, as owned records.
    private var source: InputSource?
    private let seatInput: SeatInput
    /// DRM connector-hotplug monitor over libinput's udev context. Released before
    /// the source that owns that context (udev refcounting makes the order safe).
    private var drmHotplug: UdevMonitor?
    package private(set) var active = false
    /// Settings applied to every device on arrival and on reload. Defaults hold
    /// until the composition root loads a configuration file.
    private var inputConfiguration = InputConfig.defaults

    package var deviceOperations: SeatDeviceOperations { SeatDeviceOperations(seat: seat) }

    private init(
        seat: SeatSession,
        seatName: String,
        dispatch: any InputRouting,
        configuration: InputConfig,
        limits: InputServiceLimits
    ) {
        self.seat = seat
        self.seatName = seatName
        self.dispatch = dispatch
        self.inputConfiguration = configuration
        seatInput = SeatInput(routing: dispatch, limits: limits)
    }

    /// Open the libseat session feeding `dispatch`, for the udev seat
    /// `seatName`. The session is not active until libseat fires enable;
    /// `waitForActivation` pumps the FD until it does. Returns nil if no
    /// libseat backend is available.
    package static func open(
        seatName: String, dispatch: any InputRouting, configuration: InputConfig = .defaults,
        limits: InputServiceLimits = .standard
    ) -> InputHost? {
        guard let seat = SeatSession.open() else { return nil }
        let inputHost = InputHost(
            seat: seat, seatName: seatName, dispatch: dispatch, configuration: configuration,
            limits: limits)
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
        seatInput.forgetDevices()
        dispatch.resetSessionState()
        dispatch.sessionActivated()
        // Resuming adds every device again into libinput's queue, which
        // `inputWaits` reports: nothing makes the descriptor readable for
        // events already queued.
        source?.resume()
    }

    private func handleSeatDisable() -> Bool {
        active = false
        dispatch.invalidateSerials()
        seatInput.forgetDevices()
        dispatch.resetSessionState()
        dispatch.sessionDeactivated()
        let canAcknowledge = dispatch.pauseSession()
        source?.suspend()
        return canAcknowledge
    }

    package func completeSessionPause() {
        seat.completeDisableAcknowledgement()
    }

    /// Create the libinput context (its device opens mediated through the seat) and
    /// publish the keymap to the router seat. Returns false on libinput failure.
    package func startLibinput() -> Bool {
        guard let li = LibinputBackend.create(seat: seat, seatName: seatName) else { return false }
        source = InputSource(backend: li, configuration: inputConfiguration)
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
        source?.configure(configuration)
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

    package var seatFd: Int32 { seat.fd }
    package var libinputFd: Int32 { source?.fileDescriptor ?? -1 }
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

    /// Read what the devices reported, when libinput's descriptor is readable.
    package func readInput() { source?.read() }

    /// Interpret up to a turn's input, applying any exit or VT switch it
    /// asks for. Returns whether input still waits for another turn.
    package func serveInput() -> Bool {
        guard let source else { return false }
        return seatInput.serve(source)
    }

    /// Whether input waits that the next turn should serve without waiting
    /// for the descriptor: records left over, or events libinput read or
    /// added itself, as it adds every device when the session resumes.
    package var inputWaits: Bool {
        seatInput.holdsRecords || source?.holdsEvents == true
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
