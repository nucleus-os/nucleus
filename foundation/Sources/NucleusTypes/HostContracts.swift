public import NucleusGeometry
public import NucleusInput
import Swift

// MARK: - Stable host identities

public struct SurfaceID: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

public struct OutputID: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

public struct SeatID: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

public struct DeviceID: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

public struct BufferID: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

public struct InputSequenceID: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

// MARK: - Output and presentation values

public enum OutputTransform: Sendable, CaseIterable {
    case normal
    case rotate90
    case rotate180
    case rotate270
    case flipped
    case flipped90
    case flipped180
    case flipped270
}

public struct OutputScale: Equatable, Sendable {
    public var pointsToPixels: Double

    public init(pointsToPixels: Double) {
        precondition(pointsToPixels.isFinite && pointsToPixels > 0)
        self.pointsToPixels = pointsToPixels
    }

    public static let one = OutputScale(pointsToPixels: 1)
}

public struct RefreshRate: Equatable, Sendable {
    public var millihertz: UInt32

    public init(millihertz: UInt32) {
        precondition(millihertz > 0)
        self.millihertz = millihertz
    }
}

public enum ColorPrimaries: Sendable {
    case sRGB
    case displayP3
    case rec2020
}

public enum TransferFunction: Sendable {
    case sRGB
    case linear
    case perceptualQuantizer
    case hybridLogGamma
}

public struct ColorDescription: Equatable, Sendable {
    public var primaries: ColorPrimaries
    public var transferFunction: TransferFunction

    public init(
        primaries: ColorPrimaries = .sRGB,
        transferFunction: TransferFunction = .sRGB
    ) {
        self.primaries = primaries
        self.transferFunction = transferFunction
    }
}

public struct OutputDescriptor: Equatable, Sendable {
    public var id: OutputID
    public var name: String
    public var logicalFrame: GlobalLogicalRect
    public var pixelSize: OutputPixelSize
    public var scale: OutputScale
    public var transform: OutputTransform
    public var refreshRate: RefreshRate
    public var color: ColorDescription

    public init(
        id: OutputID,
        name: String,
        logicalFrame: GlobalLogicalRect,
        pixelSize: OutputPixelSize,
        scale: OutputScale,
        transform: OutputTransform = .normal,
        refreshRate: RefreshRate,
        color: ColorDescription = ColorDescription()
    ) {
        self.id = id
        self.name = name
        self.logicalFrame = logicalFrame
        self.pixelSize = pixelSize
        self.scale = scale
        self.transform = transform
        self.refreshRate = refreshRate
        self.color = color
    }
}

public struct DamageRegion: Equatable, Sendable {
    public var rects: [OutputPixelRect]
    public init(rects: [OutputPixelRect] = []) { self.rects = rects }
}

public struct SynchronizationToken: RawRepresentable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

// MARK: - Role-neutral application input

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

public enum WindowLifecycleEvent: Sendable {
    case created
    case shown
    case hidden
    case focused
    case unfocused
    case closeRequested
    case destroyed
}

public struct WindowLifecycleUpdate: Sendable {
    public var surfaceID: SurfaceID
    public var event: WindowLifecycleEvent
    public var logicalFrame: SurfaceLogicalRect

    public init(
        surfaceID: SurfaceID,
        event: WindowLifecycleEvent,
        logicalFrame: SurfaceLogicalRect
    ) {
        self.surfaceID = surfaceID
        self.event = event
        self.logicalFrame = logicalFrame
    }
}

public enum RenderUploadKind: Sendable {
    case image
    case pixels
    case paintCommands
    case runtimeEffect
}

public struct RenderUpload: Sendable {
    public var bufferID: BufferID
    public var kind: RenderUploadKind
    public var bytes: [UInt8]

    public init(bufferID: BufferID, kind: RenderUploadKind, bytes: [UInt8]) {
        self.bufferID = bufferID
        self.kind = kind
        self.bytes = bytes
    }
}
