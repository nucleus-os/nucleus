public import NucleusTypes

/// Modifier keys held when an event occurred. Corresponds to `NSEvent.ModifierFlags`.
public struct EventModifierFlags: OptionSet, Sendable, Hashable {
    public var rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let shift = EventModifierFlags(rawValue: 1 << 0)
    public static let control = EventModifierFlags(rawValue: 1 << 1)
    /// The Alt key. Named for the AppKit convention rather than the keycap.
    public static let option = EventModifierFlags(rawValue: 1 << 2)
    /// The Super/Meta/Windows key.
    public static let command = EventModifierFlags(rawValue: 1 << 3)
    public static let capsLock = EventModifierFlags(rawValue: 1 << 4)
    public static let numericPad = EventModifierFlags(rawValue: 1 << 5)
    public static let function = EventModifierFlags(rawValue: 1 << 6)
}

/// A pointer button. Platform-neutral: adapters map evdev codes, Wayland button
/// codes, or anything else onto these.
public struct PointerButton: RawRepresentable, Hashable, Sendable {
    public var rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let left = PointerButton(rawValue: 0)
    public static let right = PointerButton(rawValue: 1)
    public static let middle = PointerButton(rawValue: 2)
    /// Back/forward and higher buttons keep their platform ordering above the
    /// three named ones.
    public static let back = PointerButton(rawValue: 3)
    public static let forward = PointerButton(rawValue: 4)
}

public struct InputDeviceID: RawRepresentable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let primary = InputDeviceID(rawValue: 0)
}

/// Stable for the lifetime of one pointer or touch sequence.
public struct InputSequenceID: RawRepresentable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let primaryPointer = InputSequenceID(rawValue: 0)
}

public struct PointerButtonMask: OptionSet, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }

    public static let left = PointerButtonMask(rawValue: 1 << 0)
    public static let right = PointerButtonMask(rawValue: 1 << 1)
    public static let middle = PointerButtonMask(rawValue: 1 << 2)
    public static let back = PointerButtonMask(rawValue: 1 << 3)
    public static let forward = PointerButtonMask(rawValue: 1 << 4)

    public static func button(_ button: PointerButton) -> PointerButtonMask {
        guard button.rawValue < 64 else { return [] }
        return PointerButtonMask(rawValue: 1 << button.rawValue)
    }
}

public enum PointerTool: Sendable, Equatable {
    case unknown
    case mouse
    case finger
    case stylus
    case eraser
}

/// A physical key, in a platform-neutral space.
///
/// Deliberately *not* evdev, XKB, or virtual-keycode values: `core/` resolves no
/// compositor or shell dependency, so it cannot adopt either platform's
/// numbering without picking a side. Adapters translate. Text input comes from
/// `Event.characters`, which is composed input — a key code answers "which key",
/// never "what did the user type".
/// A key, in the framework's own vocabulary.
///
/// **A closed space.** A platform code that does not map to a named key becomes
/// `.unknown` rather than passing through as a raw value. That is not fastidious:
/// when raw evdev codes were passed through, they landed on the low-numbered
/// named constants — the "1" key (evdev 2) compared equal to `.return`, "q"
/// (evdev 16) to `.pageUp` — and every view that switches on `keyCode` before
/// inserting text acted on a keystroke the user never made.
///
/// Text is carried by `Event.characters`, which is what a view should insert.
/// `keyCode` answers "which key", never "what did it produce".
public struct KeyCode: RawRepresentable, Hashable, Sendable {
    public var rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let unknown = KeyCode(rawValue: 0)

    // Editing and control. These values are historical and kept stable.
    public static let escape = KeyCode(rawValue: 1)
    public static let `return` = KeyCode(rawValue: 2)
    public static let tab = KeyCode(rawValue: 3)
    public static let space = KeyCode(rawValue: 4)
    public static let delete = KeyCode(rawValue: 5)
    public static let forwardDelete = KeyCode(rawValue: 6)
    public static let insert = KeyCode(rawValue: 7)

