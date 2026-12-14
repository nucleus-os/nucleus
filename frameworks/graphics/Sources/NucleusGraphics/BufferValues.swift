public struct BufferID: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

public struct BufferPixelSize: Equatable, Sendable {
    public var width: UInt32
    public var height: UInt32

    public init(width: UInt32 = 0, height: UInt32 = 0) {
        self.width = width
        self.height = height
    }
}

/// Buffer-local pixels. Floating point is required by wp_viewport source crops.
public struct BufferPixelRect: Equatable, Sendable {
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
