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

/// How a client turned a picture before storing it in a buffer: a mirroring
/// left to right first, then quarter turns counter-clockwise. The raw values
/// are `wl_output.transform`'s.
package enum BufferTransform: UInt8, Sendable {
    case none
    case quarter
    case half
    case threeQuarters
    case mirrored
    case mirroredQuarter
    case mirroredHalf
    case mirroredThreeQuarters

    /// Whether the picture's rows are the buffer's columns.
    package var swapsAxes: Bool { rawValue % 2 == 1 }

    /// The transform that undoes this one. Every mirrored one undoes itself.
    package var inverse: BufferTransform {
        switch self {
        case .quarter: .threeQuarters
        case .threeQuarters: .quarter
        default: self
        }
    }

    /// Where the point (`x`, `y`) of a `width` × `height` picture lies in the
    /// buffer that stores it.
    package func apply(
        x: Double, y: Double, width: Double, height: Double
    ) -> (x: Double, y: Double) {
        switch self {
        case .none: (x, y)
        case .quarter: (y, width - x)
        case .half: (width - x, height - y)
        case .threeQuarters: (height - y, x)
        case .mirrored: (width - x, y)
        case .mirroredQuarter: (y, x)
        case .mirroredHalf: (x, height - y)
        case .mirroredThreeQuarters: (height - y, width - x)
        }
    }

    /// Where `rect` of a `width` × `height` picture lies in its buffer.
    package func apply(
        to rect: BufferPixelRect, width: Double, height: Double
    ) -> BufferPixelRect {
        if self == .none { return rect }
        let first = apply(x: rect.x, y: rect.y, width: width, height: height)
        let last = apply(
            x: rect.x + rect.width, y: rect.y + rect.height, width: width, height: height)
        return BufferPixelRect(
            x: min(first.x, last.x), y: min(first.y, last.y),
            width: swapsAxes ? rect.height : rect.width,
            height: swapsAxes ? rect.width : rect.height)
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