    // Navigation.
    public static let leftArrow = KeyCode(rawValue: 10)
    public static let rightArrow = KeyCode(rawValue: 11)
    public static let upArrow = KeyCode(rawValue: 12)
    public static let downArrow = KeyCode(rawValue: 13)
    public static let home = KeyCode(rawValue: 14)
    public static let end = KeyCode(rawValue: 15)
    public static let pageUp = KeyCode(rawValue: 16)
    public static let pageDown = KeyCode(rawValue: 17)

    // Letters, identified by the key's unmodified legend rather than by what it
    // types — a shortcut is bound to a position on the keyboard, and the
    // character depends on the layout and the modifiers.
    public static let letterA = KeyCode(rawValue: 100)
    public static let letterB = KeyCode(rawValue: 101)
    public static let letterC = KeyCode(rawValue: 102)
    public static let letterD = KeyCode(rawValue: 103)
    public static let letterE = KeyCode(rawValue: 104)
    public static let letterF = KeyCode(rawValue: 105)
    public static let letterG = KeyCode(rawValue: 106)
    public static let letterH = KeyCode(rawValue: 107)
    public static let letterI = KeyCode(rawValue: 108)
    public static let letterJ = KeyCode(rawValue: 109)
    public static let letterK = KeyCode(rawValue: 110)
    public static let letterL = KeyCode(rawValue: 111)
    public static let letterM = KeyCode(rawValue: 112)
    public static let letterN = KeyCode(rawValue: 113)
    public static let letterO = KeyCode(rawValue: 114)
    public static let letterP = KeyCode(rawValue: 115)
    public static let letterQ = KeyCode(rawValue: 116)
    public static let letterR = KeyCode(rawValue: 117)
    public static let letterS = KeyCode(rawValue: 118)
    public static let letterT = KeyCode(rawValue: 119)
    public static let letterU = KeyCode(rawValue: 120)
    public static let letterV = KeyCode(rawValue: 121)
    public static let letterW = KeyCode(rawValue: 122)
    public static let letterX = KeyCode(rawValue: 123)
    public static let letterY = KeyCode(rawValue: 124)
    public static let letterZ = KeyCode(rawValue: 125)

    // Digit row.
    public static let digit0 = KeyCode(rawValue: 130)
    public static let digit1 = KeyCode(rawValue: 131)
    public static let digit2 = KeyCode(rawValue: 132)
    public static let digit3 = KeyCode(rawValue: 133)
    public static let digit4 = KeyCode(rawValue: 134)
    public static let digit5 = KeyCode(rawValue: 135)
    public static let digit6 = KeyCode(rawValue: 136)
    public static let digit7 = KeyCode(rawValue: 137)
    public static let digit8 = KeyCode(rawValue: 138)
    public static let digit9 = KeyCode(rawValue: 139)

    /// The digit-row key for `value`, or `.unknown` outside 0...9.
    public static func digit(_ value: Int) -> KeyCode {
        guard (0...9).contains(value) else { return .unknown }
        return KeyCode(rawValue: UInt32(130 + value))
    }

    // Punctuation that shortcuts commonly bind: zoom is minus/equal everywhere.
    public static let minus = KeyCode(rawValue: 150)
    public static let equal = KeyCode(rawValue: 151)
    public static let leftBracket = KeyCode(rawValue: 152)
    public static let rightBracket = KeyCode(rawValue: 153)
    public static let backslash = KeyCode(rawValue: 154)
    public static let semicolon = KeyCode(rawValue: 155)
    public static let quote = KeyCode(rawValue: 156)
    public static let grave = KeyCode(rawValue: 157)
    public static let comma = KeyCode(rawValue: 158)
    public static let period = KeyCode(rawValue: 159)
    public static let slash = KeyCode(rawValue: 160)

    // Function keys.
    public static let f1 = KeyCode(rawValue: 170)
    public static let f2 = KeyCode(rawValue: 171)
    public static let f3 = KeyCode(rawValue: 172)
    public static let f4 = KeyCode(rawValue: 173)
    public static let f5 = KeyCode(rawValue: 174)
    public static let f6 = KeyCode(rawValue: 175)
    public static let f7 = KeyCode(rawValue: 176)
    public static let f8 = KeyCode(rawValue: 177)
    public static let f9 = KeyCode(rawValue: 178)
    public static let f10 = KeyCode(rawValue: 179)
    public static let f11 = KeyCode(rawValue: 180)
    public static let f12 = KeyCode(rawValue: 181)
}

