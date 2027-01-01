// AppKit input to BitmeadowUI events. The view reads the values below from each
// `NSEvent` as it arrives — the only step that touches AppKit — and translation
// is a pure function over them, so it runs and is tested without a window
// server.

#if os(macOS)
package import BitmeadowUI

/// The AppKit event kinds the host translates, after `NSEvent.EventType`.
package enum MacInputKind: Sendable, Equatable {
    case mouseDown
    case mouseUp
    case mouseDragged
    case mouseMoved
    case mouseEntered
    case mouseExited
    case scrollWheel
    case magnify
    case rotate
    case keyDown
    case keyUp
    case flagsChanged
}

/// The values the host reads from one `NSEvent`.
package struct MacInputRecord: Sendable, Equatable {
    package var kind: MacInputKind
    /// Location in the content view's flipped (top-left origin) point space.
    package var location: Point
    /// `NSEvent.timestamp`: seconds since system startup.
    package var timestamp: Double
    /// `NSEvent.modifierFlags.rawValue`.
    package var modifierFlags: UInt
    /// `NSEvent.buttonNumber`: 0 left, 1 right, 2 middle, then further buttons.
    package var buttonNumber: Int
    /// `NSEvent.pressedMouseButtons` after the event: bit n set while button n
    /// is held.
    package var pressedMouseButtons: UInt
    package var clickCount: Int
    package var pressure: Double
    /// `NSEvent.scrollingDeltaX`/`Y`: content movement, positive right and down.
    package var scrollingDeltaX: Double
    package var scrollingDeltaY: Double
    package var hasPreciseScrollingDeltas: Bool
    /// `NSEvent.phase.rawValue` and `NSEvent.momentumPhase.rawValue`.
    package var phase: UInt
    package var momentumPhase: UInt
    package var magnification: Double
    /// Degrees, counterclockwise positive.
    package var rotation: Double
    /// `NSEvent.keyCode`: a macOS virtual key code.
    package var keyCode: UInt16
    package var characters: String?
    package var isARepeat: Bool

    package init(
        kind: MacInputKind,
        location: Point = Point(x: 0, y: 0),
        timestamp: Double = 0,
        modifierFlags: UInt = 0,
        buttonNumber: Int = 0,
        pressedMouseButtons: UInt = 0,
        clickCount: Int = 0,
        pressure: Double = 0,
        scrollingDeltaX: Double = 0,
        scrollingDeltaY: Double = 0,
        hasPreciseScrollingDeltas: Bool = false,
        phase: UInt = 0,
        momentumPhase: UInt = 0,
        magnification: Double = 0,
        rotation: Double = 0,
        keyCode: UInt16 = 0,
        characters: String? = nil,
        isARepeat: Bool = false
    ) {
        self.kind = kind
        self.location = location
        self.timestamp = timestamp
        self.modifierFlags = modifierFlags
        self.buttonNumber = buttonNumber
        self.pressedMouseButtons = pressedMouseButtons
        self.clickCount = clickCount
        self.pressure = pressure
        self.scrollingDeltaX = scrollingDeltaX
        self.scrollingDeltaY = scrollingDeltaY
        self.hasPreciseScrollingDeltas = hasPreciseScrollingDeltas
        self.phase = phase
        self.momentumPhase = momentumPhase
        self.magnification = magnification
        self.rotation = rotation
        self.keyCode = keyCode
        self.characters = characters
        self.isARepeat = isARepeat
    }
}

/// `NSEvent.Phase` raw values.
package enum MacEventPhase {
    package static let began: UInt = 0x1
    package static let stationary: UInt = 0x2
    package static let changed: UInt = 0x4
    package static let ended: UInt = 0x8
    package static let cancelled: UInt = 0x10
    package static let mayBegin: UInt = 0x20
}

/// `NSEvent.ModifierFlags` raw values.
package enum MacModifierFlag {
    package static let capsLock: UInt = 1 << 16
    package static let shift: UInt = 1 << 17
    package static let control: UInt = 1 << 18
    package static let option: UInt = 1 << 19
    package static let command: UInt = 1 << 20
    package static let numericPad: UInt = 1 << 21
    package static let function: UInt = 1 << 23
}

