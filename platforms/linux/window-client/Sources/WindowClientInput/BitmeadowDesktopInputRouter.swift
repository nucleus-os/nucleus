package import BitmeadowAnimation
import BitmeadowApplicationEvents
package import BitmeadowUI
package import BitmeadowWindowClientWayland

/// Adapts role-neutral application input into BitmeadowUI events and dispatches
/// each into the scene of the window its surface presents: the shell's one
/// scene, or an application's scene per window.
///
/// `BitmeadowWindowClientWayland` resolves native Wayland/evdev values without importing
/// the UI framework. This desktop adapter is the only layer that knows the
/// BitmeadowUI responder model.
@MainActor
package final class BitmeadowDesktopInputRouter: BitmeadowDesktopSeatDelegate, ApplicationEventSink
{
    package var onSurfaceWillUnregister: (@MainActor (_ surfaceID: UInt) -> Void)?
    /// Optional so the router can exist before — or without — a live seat. A
    /// seat comes from a real Wayland connection; the translation and routing do
    /// not depend on having one.
    private var seat: BitmeadowDesktopSeat?
    private var textInput: BitmeadowDesktopTextInput?
    /// Surfaces the router owns, mapped to the window each one presents. Events
    /// for anything else are ignored rather than misrouted.
    private var windowsBySurface: [UInt: Window] = [:]

    /// The most recent pointer position, so a button event — which carries no
    /// coordinates of its own in `wl_pointer` — lands where the pointer is.
    private var pointerLocation = Point(x: 0, y: 0)

    package init(
        seat: BitmeadowDesktopSeat?,
        client: BitmeadowDesktopConnection? = nil
    ) {
        self.seat = seat
        if let seat, let client {
            self.textInput = BitmeadowDesktopTextInput(
                client: client,
                seat: seat.protocolSeat
            )
        } else {
            self.textInput = nil
        }
        seat?.delegate = self
    }

    /// Rebind seat-scoped input protocols after registry replacement while
    /// preserving the scene and every surface-to-window association.
    package func replaceSeat(
        _ replacement: BitmeadowDesktopSeat?,
        client: BitmeadowDesktopConnection
    ) {
        seat?.delegate = nil
        textInput?.close()
        seat = replacement
        textInput = replacement.flatMap {
            BitmeadowDesktopTextInput(client: client, seat: $0.protocolSeat)
        }
        replacement?.delegate = self
        for window in windowsBySurface.values {
            window.installTextInputAdapter(textInput)
        }
    }

    /// Associate a `wl_surface` with the window that draws it.
    package func register(window: Window, forSurface surfaceID: UInt) {
        if let replaced = windowsBySurface[surfaceID], replaced !== window {
            replaced.installTextInputAdapter(nil)
            replaced.setSurfaceAssociation(nil)
        }
        windowsBySurface[surfaceID] = window
        window.installTextInputAdapter(textInput)
        if surfaceID != 0 {
            window.setSurfaceAssociation(
                WindowSurfaceAssociation(
                    surfaceID: PresentationSurfaceID(rawValue: UInt64(surfaceID))
                ))
        }
    }

    package func unregister(surfaceID: UInt) {
        onSurfaceWillUnregister?(surfaceID)
        let window = windowsBySurface.removeValue(forKey: surfaceID)
        window?.installTextInputAdapter(nil)
        if window?.surfaceAssociation?.surfaceID.rawValue == UInt64(surfaceID) {
            window?.setSurfaceAssociation(nil)
        }
    }

    /// Resolve one Wayland surface-local drag coordinate into the retained
    /// scene. Unknown or detached surfaces are rejected at this boundary.
    package func dragDestination(
        forSurface surfaceID: UInt,
        location: Point
    ) -> (scene: WindowScene, sceneLocation: Point)? {
        guard let scene = windowsBySurface[surfaceID]?.windowScene else { return nil }
        return (scene, rebased(location, forSurface: surfaceID))
    }

    /// Emit any key repeats now due. Driven from the host's event loop, which
    /// folds `nanosecondsUntilNextRepeat` into its poll timeout so repeats are
    /// not quantized to the frame rate.
    package func advanceKeyRepeat(nowNs: UInt64) {
        seat?.advanceKeyRepeat(nowNs: nowNs)
    }

    package func nanosecondsUntilNextRepeat(nowNs: UInt64) -> UInt64? {
        seat?.nanosecondsUntilNextRepeat(nowNs: nowNs)
    }

    // MARK: - BitmeadowDesktopSeatDelegate

    package func seat(_ seat: BitmeadowDesktopSeat, didProduce event: ApplicationInputEvent) {
        receive(event)
    }

    package func receive(_ event: ApplicationInputEvent) {
        deliver(event)
    }

    /// Route one input record. The delegate callback funnels here, and so does
    /// anything driving the router without a live seat.
    package func deliver(_ event: ApplicationInputEvent) {
        let surfaceID = UInt(event.surfaceID?.rawValue ?? 0)
        let window = windowsBySurface[surfaceID]
        guard let scene = window?.windowScene else { return }
        scene.scrollGestureOwner = self
        switch event.kind {
        case .keyboardEnter:
            // Keyboard focus arriving at a surface makes its window the key
            // window; without this no first responder would ever receive keys.
            if let window { scene.makeKey(window) }
        case .keyboardLeave:
            scene.resignKey()
        case .pointerLeave, .tabletToolLeave:
            scene.cancelInputSequences()
            // Nothing is under the pointer any more, so any tracked view must be
            // told it was exited.
            scene.receiveInput(
                Event(
                    type: .pointerExited,
                    location: pointerLocation,
                    timestampNanoseconds: event.timestampNanoseconds))
        default:
            for var nucleon in Self.nucleonEvents(event, lastLocation: pointerLocation) {
                if nucleon.isPointerEvent {
                    // Wayland reports positions surface-local, but the scene
                    // hit-tests in its own logical space, where a window may
                    // sit at any origin. Rebase, or every hit test misses by
                    // the window's origin.
                    nucleon.location = rebased(nucleon.location, forSurface: surfaceID)
                    if nucleon.pointerTool != .finger { pointerLocation = nucleon.location }
                }
                scene.receiveInput(nucleon)
            }
        }
    }

    /// Surface-local to scene-logical, using the registered window's origin.
    /// An unregistered surface is left alone: there is no window to rebase onto.
    private func rebased(
        _ location: Point,
        forSurface surfaceID: UInt
    ) -> Point {
        guard let window = windowsBySurface[surfaceID], let scene = window.windowScene else {
            return location
        }
        let inWindow =
            window.surfaceAssociation?.transform.windowPoint(
                fromSurface: location
            ) ?? location
        return scene.scenePoint(inWindow, in: window)
    }

    // MARK: - Translation

    /// The framework events one Wayland record becomes: none when it carries
    /// nothing the framework models, and for a pinch its change of scale and
    /// of angle, as AppKit reports a pinch's magnify and rotate apart.
    static func nucleonEvents(
        _ event: ApplicationInputEvent, lastLocation: Point
    ) -> [Event] {
        let modifiers = modifierFlags(event.modifiers)
        let deviceID = InputDeviceID(rawValue: event.deviceID.rawValue)
        let sequence = event.sequenceID.rawValue
        let tool = pointerTool(event.pointerTool)
        switch event.kind {
        case .touchDown, .touchMotion, .touchUp, .touchCancel:
            let type: EventType =
                switch event.kind {
                case .touchDown: .touchDown
                case .touchMotion: .touchMoved
                case .touchUp: .touchUp
                default: .touchCancelled
                }
            return [
                Event(
                    type: type, modifierFlags: modifiers, location: event.location,
                    timestampNanoseconds: event.timestampNanoseconds, deviceID: deviceID,
                    sequenceID: .init(rawValue: sequence), pointerTool: .finger)
            ]
        case .tabletToolEnter, .tabletToolMotion, .tabletToolButtonDown, .tabletToolButtonUp:
            let type: EventType =
                switch event.kind {
                case .tabletToolEnter: .pointerEntered
                case .tabletToolButtonDown: .pointerDown
                case .tabletToolButtonUp: .pointerUp
                default: event.activeButtons.isEmpty ? .pointerMoved : .pointerDragged
                }
            return [
                Event(
                    type: type, modifierFlags: modifiers, location: event.location,
                    timestampNanoseconds: event.timestampNanoseconds,
                    button: pointerButton(event.button),
                    activeButtons: pointerButtonMask(event.activeButtons),
                    pressure: event.pressure, pointerTool: tool,
                    clickCount: type == .pointerDown || type == .pointerUp ? 1 : 0)
            ]
        case .pinch:
            let phase = scrollPhase(event.scrollPhase)
            var events: [Event] = []
            if phase != .changed || event.magnification != 0 {
                events.append(
                    Event(
                        type: .magnify, modifierFlags: modifiers, location: event.location,
                        timestampNanoseconds: event.timestampNanoseconds, pointerTool: .finger,
                        scrollPhase: phase, magnification: event.magnification))
            }
            if phase != .changed || event.rotation != 0 {
                events.append(
                    Event(
                        type: .rotate, modifierFlags: modifiers, location: event.location,
                        timestampNanoseconds: event.timestampNanoseconds, pointerTool: .finger,
                        scrollPhase: phase, rotation: event.rotation))
            }
            return events
        default:
            return nucleonEvent(event, lastLocation: lastLocation).map { [$0] } ?? []
        }
    }

    static func pointerTool(_ tool: PointerToolKind) -> PointerTool {
        switch tool {
        case .unknown: .unknown
        case .mouse: .mouse
        case .finger: .finger
        case .stylus: .stylus
        case .eraser: .eraser
        }
    }

    /// Map one pointer or key record onto a framework event, or `nil` when it
    /// carries nothing the framework models.
    static func nucleonEvent(
        _ event: ApplicationInputEvent, lastLocation: Point
    ) -> Event? {
        let modifiers = modifierFlags(event.modifiers)
        // Button events carry no coordinates of their own in `wl_pointer`; the
        // seat fills in the last motion position before emitting, so this is
        // already correct for every pointer kind.
        let location = Point(
            x: event.location.x,
            y: event.location.y)

        switch event.kind {
        case .pointerEnter:
            return Event(
                type: .pointerEntered, modifierFlags: modifiers, location: location,
                timestampNanoseconds: event.timestampNanoseconds)
        case .pointerMotion:
            return Event(
                type: event.activeButtons.isEmpty
                    ? .pointerMoved
                    : .pointerDragged,
                modifierFlags: modifiers,
                location: location,
                timestampNanoseconds: event.timestampNanoseconds,
                activeButtons: pointerButtonMask(event.activeButtons),
                pointerTool: .mouse)
        case .pointerButtonDown:
            return Event(
                type: .pointerDown, modifierFlags: modifiers, location: location,
                timestampNanoseconds: event.timestampNanoseconds,
                button: pointerButton(event.button),
                activeButtons: pointerButtonMask(event.activeButtons),
                pointerTool: .mouse,
                clickCount: 1)
        case .pointerButtonUp:
            return Event(
                type: .pointerUp, modifierFlags: modifiers, location: location,
                timestampNanoseconds: event.timestampNanoseconds,
                button: pointerButton(event.button),
                activeButtons: pointerButtonMask(event.activeButtons),
                pointerTool: .mouse,
                clickCount: 1)
        case .pointerAxis:
            return Event(
                type: .scrollWheel, modifierFlags: modifiers, location: location,
                timestampNanoseconds: event.timestampNanoseconds,
                pointerTool: pointerTool(event.pointerTool),
                scrollDeltaX: event.scrollX, scrollDeltaY: event.scrollY,
                scrollSource: scrollSource(event.scrollSource),
                scrollDetentsX: event.scrollDetentsX,
                scrollDetentsY: event.scrollDetentsY,
                scrollPhase: scrollPhase(event.scrollPhase))
        case .keyDown, .keyUp:
            return Event(
                type: event.kind == .keyDown ? .keyDown : .keyUp,
                modifierFlags: modifiers,
                location: lastLocation,
                timestampNanoseconds: event.timestampNanoseconds,
                keyCode: event.key,
                characters: event.text,
                isARepeat: event.isRepeat)
        case .pointerLeave, .keyboardEnter, .keyboardLeave,
            .touchDown, .touchMotion, .touchUp, .touchCancel,
            .tabletToolEnter, .tabletToolLeave, .tabletToolMotion,
            .tabletToolButtonDown, .tabletToolButtonUp, .pinch,
            .focusGained, .focusLost, .textPreedit, .textCommit:
            return nil
        }
    }

    static func modifierFlags(
        _ state: InputModifierFlags
    ) -> EventModifierFlags {
        EventModifierFlags(rawValue: state.rawValue)
    }

    /// Preserve the shared button identity in the UI event vocabulary.
    static func pointerButton(_ code: PointerButtonCode) -> PointerButton {
        PointerButton(rawValue: code.rawValue)
    }

    static func pointerButtonMask(
        _ buttons: PointerButtonSet
    ) -> PointerButtonMask {
        PointerButtonMask(rawValue: buttons.rawValue)
    }

    /// Preserve the shared scroll vocabulary in the UI event vocabulary.
    static func scrollSource(_ source: InputScrollSource) -> ScrollSource {
        switch source {
        case .unknown: .unknown
        case .wheel: .wheel
        case .finger: .finger
        case .continuous: .continuous
        case .wheelTilt: .wheelTilt
        }
    }

    static func scrollPhase(_ phase: InputScrollPhase) -> ScrollPhase {
        switch phase {
        case .none: .none
        case .mayBegin: .mayBegin
        case .began: .began
        case .changed: .changed
        case .ended: .ended
        case .cancelled: .cancelled
        }
    }

    /// BitmeadowUI's cursor vocabulary onto the protocol's.
    ///
    /// Total rather than optional: every `Cursor` BitmeadowUI can resolve has a
    /// `wp_cursor_shape_device_v1` counterpart, so there is no "unmappable"
    /// case to decide a fallback for.
    package static func cursorShape(for cursor: Cursor) -> BitmeadowDesktopCursorShape {
        switch cursor {
        case .arrow: .default_
        case .pointingHand: .pointer
        case .text: .text
        case .crosshair: .crosshair
        case .notAllowed: .notAllowed
        case .grab: .grab
        case .grabbing: .grabbing
        case .resizeLeftRight: .ewResize
        case .resizeUpDown: .nsResize
        case .resizeNorthWestSouthEast: .nwseResize
        case .resizeNorthEastSouthWest: .neswResize
        case .wait: .wait
        case .help: .help
        }
    }
}

extension BitmeadowDesktopInputRouter: ScrollGestureOwner {
    package func handOver(_ gesture: ScrollGesture, to session: any ScrollInput) -> Bool {
        guard let seat else { return false }
        switch gesture {
        case .trackpad: return seat.handOverTrackpad(to: session)
        case .touch(let sequence, let window, let convert):
            guard let surface = windowsBySurface.first(where: { $0.value === window })?.key
            else { return false }
            func place(_ x: Double, _ y: Double) -> Point {
                convert(rebased(Point(x: x, y: y), forSurface: surface))
            }
            let origin = place(0, 0)
            let right = place(1, 0)
            let down = place(0, 1)
            return seat.handOverTouch(
                sequence.rawValue, right: Point(x: right.x - origin.x, y: right.y - origin.y),
                down: Point(x: down.x - origin.x, y: down.y - origin.y), to: session)
        }
    }

    package func takeBack(_ session: any ScrollInput) { seat?.takeBack(session) }
}