extension KeyCode {
    /// Map a Linux evdev keycode to a framework key.
    ///
    /// The platform is named in the label because the table *is* platform
    /// knowledge, and it lives here so there is exactly one copy of it — the
    /// shell's input router and the compositor's overlay both used to carry
    /// their own, which is how they came to disagree with each other and with
    /// the constants they produced.
    ///
    /// Unmapped codes are `.unknown`. See the type's note on why.
    public init(linuxEvdevCode code: UInt32) {
        self = KeyCode.evdevTable[code] ?? .unknown
    }

    /// evdev's letter and digit rows are keyboard-ordered, not alphabetical, so
    /// this is a table rather than arithmetic.
    private static let evdevTable: [UInt32: KeyCode] = [
        1: .escape, 14: .delete, 15: .tab, 28: .return, 96: .return, 57: .space,
        110: .insert, 111: .forwardDelete,

        102: .home, 103: .upArrow, 104: .pageUp, 105: .leftArrow,
        106: .rightArrow, 107: .end, 108: .downArrow, 109: .pageDown,

        2: .digit1, 3: .digit2, 4: .digit3, 5: .digit4, 6: .digit5,
        7: .digit6, 8: .digit7, 9: .digit8, 10: .digit9, 11: .digit0,

        12: .minus, 13: .equal, 26: .leftBracket, 27: .rightBracket,
        43: .backslash, 39: .semicolon, 40: .quote, 41: .grave,
        51: .comma, 52: .period, 53: .slash,

        16: .letterQ, 17: .letterW, 18: .letterE, 19: .letterR, 20: .letterT,
        21: .letterY, 22: .letterU, 23: .letterI, 24: .letterO, 25: .letterP,
        30: .letterA, 31: .letterS, 32: .letterD, 33: .letterF, 34: .letterG,
        35: .letterH, 36: .letterJ, 37: .letterK, 38: .letterL,
        44: .letterZ, 45: .letterX, 46: .letterC, 47: .letterV, 48: .letterB,
        49: .letterN, 50: .letterM,

        59: .f1, 60: .f2, 61: .f3, 62: .f4, 63: .f5, 64: .f6,
        65: .f7, 66: .f8, 67: .f9, 68: .f10, 87: .f11, 88: .f12,
    ]

    /// Map a macOS virtual key code (`NSEvent.keyCode`, the Carbon `kVK_`
    /// constants) to a framework key.
    ///
    /// Virtual key codes name positions on the ANSI keyboard, independent of the
    /// active layout, which is the same promise the evdev table makes. Unmapped
    /// codes are `.unknown`.
    public init(macVirtualKeyCode code: UInt16) {
        self = KeyCode.macVirtualKeyTable[code] ?? .unknown
    }

    /// Like evdev, the virtual key space follows the original ADB keyboard
    /// matrix rather than the alphabet, so this is a table too.
    private static let macVirtualKeyTable: [UInt16: KeyCode] = [
        0x35: .escape, 0x33: .delete, 0x30: .tab, 0x24: .return, 0x4C: .return,
        0x31: .space, 0x72: .insert, 0x75: .forwardDelete,

        0x73: .home, 0x7E: .upArrow, 0x74: .pageUp, 0x7B: .leftArrow,
        0x7C: .rightArrow, 0x77: .end, 0x7D: .downArrow, 0x79: .pageDown,

        0x12: .digit1, 0x13: .digit2, 0x14: .digit3, 0x15: .digit4, 0x17: .digit5,
        0x16: .digit6, 0x1A: .digit7, 0x1C: .digit8, 0x19: .digit9, 0x1D: .digit0,

        0x1B: .minus, 0x18: .equal, 0x21: .leftBracket, 0x1E: .rightBracket,
        0x2A: .backslash, 0x29: .semicolon, 0x27: .quote, 0x32: .grave,
        0x2B: .comma, 0x2F: .period, 0x2C: .slash,

        0x0C: .letterQ, 0x0D: .letterW, 0x0E: .letterE, 0x0F: .letterR, 0x11: .letterT,
        0x10: .letterY, 0x20: .letterU, 0x22: .letterI, 0x1F: .letterO, 0x23: .letterP,
        0x00: .letterA, 0x01: .letterS, 0x02: .letterD, 0x03: .letterF, 0x05: .letterG,
        0x04: .letterH, 0x26: .letterJ, 0x28: .letterK, 0x25: .letterL,
        0x06: .letterZ, 0x07: .letterX, 0x08: .letterC, 0x09: .letterV, 0x0B: .letterB,
        0x2D: .letterN, 0x2E: .letterM,

        0x7A: .f1, 0x78: .f2, 0x63: .f3, 0x76: .f4, 0x60: .f5, 0x61: .f6,
        0x62: .f7, 0x64: .f8, 0x65: .f9, 0x6D: .f10, 0x67: .f11, 0x6F: .f12,
    ]
}

