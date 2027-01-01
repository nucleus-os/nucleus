@_exported import BitmeadowInput
public import BitmeadowGeometry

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

    /// The physical position of the key, independent of composed text.
    public var keyCode: PhysicalKey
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
    /// `getCoalescedEvents()`. A sample carries its own change; the event
    /// carries the sum. A drawing view reads them to follow the whole
    /// stroke; everything else reads the event itself. Empty for discrete
    /// input and for motion that arrived alone.
    public var coalescedEvents: [Event] = []

    /// Creates an event with independent physical key and text payloads.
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
        keyCode: PhysicalKey = .unknown,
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
        switch type {
        case .pointerMoved, .pointerDragged, .touchMoved:
            guard activeButtons == next.activeButtons, pointerTool == next.pointerTool
            else { return nil }
        case .scrollWheel:
            guard scrollSource == next.scrollSource, scrollPhase == next.scrollPhase,
                scrollMomentumPhase == next.scrollMomentumPhase
            else { return nil }
            // This event sums the samples before it. Its own is what is left.
            for earlier in coalescedEvents {
                sample.scrollDeltaX -= earlier.scrollDeltaX
                sample.scrollDeltaY -= earlier.scrollDeltaY
                sample.scrollDetentsX -= earlier.scrollDetentsX
                sample.scrollDetentsY -= earlier.scrollDetentsY
            }
            merged.scrollDeltaX = scrollDeltaX + next.scrollDeltaX
            merged.scrollDeltaY = scrollDeltaY + next.scrollDeltaY
            merged.scrollDetentsX = scrollDetentsX + next.scrollDetentsX
            merged.scrollDetentsY = scrollDetentsY + next.scrollDetentsY
        case .magnify:
            guard scrollPhase == next.scrollPhase else { return nil }
            for earlier in coalescedEvents {
                sample.magnification =
                    (1 + sample.magnification) / (1 + earlier.magnification) - 1
            }
            merged.magnification = (1 + magnification) * (1 + next.magnification) - 1
        case .rotate:
            guard scrollPhase == next.scrollPhase else { return nil }
            for earlier in coalescedEvents { sample.rotation -= earlier.rotation }
            merged.rotation = rotation + next.rotation
        default:
            return nil
        }
        merged.coalescedEvents = coalescedEvents + [sample] + next.coalescedEvents
        return merged
    }
}
