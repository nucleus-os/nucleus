#if os(Linux) || os(Android) || os(Windows)
internal import Vulkan

extension Composer {
    /// From when on the device's time counts for a submission. It ends when the
    /// device is done with it.
    package enum Timing: Sendable {
        /// Once the device takes it, whatever else still runs.
        case whole
        /// Once the device is done with the frame's paintings, which were
        /// submitted right before. Their own time ends there, so that the two
        /// add up without counting anything twice.
        case afterPaintings
    }

    /// How long the device drew a submission.
    package struct Time: Equatable, Sendable {
        package struct Pass: Equatable, Sendable {
            /// The `CompositionImage.id` of what it drew into.
            package let image: UInt64
            package let width: Int32
            package let height: Int32
            /// From when the pass before it was done.
            package internal(set) var nanoseconds: UInt64 = 0
        }

        package let serial: UInt64
        package let timing: Timing
        /// Nil where the device has no clock.
        package let nanoseconds: UInt64?
        /// In the order they were drawn; empty unless `timesPasses`.
        package let passes: [Pass]
    }
}

/// Times one submission after the other of a slot, in its own commands.
@safe final class SubmissionTimer {
    /// Of a submission with more passes, none is timed: a partial list would say
    /// that the wrong one came last.
    static let passLimit = 64

    /// The submission is the first span, and its passes are the ones after.
    /// Nil where the device has no clock.
    private let timestamps: VulkanTimestamps?
    private var timing = Composer.Timing.whole
    private var passes: [Composer.Time.Pass] = []

    init(_ device: VulkanDeviceLifetime) {
        timestamps = VulkanTimestamps(device, spans: 1 + Self.passLimit)
    }

    /// Begin a submission, whose commands these are the first of. `passes` are
    /// those to be timed.
    func begin(
        _ timing: Composer.Timing, _ passes: [Composer.Time.Pass], in buffer: VK.CommandBuffer
    ) {
        self.timing = timing
        self.passes = passes.count <= Self.passLimit ? passes : []
        timestamps?.reset(1 + self.passes.count, in: buffer)
        switch timing {
        case .whole: timestamps?.begin(0, after: .topOfPipeBit, in: buffer)
        case .afterPaintings: timestamps?.begin(0, after: .bottomOfPipeBit, in: buffer)
        }
    }

    // A pass begins once the one before it is done, so that no time counts for
    // both.

    func beginPass(_ index: Int, in buffer: VK.CommandBuffer) {
        guard passes.indices.contains(index) else { return }
        timestamps?.begin(1 + index, after: .bottomOfPipeBit, in: buffer)
    }

    func endPass(_ index: Int, in buffer: VK.CommandBuffer) {
        guard passes.indices.contains(index) else { return }
        timestamps?.end(1 + index, after: .bottomOfPipeBit, in: buffer)
    }

    func end(in buffer: VK.CommandBuffer) {
        timestamps?.end(0, after: .bottomOfPipeBit, in: buffer)
    }

    /// How long the submission took, which was `serial` and completed.
    func time(of serial: UInt64) -> Composer.Time {
        guard let spans = timestamps?.elapsed(1 + passes.count) else {
            return Composer.Time(serial: serial, timing: timing, nanoseconds: nil, passes: [])
        }
        for index in passes.indices { passes[index].nanoseconds = spans[1 + index] }
        return Composer.Time(
            serial: serial, timing: timing, nanoseconds: spans[0], passes: passes)
    }
}
#endif
