public import NucleusGraphics
public import NucleusWindowing

public struct OutputID: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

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

public struct OutputPixelSize: Equatable, Sendable {
    public var width: UInt32
    public var height: UInt32

    public init(width: UInt32 = 0, height: UInt32 = 0) {
        self.width = width
        self.height = height
    }
}

public struct OutputPixelRect: Equatable, Sendable {
    public var x: Int32
    public var y: Int32
    public var width: UInt32
    public var height: UInt32

    public init(x: Int32 = 0, y: Int32 = 0, width: UInt32 = 0, height: UInt32 = 0) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Int64 { Int64(x) + Int64(width) }
    public var maxY: Int64 { Int64(y) + Int64(height) }
    public var isEmpty: Bool { width == 0 || height == 0 }
}

/// The sole global-logical → output-pixel projection. The output origin and
/// fractional scale travel together so callers cannot apply only half of it.
public struct GlobalToOutputTransform: Equatable, Sendable {
    public var outputLogicalOriginX: Double
    public var outputLogicalOriginY: Double
    public var scale: Double

    public init(outputLogicalOriginX: Double, outputLogicalOriginY: Double, scale: Double) {
        self.outputLogicalOriginX = outputLogicalOriginX
        self.outputLogicalOriginY = outputLogicalOriginY
        self.scale = scale
    }

    public func x(_ globalX: Double) -> Double {
        (globalX - outputLogicalOriginX) * scale
    }

    public func y(_ globalY: Double) -> Double {
        (globalY - outputLogicalOriginY) * scale
    }

    public func rect(_ global: GlobalLogicalRect) -> OutputPixelRect {
        guard outputLogicalOriginX.isFinite,
            outputLogicalOriginY.isFinite,
            scale.isFinite,
            scale > 0,
            global.x.isFinite,
            global.y.isFinite,
            global.width.isFinite,
            global.height.isFinite
        else { return OutputPixelRect() }

        return OutputPixelRect(
            x: saturatedInt32(x(global.x), rounding: .down),
            y: saturatedInt32(y(global.y), rounding: .down),
            width: saturatedExtent(global.width * scale),
            height: saturatedExtent(global.height * scale))
    }
}

private func saturatedInt32(
    _ value: Double,
    rounding rule: FloatingPointRoundingRule
) -> Int32 {
    guard !value.isNaN else { return 0 }
    let rounded = value.rounded(rule)
    if rounded <= Double(Int32.min) { return .min }
    if rounded >= Double(Int32.max) { return .max }
    return Int32(rounded)
}

private func saturatedExtent(_ value: Double) -> UInt32 {
    guard value.isFinite, value > 0 else {
        return value == .infinity ? .max : 0
    }
    let rounded = value.rounded(.up)
    if rounded >= Double(UInt32.max) { return .max }
    return UInt32(rounded)
}

public protocol OutputTopologyProvider: AnyObject, Sendable {
    var outputs: [OutputDescriptor] { get }
}