public enum EventType: Int32, Sendable {
    /// A semantic action dispatched through the responder chain rather than a
    /// raw input event — a button firing its target, a menu item chosen.
    case action = 1

    case pointerDown = 2
    case pointerUp = 3
    case pointerMoved = 4
    /// Movement with a button held. Separate from `pointerMoved` because a
    /// control tracking a press cares about the distinction.
    case pointerDragged = 5
    case pointerEntered = 6
    case pointerExited = 7
    case scrollWheel = 8

    case keyDown = 9
    case keyUp = 10
    /// Modifier state changed with no key press — Shift alone, for example.
    case flagsChanged = 11

    case touchDown = 12
    case touchMoved = 13
    case touchUp = 14
    case touchCancelled = 15
    case pointerCancelled = 16

    /// A pinch: `magnification` carries this event's change in scale.
    case magnify = 17
    /// A two-finger twist: `rotation` carries this event's change in angle.
    case rotate = 18
}

/// An input event, shaped after `NSEvent`: one record carrying whichever
/// payload its `type` implies.
///
/// A tagged struct rather than an enum with associated values because it
/// crosses the adapter boundary as data and is compared, copied, and defaulted
/// constantly; an enum would make every adapter a switch and every field access
/// a pattern match.
/// What produced a scroll event. Corresponds to `wl_pointer.axis_source`, which is
/// where the information comes from.
public enum ScrollSource: UInt8, Sendable, Equatable, CaseIterable {
    /// Unreported. Treated as a wheel, since that is the conservative guess: a
    /// detented view stepping once is better than a smooth view jumping.
    case unknown
    case wheel
    case finger
    case continuous
    case wheelTilt
}

/// Where a scroll or gesture event falls in its touch sequence, after
/// `NSEvent.Phase`.
public enum ScrollPhase: UInt8, Sendable, Equatable {
    /// Not part of a touch sequence: a wheel or a continuous device.
    case none
    /// The sequence's first motion.
    case began
    /// A sample of a sequence in progress.
    case changed
    /// The fingers lifted.
    case ended
    /// The system ended the sequence, as when another gesture took it.
    case cancelled
    /// Fingers came to rest on the trackpad with no motion yet: a sequence
    /// may begin. A scroll view gliding from an earlier fling stops, as
    /// touching a trackpad stops a fling on macOS. It carries no delta.
    case mayBegin
}

public struct Event: Sendable, Equatable {
    public var type: EventType
    public var modifierFlags: EventModifierFlags
    /// Location in the coordinate space of whatever is dispatching — window
    /// coordinates at the scene, converted to view-local as it descends.
    public var location: Point
    public var timestampNanoseconds: UInt64
    public var deviceID: InputDeviceID
    public var sequenceID: InputSequenceID

    // Pointer
    public var button: PointerButton
    public var activeButtons: PointerButtonMask
    public var pressure: Double {
        didSet {
            pressure = pressure.isFinite ? min(max(0, pressure), 1) : 0
        }
    }
    public var pointerTool: PointerTool
    /// 1 for a single click, 2 for a double, and so on. 0 for non-pointer events.
    public var clickCount: Int

