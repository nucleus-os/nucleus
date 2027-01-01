/// The compositor's input times on this process's monotonic clock.
///
/// Wayland stamps input in milliseconds from a base it leaves undefined, and
/// wraps them at 32 bits. The time the client reads an event at is no
/// substitute: one that fell behind reads a run of events microseconds apart,
/// and a speed measured between them is thousands of times too high. Events
/// here stay as far apart as the compositor reported them.
package struct SeatEventClock {
    /// How far the compositor's clock runs behind this process's, in
    /// milliseconds, fixed at the first event: revising it would move later
    /// events against earlier ones. Every compositor in use stamps from the
    /// monotonic clock, so this is zero for them.
    private var offset: UInt32?

    package init() {}

    /// The monotonic nanoseconds of `time`, an event's own milliseconds, read
    /// at `now`.
    package mutating func nanoseconds(of time: UInt32, readAt now: UInt64) -> UInt64 {
        let nowMilliseconds = now / 1_000_000
        let behind = UInt32(truncatingIfNeeded: nowMilliseconds) &- time
        // A first event an hour old is another clock's, taken to happen as it
        // is read. Otherwise the event only waited to be read.
        let base = offset ?? (behind < 3_600_000 ? 0 : behind)
        offset = base
        let waited = Int64(Int32(bitPattern: behind &- base))
        return UInt64(max(0, Int64(nowMilliseconds) - waited)) * 1_000_000
    }
}
