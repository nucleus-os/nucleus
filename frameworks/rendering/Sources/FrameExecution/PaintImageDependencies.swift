package enum ImageDecodeFailure: Error, Sendable, Equatable, Hashable {
    case unreadableInput
    case unsupportedFormat
    case invalidDimensions
    case limitExceeded
    case decodeFailure
    case cancellation
    case uploadFailure
}

package enum ImageResourcePhase: Sendable, Equatable, Hashable {
    case registered(generation: UInt64)
    case decoding(generation: UInt64)
    case ready(generation: UInt64)
    case failed(generation: UInt64, reason: ImageDecodeFailure)

    package var generation: UInt64 {
        switch self {
        case .registered(let generation),
            .decoding(let generation),
            .ready(let generation),
            .failed(let generation, _):
            generation
        }
    }
}

package struct ImageDependencyVersion: Sendable, Equatable, Hashable {
    package var handle: UInt64
    package var version: UInt64
    package var phase: ImageResourcePhase

    package init(handle: UInt64, version: UInt64, phase: ImageResourcePhase) {
        self.handle = handle
        self.version = version
        self.phase = phase
    }
}

package struct PaintImageDependencies: Sendable, Equatable, Hashable {
    package var versions: [ImageDependencyVersion]
    /// The headroom a dependency's gain map renders to; nil when none has one,
    /// so the headroom changing redraws only paint that shows a gain map.
    package var headroom: Float?

    package init(versions: [ImageDependencyVersion] = [], headroom: Float? = nil) {
        self.versions = versions
        self.headroom = headroom
    }
}
