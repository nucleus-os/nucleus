/// The submissions a device has not been seen to finish, oldest first, and
/// when each was made. Serials only grow, and one queue finishes them in
/// order, so a finished serial finishes every submission before it.
package struct UnfinishedSubmissions {
    private var entries: [(serial: UInt64, submitted: ContinuousClock.Instant)] = []
    /// The first entry not yet finished.
    private var head = 0

    package init() {}

    /// When the oldest unfinished submission was made; nil when none is.
    package var oldestSubmitted: ContinuousClock.Instant? {
        head < entries.count ? entries[head].submitted : nil
    }

    /// The submission `serial` was made at `instant`.
    package mutating func submitted(_ serial: UInt64, at instant: ContinuousClock.Instant) {
        entries.append((serial, instant))
    }

    /// The device finished every submission through `serial`.
    package mutating func finished(through serial: UInt64) {
        while head < entries.count, entries[head].serial <= serial { head += 1 }
        if head == entries.count {
            entries.removeAll(keepingCapacity: true)
            head = 0
        } else if head * 2 > entries.count {
            entries.removeFirst(head)
            head = 0
        }
    }

    /// Nothing submitted is left unfinished: the device is idle or gone.
    package mutating func removeAll() {
        entries.removeAll(keepingCapacity: true)
        head = 0
    }
}
