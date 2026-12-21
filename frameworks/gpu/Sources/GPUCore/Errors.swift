// Failures and measurements.

public enum GPUError: Error, Sendable {
    /// No GPU, or one without the required features (Metal 4).
    case deviceUnavailable(String)
    /// The resource is unavailable on this device or its descriptor is unsupported.
    case invalidResource
    case allocationFailed(label: String, bytes: Int)
    case shaderLibrary(String)
    case pipeline(name: String, message: String)
    case surface(String)
}

/// GPU time of one section of the last resolved frame: from the previous timestamp to this one.
@frozen public struct PassTiming: BitwiseCopyable, Sendable {
    public let label: StaticString
    public let milliseconds: Float
    public init(label: StaticString, milliseconds: Float) {
        self.label = label
        self.milliseconds = milliseconds
    }
}

@frozen public struct FrameStats: BitwiseCopyable, Sendable {
    /// GPU time of the last completed frame that did work.
    public var gpuMilliseconds: Float
    public init(gpuMilliseconds: Float) { self.gpuMilliseconds = gpuMilliseconds }
}

/// One raw GPU timestamp of a resolved frame: the end of section `label` (index 0: the frame's
/// start), in GPU ticks.
@frozen public struct GPUTick: BitwiseCopyable, Sendable {
    public let label: StaticString
    public let ticks: UInt64
    public init(label: StaticString, ticks: UInt64) {
        self.label = label
        self.ticks = ticks
    }
}
