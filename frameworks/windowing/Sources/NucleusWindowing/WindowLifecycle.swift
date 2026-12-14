public struct SurfaceID: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

public struct SurfaceLogicalSize: Equatable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double = 0, height: Double = 0) {
        self.width = width
        self.height = height
    }
}

public struct SurfaceLogicalRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double = 0, y: Double = 0, width: Double = 0, height: Double = 0) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
}

public struct GlobalLogicalRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double = 0, y: Double = 0, width: Double = 0, height: Double = 0) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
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

@MainActor
public protocol WindowLifecycleSink: AnyObject {
    func receive(_ update: WindowLifecycleUpdate)
}