    // Scrolling
    public var scrollDeltaX: Double
    public var scrollDeltaY: Double
    /// What produced the scroll. A wheel is detented; a finger or a continuous
    /// source is smooth, and the difference decides whether a view should snap
    /// or track.
    public var scrollSource: ScrollSource
    /// Scroll expressed in wheel detents, when the device reports them.
    ///
    /// A high-resolution wheel sends fractions of a detent — `wl_pointer`'s
    /// `axis_value120` is 120 units per notch — so a free-spinning wheel moves
    /// smoothly while a ratcheted one still lands on whole notches. Zero when
    /// the device reports no detents at all, which is the touchpad case.
    public var scrollDetentsX: Double
    public var scrollDetentsY: Double
    /// Phase of the scroll, magnify, or rotate gesture. Wayland `axis_stop`
    /// maps to `.ended`.
    public var scrollPhase: ScrollPhase
    /// Phase of platform-generated momentum after a scroll gesture ends.
    /// `.none` for direct input, and always `.none` on platforms that deliver
    /// no momentum.
    public var scrollMomentumPhase: ScrollPhase
    /// Whether the platform follows this scroll gesture with momentum events of
    /// its own. A scroll view synthesizes deceleration only when it does not,
    /// so the platform's inertia setting is honored where one exists.
    public var deliversScrollMomentum: Bool

    // Gestures
    /// The change in scale this `magnify` event contributes: the content's
    /// scale multiplies by `1 + magnification`.
    public var magnification: Double
    /// The change in angle this `rotate` event contributes, in degrees,
    /// counterclockwise positive.
    public var rotation: Double

    /// Whether the scroll came from a device with continuous deltas rather than
    /// discrete detents. Derived from the source, which is the thing the
    /// platform actually reports.
    public var hasPreciseScrollingDeltas: Bool {
        scrollSource == .finger || scrollSource == .continuous
    }

    // Keyboard
    public var keyCode: KeyCode
    /// Composed text for this key event, or nil. Produced by the platform's
    /// input method — never derived from `keyCode`, which cannot account for
    /// layout, dead keys, or composition.
    public var characters: String?
    /// Whether this key event came from auto-repeat rather than a fresh press.
    public var isARepeat: Bool

    // Coalescing
    /// The earlier samples this event merged, oldest first, in the same
    /// coordinate space as `location`.
    ///
    /// Continuous input reaches a scene once per frame: pointer and touch
    /// motion, scrolling, and magnify and rotate changes that arrive between
    /// two frames are delivered as one event carrying the newest sample, with
    /// the samples before it here, the way a web page reads
    /// `getCoalescedEvents()`. A drawing view reads them to follow the whole
    /// stroke; everything else reads the event itself. Empty for discrete
    /// input and for motion that arrived alone.
    public var coalescedEvents: [Event] = []

    public init(
        type: EventType,
        modifierFlags: EventModifierFlags = [],
        location: Point = Point(x: 0, y: 0),
        timestampNanoseconds: UInt64 = 0,
        deviceID: InputDeviceID = .primary,
        sequenceID: InputSequenceID = .primaryPointer,
        button: PointerButton = .left,
        activeButtons: PointerButtonMask = [],
        pressure: Double = 0,
        pointerTool: PointerTool = .unknown,
        clickCount: Int = 0,
        scrollDeltaX: Double = 0,
        scrollDeltaY: Double = 0,
        scrollSource: ScrollSource = .unknown,
        scrollDetentsX: Double = 0,
        scrollDetentsY: Double = 0,
        scrollPhase: ScrollPhase = .none,
        scrollMomentumPhase: ScrollPhase = .none,
        deliversScrollMomentum: Bool = false,
        magnification: Double = 0,
        rotation: Double = 0,
        keyCode: KeyCode = .unknown,
        characters: String? = nil,
        isARepeat: Bool = false
    ) {
        self.type = type
        self.modifierFlags = modifierFlags
        self.location = location
        self.timestampNanoseconds = timestampNanoseconds
        self.deviceID = deviceID
        self.sequenceID = sequenceID
        self.button = button
        self.activeButtons = activeButtons
        self.pressure = pressure.isFinite ? min(max(0, pressure), 1) : 0
        self.pointerTool = pointerTool
        self.clickCount = clickCount
        self.scrollDeltaX = scrollDeltaX
        self.scrollDeltaY = scrollDeltaY
        self.scrollSource = scrollSource
        self.scrollDetentsX = scrollDetentsX
        self.scrollDetentsY = scrollDetentsY
        self.scrollPhase = scrollPhase
        self.scrollMomentumPhase = scrollMomentumPhase
        self.deliversScrollMomentum = deliversScrollMomentum
        self.magnification = magnification.isFinite ? magnification : 0
        self.rotation = rotation.isFinite ? rotation : 0
        self.keyCode = keyCode
        self.characters = characters
        self.isARepeat = isARepeat
    }

