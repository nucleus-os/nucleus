package enum ImageDecodeFailure: Error, Sendable, Equatable, Hashable {
    case unreadableInput
    case unsupportedFormat
    case invalidDimensions
    case limitExceeded
    case decodeFailure
    case cancellation
    case uploadFailure
}

enum ImageResourcePhase: Sendable, Equatable, Hashable {
    case registered(generation: UInt64)
    case decoding(generation: UInt64)
    case ready(generation: UInt64)
    case failed(generation: UInt64, reason: ImageDecodeFailure)

    var generation: UInt64 {
        switch self {
        case .registered(let generation),
            .decoding(let generation),
            .ready(let generation),
            .failed(let generation, _):
            generation
        }
    }
}

struct ImageDependencyVersion: Sendable, Equatable, Hashable {
    var handle: UInt64
    var version: UInt64
    var phase: ImageResourcePhase
}

struct PaintImageDependencies: Sendable, Equatable, Hashable {
    var versions: [ImageDependencyVersion] = []
    /// The headroom a dependency's gain map renders to; nil when none has one,
    /// so the headroom changing redraws only paint that shows a gain map.
    var headroom: Float?
}
