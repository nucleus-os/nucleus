public import BitmeadowGeometry
public import BitmeadowInput
public import BitmeadowWindowing

public struct SeatID: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

public struct DeviceID: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

public struct InputSequenceID: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

public enum InputEventKind: Sendable, Equatable {
    case pointerEnter
    case pointerLeave
    case pointerMotion
    case pointerButtonDown
    case pointerButtonUp
    case pointerAxis
    case keyDown
    case keyUp
    case keyboardEnter
    case keyboardLeave
    case touchDown
    case touchMotion
    case touchUp
    case touchCancel
    case tabletToolEnter
    case tabletToolLeave
    case tabletToolMotion
    case tabletToolButtonDown
    case tabletToolButtonUp
    /// A two-finger pinch: `magnification` and `rotation` carry its change,
    /// and `scrollPhase` where it falls in the gesture.
    case pinch
    case focusGained
    case focusLost
    case textPreedit
    case textCommit
}

public struct InputModifierFlags: OptionSet, Sendable {
    public var rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let shift = InputModifierFlags(rawValue: 1 << 0)
    public static let control = InputModifierFlags(rawValue: 1 << 1)
    public static let option = InputModifierFlags(rawValue: 1 << 2)
    public static let command = InputModifierFlags(rawValue: 1 << 3)
    public static let capsLock = InputModifierFlags(rawValue: 1 << 4)
    public static let numericPad = InputModifierFlags(rawValue: 1 << 5)
    public static let function = InputModifierFlags(rawValue: 1 << 6)
}

public struct PointerButtonCode: RawRepresentable, Hashable, Sendable {
    public var rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let left = PointerButtonCode(rawValue: 0)
    public static let right = PointerButtonCode(rawValue: 1)
    public static let middle = PointerButtonCode(rawValue: 2)
    public static let back = PointerButtonCode(rawValue: 3)
    public static let forward = PointerButtonCode(rawValue: 4)
}

public struct PointerButtonSet: OptionSet, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }

    public static func button(_ button: PointerButtonCode) -> PointerButtonSet {
        guard button.rawValue < 64 else { return [] }
        return PointerButtonSet(rawValue: 1 << button.rawValue)
    }
}

public enum PointerToolKind: Sendable, Equatable {
    case unknown
    case mouse
    case finger
    case stylus
    case eraser
}

public enum InputScrollSource: Sendable, Equatable {
    case unknown
    case wheel
    case finger
    case continuous
    case wheelTilt
}

/// Where a scroll or gesture sample falls in its touch sequence.
public enum InputScrollPhase: Sendable, Equatable {
    /// Not part of a touch sequence: a wheel or a continuous device.
    case none
    /// Fingers came to rest on the trackpad with no motion yet: a sequence
    /// may begin. A scroll view gliding from an earlier fling stops.
    case mayBegin
    case began
    case changed
    case ended
    case cancelled
}

/// A process- and platform-neutral input record. Platform adapters resolve
/// native codes before constructing this value; UI adapters decide how to
/// deliver it into their responder model.
public struct ApplicationInputEvent: Sendable, Equatable {
    public var kind: InputEventKind
    public var surfaceID: SurfaceID?
    public var seatID: SeatID
    public var deviceID: DeviceID
    public var sequenceID: InputSequenceID
    public var location: Point
    public var timestampNanoseconds: UInt64
    public var modifiers: InputModifierFlags
    public var button: PointerButtonCode
    public var activeButtons: PointerButtonSet
    public var pointerTool: PointerToolKind
    public var pressure: Double
    public var scrollX: Double
    public var scrollY: Double
    public var scrollSource: InputScrollSource
    public var scrollDetentsX: Double
    public var scrollDetentsY: Double
    public var scrollPhase: InputScrollPhase
    public var key: PhysicalKey
    public var text: String?
    public var isRepeat: Bool
    /// A pinch's change in scale: the content's scale multiplies by
    /// `1 + magnification`.
    public var magnification: Double
    /// A pinch's change in angle, in degrees, counterclockwise positive.
    public var rotation: Double

    public init(
        kind: InputEventKind,
        surfaceID: SurfaceID? = nil,
        seatID: SeatID = SeatID(rawValue: 0),
        deviceID: DeviceID = DeviceID(rawValue: 0),
        sequenceID: InputSequenceID = InputSequenceID(rawValue: 0),
        location: Point = Point(),
        timestampNanoseconds: UInt64 = 0,
        modifiers: InputModifierFlags = [],
        button: PointerButtonCode = .left,
        activeButtons: PointerButtonSet = [],
        pointerTool: PointerToolKind = .unknown,
        pressure: Double = 0,
        scrollX: Double = 0,
        scrollY: Double = 0,
        scrollSource: InputScrollSource = .unknown,
        scrollDetentsX: Double = 0,
        scrollDetentsY: Double = 0,
        scrollPhase: InputScrollPhase = .none,
        key: PhysicalKey = .unknown,
        text: String? = nil,
        isRepeat: Bool = false,
        magnification: Double = 0,
        rotation: Double = 0
    ) {
        self.kind = kind
        self.surfaceID = surfaceID
        self.seatID = seatID
        self.deviceID = deviceID
        self.sequenceID = sequenceID
        self.location = location
        self.timestampNanoseconds = timestampNanoseconds
        self.modifiers = modifiers
        self.button = button
        self.activeButtons = activeButtons
        self.pointerTool = pointerTool
        self.pressure = pressure.isFinite ? min(max(0, pressure), 1) : 0
        self.scrollX = scrollX
        self.scrollY = scrollY
        self.scrollSource = scrollSource
        self.scrollDetentsX = scrollDetentsX
        self.scrollDetentsY = scrollDetentsY
        self.scrollPhase = scrollPhase
        self.key = key
        self.text = text
        self.isRepeat = isRepeat
        self.magnification = magnification
        self.rotation = rotation
    }
}

@MainActor
package protocol ApplicationEventSink: AnyObject {
    func receive(_ event: ApplicationInputEvent)
}