    /// Whether this event routes by hit testing (pointer-like) rather than to
    /// the first responder (keyboard-like).
    public var isPointerEvent: Bool {
        switch type {
        case .pointerDown, .pointerUp, .pointerMoved, .pointerDragged,
            .pointerEntered, .pointerExited, .scrollWheel,
            .pointerCancelled, .magnify, .rotate,
            .touchDown, .touchMoved, .touchUp, .touchCancelled:
            true
        case .action, .keyDown, .keyUp, .flagsChanged:
            false
        }
    }

    public var isKeyEvent: Bool {
        switch type {
        case .keyDown, .keyUp, .flagsChanged: true
        default: false
        }
    }

    /// The same event with `location`, and the location of every coalesced
    /// sample, converted by `convert`. Dispatch converts through the view tree
    /// with the same function for the event and its history.
    public func relocated(by convert: (Point) -> Point) -> Event {
        var copy = self
        copy.location = convert(location)
        copy.coalescedEvents = coalescedEvents.map {
            var sample = $0
            sample.location = convert($0.location)
            return sample
        }
        return copy
    }

    /// Whether the event is continuous input, which waits for the scene's
    /// next frame and merges with the samples before it.
    package var isContinuous: Bool {
        switch type {
        case .pointerMoved, .pointerDragged, .touchMoved:
            true
        case .scrollWheel, .magnify, .rotate:
            scrollPhase == .none || scrollPhase == .changed
        default:
            false
        }
    }

    /// `next` merged into this event, or `nil` when the two are not samples
    /// of the same continuous input: motion of the same pointer with the
    /// same buttons and modifiers, or changes of the same scroll or gesture.
    /// The merged event is `next`, with this event's samples before it.
    package func coalescing(_ next: Event) -> Event? {
        guard isContinuous, next.isContinuous, type == next.type,
            deviceID == next.deviceID, sequenceID == next.sequenceID,
            modifierFlags == next.modifierFlags
        else { return nil }
        var merged = next
        var sample = self
        sample.coalescedEvents = []
        merged.coalescedEvents = coalescedEvents + [sample] + next.coalescedEvents
        switch type {
        case .pointerMoved, .pointerDragged, .touchMoved:
            guard activeButtons == next.activeButtons, pointerTool == next.pointerTool
            else { return nil }
        case .scrollWheel:
            guard scrollSource == next.scrollSource, scrollPhase == next.scrollPhase,
                scrollMomentumPhase == next.scrollMomentumPhase
            else { return nil }
            merged.scrollDeltaX = scrollDeltaX + next.scrollDeltaX
            merged.scrollDeltaY = scrollDeltaY + next.scrollDeltaY
            merged.scrollDetentsX = scrollDetentsX + next.scrollDetentsX
            merged.scrollDetentsY = scrollDetentsY + next.scrollDetentsY
        case .magnify:
            guard scrollPhase == next.scrollPhase else { return nil }
            merged.magnification = (1 + magnification) * (1 + next.magnification) - 1
        case .rotate:
            guard scrollPhase == next.scrollPhase else { return nil }
            merged.rotation = rotation + next.rotation
        default:
            return nil
        }
        return merged
    }
}
