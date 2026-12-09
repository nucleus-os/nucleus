// GPU zones from a backend's timestamps: backend-agnostic (ticks and a frequency, no GPU API
// types), so Metal and a future Vulkan backend show up alike.

internal import NucleusSynchronization
internal import TracyBridge

/// One GPU timestamp: the end of the section `label` (or the frame's start), in GPU ticks.
public struct GPUTimestamp: Sendable {
    public var label: String
    public var ticks: UInt64

    public init(label: String, ticks: UInt64) {
        self.label = label
        self.ticks = ticks
    }
}

/// Turns each frame's GPU timestamps into Tracy GPU zones, in one Tracy GPU context created on
/// the first submission. Owned by the renderer that reads the timestamps.
public struct GPUProfiler: ~Copyable {
    private var context: UInt8?
    private var nextQuery: UInt16 = 0

    public init() {}

    /// `timestamps[0]` is the frame's start and `timestamps[i]` the end of section
    /// `timestamps[i].label`; sections labelled `start…` or with no duration are skipped.
    /// `frequency` is the GPU clock in Hz; `clockNow`, the GPU clock now, calibrates the context
    /// on the first call (the frame's start is used when it is nil).
    public mutating func submit(
        name: String, timestamps: Span<GPUTimestamp>, frequency: Double, clockNow: UInt64? = nil
    ) {
        guard Profile.isEnabled, timestamps.count >= 2, frequency > 0 else { return }
        if context == nil {
            context = Self.newContext(
                name: name, now: Int64(clockNow ?? timestamps[0].ticks),
                period: Float(1e9 / frequency))
        }
        guard let context else { return }
        for i in 1..<timestamps.count {
            let (start, end) = (timestamps[i - 1].ticks, timestamps[i].ticks)
            let label = timestamps[i].label
            if label.hasPrefix("start") || end <= start { continue }
            let (startQuery, endQuery) = (nextQuery, nextQuery &+ 1)
            nextQuery &+= 2
            label.withCString {
                unsafe swift_tracy_gpu_zone(
                    context, startQuery, endQuery, Int64(start), Int64(end), $0, label.utf8.count)
            }
        }
    }

    /// Tracy numbers GPU contexts 0…254 for the whole process.
    private static let contexts = Lock<UInt8>(0)

    private static func newContext(name: String, now: Int64, period: Float) -> UInt8? {
        let context: UInt8? = contexts.withLock { next in
            guard next < 255 else { return nil }
            defer { next += 1 }
            return next
        }
        guard let context else { return nil }
        name.withCString {
            unsafe swift_tracy_gpu_new_context(context, now, period, $0, name.utf8.count)
        }
        return context
    }
}
