// Touch and pen input as BitmeadowUI events. Windows reports both through
// WM_POINTER messages, whose POINTER_INFO the host reads; the mouse keeps its
// own messages, which every Windows, Wine included, delivers. Each contact
// is one sequence, named by Windows' pointer identifier, so a view tracks
// every finger apart.

#if os(Windows)
package import BitmeadowUI

/// What the host reads of one WM_POINTER message.
package struct WindowsPointerSample: Sendable, Equatable {
    package enum Device: Sendable, Equatable {
        case touch
        case pen
    }

    package enum Message: Sendable, Equatable {
        /// `WM_POINTERENTER`: a pen came within range over the window.
        case entered
        /// `WM_POINTERDOWN`.
        case down
        /// `WM_POINTERUPDATE`.
        case update
        /// `WM_POINTERUP`.
        case up
        /// `WM_POINTERLEAVE`: a pen left range or the window.
        case left
        /// `WM_POINTERCAPTURECHANGED`: another window took the pointer.
        case captureLost
    }

    package var device: Device
    package var message: Message
    /// `GET_POINTERID_WPARAM`, unique while the contact lasts.
    package var pointerID: UInt32
    /// `POINTER_INFO.sourceDevice`.
    package var sourceDevice: UInt64
    /// `POINTER_INFO.ptPixelLocation`, in the window's points.
    package var location: Point
    package var timestampNanoseconds: UInt64
    package var modifiers: EventModifierFlags
    /// `POINTER_INFO.pointerFlags`.
    package var flags: UInt32
    /// `POINTER_PEN_INFO.penFlags`; 0 for touch.
    package var penFlags: UInt32
    /// `POINTER_PEN_INFO.pressure`, `0...1024`; 0 for touch.
    package var pressure: UInt32

    package init(
        device: Device, message: Message, pointerID: UInt32, sourceDevice: UInt64 = 0,
        location: Point, timestampNanoseconds: UInt64, modifiers: EventModifierFlags = [],
        flags: UInt32, penFlags: UInt32 = 0, pressure: UInt32 = 0
    ) {
        self.device = device
        self.message = message
        self.pointerID = pointerID
        self.sourceDevice = sourceDevice
        self.location = location
        self.timestampNanoseconds = timestampNanoseconds
        self.modifiers = modifiers
        self.flags = flags
        self.penFlags = penFlags
        self.pressure = pressure
    }

    /// `POINTER_FLAG_INCONTACT`.
    package static let inContact: UInt32 = 0x4
    /// `POINTER_FLAG_SECONDBUTTON`: a pen's barrel button.
    package static let secondButton: UInt32 = 0x20
    /// `POINTER_FLAG_CANCELED`: Windows ended the contact without a lift.
    package static let canceled: UInt32 = 0x8000
    /// `PEN_FLAG_BARREL`.
    package static let barrel: UInt32 = 0x1
    /// `PEN_FLAG_INVERTED`: the pen's eraser end points down.
    package static let inverted: UInt32 = 0x2
    /// `PEN_FLAG_ERASER`.
    package static let eraser: UInt32 = 0x4
}

package enum WindowsPointerTranslation {
    /// Windows' pen pressure is in `0...1024`.
    private static let fullPressure = 1024.0

    package static func events(_ sample: WindowsPointerSample) -> [Event] {
        switch sample.device {
        case .touch: touchEvents(sample)
        case .pen: penEvents(sample)
        }
    }

    private static func touchEvents(_ sample: WindowsPointerSample) -> [Event] {
        let canceled = sample.flags & WindowsPointerSample.canceled != 0
        let type: EventType
        switch sample.message {
        case .down: type = .touchDown
        case .update:
            // A touch that has not yet touched, or that hovers on a screen
            // that senses it, moves nothing.
            if canceled {
                type = .touchCancelled
            } else if sample.flags & WindowsPointerSample.inContact != 0 {
                type = .touchMoved
            } else {
                return []
            }
        case .up: type = canceled ? .touchCancelled : .touchUp
        case .captureLost: type = .touchCancelled
        case .entered, .left: return []
        }
        return [
            Event(
                type: type, modifierFlags: sample.modifiers, location: sample.location,
                timestampNanoseconds: sample.timestampNanoseconds,
                deviceID: InputDeviceID(rawValue: sample.sourceDevice),
                sequenceID: InputSequenceID(rawValue: UInt64(sample.pointerID)),
                pointerTool: .finger)
        ]
    }

    /// A pen presses as the left button, or as the right with its barrel
    /// button held; its eraser end erases.
    private static func penEvents(_ sample: WindowsPointerSample) -> [Event] {
        let contact = sample.flags & WindowsPointerSample.inContact != 0
        let barrel =
            sample.penFlags & WindowsPointerSample.barrel != 0
            || sample.flags & WindowsPointerSample.secondButton != 0
        let button: PointerButton = barrel ? .right : .left
        let held: PointerButtonMask = contact ? .button(button) : []
        let type: EventType
        switch sample.message {
        case .entered: type = .pointerEntered
        case .down: type = .pointerDown
        case .update: type = contact ? .pointerDragged : .pointerMoved
        // A pen whose contact Windows ends lifts.
        case .up, .captureLost: type = .pointerUp
        case .left: type = .pointerExited
        }
        let press = type == .pointerDown || type == .pointerUp
        let tool: PointerTool =
            sample.penFlags & (WindowsPointerSample.eraser | WindowsPointerSample.inverted) != 0
            ? .eraser : .stylus
        return [
            Event(
                type: type, modifierFlags: sample.modifiers, location: sample.location,
                timestampNanoseconds: sample.timestampNanoseconds,
                deviceID: InputDeviceID(rawValue: sample.sourceDevice),
                sequenceID: InputSequenceID(rawValue: UInt64(sample.pointerID)),
                button: button,
                activeButtons: type == .pointerDown
                    ? .button(button) : type == .pointerUp ? [] : held,
                pressure: type == .pointerUp ? 0 : Double(sample.pressure) / fullPressure,
                pointerTool: tool, clickCount: press ? 1 : 0)
        ]
    }
}
#endif