package enum MacInputTranslation {
    @MainActor
    package static func setKey(_ key: Bool, for window: Window) {
        guard let scene = window.windowScene else { return }
        if key {
            scene.makeKey(window)
        } else if scene.keyWindow === window {
            scene.resignKey()
        }
    }

    @MainActor
    package static func deliver(_ record: MacInputRecord, to window: Window) {
        guard let scene = window.windowScene, var event = event(record) else { return }
        if event.isPointerEvent {
            event.location = scene.scenePoint(event.location, in: window)
        }
        scene.receiveInput(event)
    }

    /// The BitmeadowUI event for one AppKit event, or `nil` for one that carries
    /// nothing the framework models — a gesture's `mayBegin` touch-down, which
    /// AppKit follows with `began` or `cancelled`.
    package static func event(_ record: MacInputRecord) -> Event? {
        let modifiers = modifierFlags(record.modifierFlags)
        let timestamp = nanoseconds(seconds: record.timestamp)
        let location = record.location
        let button = PointerButton(rawValue: UInt32(clamping: max(0, record.buttonNumber)))
        let activeButtons = PointerButtonMask(rawValue: UInt64(record.pressedMouseButtons))

        switch record.kind {
        case .mouseDown, .mouseUp, .mouseDragged:
            let type: EventType =
                switch record.kind {
                case .mouseDown: .pointerDown
                case .mouseUp: .pointerUp
                default: .pointerDragged
                }
            return Event(
                type: type, modifierFlags: modifiers, location: location,
                timestampNanoseconds: timestamp, button: button,
                activeButtons: activeButtons, pressure: record.pressure,
                pointerTool: .mouse,
                clickCount: record.kind == .mouseDragged ? 0 : max(1, record.clickCount))
        case .mouseMoved:
            return Event(
                type: activeButtons.isEmpty ? .pointerMoved : .pointerDragged,
                modifierFlags: modifiers, location: location,
                timestampNanoseconds: timestamp, activeButtons: activeButtons,
                pointerTool: .mouse)
        case .mouseEntered, .mouseExited:
            return Event(
                type: record.kind == .mouseEntered ? .pointerEntered : .pointerExited,
                modifierFlags: modifiers, location: location,
                timestampNanoseconds: timestamp, pointerTool: .mouse)
        case .scrollWheel:
            return scrollEvent(
                record, modifiers: modifiers, timestamp: timestamp)
        case .magnify, .rotate:
            // A resting touch is a scroll's to report; a pinch begins with
            // its first change.
            let phase = gesturePhase(record.phase)
            guard phase != .mayBegin else { return nil }
            return Event(
                type: record.kind == .magnify ? .magnify : .rotate,
                modifierFlags: modifiers, location: location,
                timestampNanoseconds: timestamp, pointerTool: .finger,
                scrollPhase: phase,
                magnification: record.kind == .magnify ? record.magnification : 0,
                rotation: record.kind == .rotate ? record.rotation : 0)
        case .keyDown, .keyUp, .flagsChanged:
            let type: EventType =
                switch record.kind {
                case .keyDown: .keyDown
                case .keyUp: .keyUp
                default: .flagsChanged
                }
            return Event(
                type: type, modifierFlags: modifiers, location: location,
                timestampNanoseconds: timestamp,
                keyCode: physicalKey(record.keyCode),
                characters: record.kind == .flagsChanged
                    ? nil : typedCharacters(record.characters),
                isARepeat: record.kind == .keyDown && record.isARepeat)
        }
    }

    /// A scroll. AppKit reports how far content moves (positive down), while a
    /// BitmeadowUI scroll delta is how far the scroll offset moves, so both axes
    /// flip. Gesture scrolling carries AppKit's phase and momentum phase, and
    /// AppKit's own momentum replaces the deceleration a scroll view would
    /// otherwise synthesize. A line-based wheel reports lines, which become
    /// detents.
    private static func scrollEvent(
        _ record: MacInputRecord,
        modifiers: EventModifierFlags,
        timestamp: UInt64
    ) -> Event? {
        let phase = gesturePhase(record.phase)
        let momentumPhase = gesturePhase(record.momentumPhase)
        let deltaX = -record.scrollingDeltaX
        let deltaY = -record.scrollingDeltaY
        let isGesture = phase != .none || momentumPhase != .none
        let source: ScrollSource =
            record.hasPreciseScrollingDeltas
            ? (isGesture ? .finger : .continuous)
            : .wheel
        return Event(
            type: .scrollWheel, modifierFlags: modifiers, location: record.location,
            timestampNanoseconds: timestamp,
            scrollDeltaX: deltaX, scrollDeltaY: deltaY,
            scrollSource: source,
            scrollDetentsX: record.hasPreciseScrollingDeltas ? 0 : deltaX,
            scrollDetentsY: record.hasPreciseScrollingDeltas ? 0 : deltaY,
            scrollPhase: phase,
            scrollMomentumPhase: momentumPhase,
            deliversScrollMomentum: source == .finger)
    }

    package static func modifierFlags(_ raw: UInt) -> EventModifierFlags {
        var flags: EventModifierFlags = []
        if raw & MacModifierFlag.shift != 0 { flags.insert(.shift) }
        if raw & MacModifierFlag.control != 0 { flags.insert(.control) }
        if raw & MacModifierFlag.option != 0 { flags.insert(.option) }
        if raw & MacModifierFlag.command != 0 { flags.insert(.command) }
        if raw & MacModifierFlag.capsLock != 0 { flags.insert(.capsLock) }
        if raw & MacModifierFlag.numericPad != 0 { flags.insert(.numericPad) }
        if raw & MacModifierFlag.function != 0 { flags.insert(.function) }
        return flags
    }

    /// One `NSEvent.Phase`. A stationary sample is part of a changing
    /// gesture.
    package static func gesturePhase(_ raw: UInt) -> ScrollPhase {
        if raw & MacEventPhase.mayBegin != 0 { return .mayBegin }
        if raw & MacEventPhase.began != 0 { return .began }
        if raw & MacEventPhase.ended != 0 { return .ended }
        if raw & MacEventPhase.cancelled != 0 { return .cancelled }
        if raw & (MacEventPhase.changed | MacEventPhase.stationary) != 0 {
            return .changed
        }
        return ScrollPhase.none
    }

    /// The text a key typed. AppKit spells function, arrow, and navigation keys
    /// as characters in the Unicode private-use block `U+F700`–`U+F8FF`; those
    /// name keys rather than text, so they carry none.
    package static func typedCharacters(_ characters: String?) -> String? {
        guard let characters, !characters.isEmpty else { return nil }
        let isFunctionKey = characters.unicodeScalars.allSatisfy {
            (0xF700...0xF8FF).contains($0.value)
        }
        return isFunctionKey ? nil : characters
    }

    private static func nanoseconds(seconds: Double) -> UInt64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return UInt64(min(seconds * 1_000_000_000, Double(UInt64.max / 2)))
    }
}
#endif
