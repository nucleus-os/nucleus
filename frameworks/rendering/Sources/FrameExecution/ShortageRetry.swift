/// When a renderer that had no room for something asks its host to try again.
///
/// Room comes back when the device finishes work, which nobody announces, or
/// when another program lets go of memory, which nobody can see. So it is
/// tried again after a while, and after twice as long each time it still
/// fails.
package struct ShortageRetry {
    private static let firstDelay: UInt64 = 4_000_000
    private static let longestDelay: UInt64 = 1_000_000_000

    private var due: ContinuousClock.Instant?
    private var delay = firstDelay

    package init() {}

    /// Something still lacks room at `now`. The try already due stays so.
    package mutating func lacksRoom(at now: ContinuousClock.Instant) {
        guard due == nil else { return }
        due = now.advanced(by: .nanoseconds(delay))
        delay = min(delay * 2, Self.longestDelay)
    }

    /// Nothing lacks room.
    package mutating func hasRoom() { self = ShortageRetry() }

    /// How many nanoseconds are left at `now` until another try is due; nil
    /// while none is.
    package func remaining(at now: ContinuousClock.Instant) -> UInt64? {
        due.map { due in
            let left = now.duration(to: due).components
            guard left.seconds >= 0, left.attoseconds >= 0 else { return 0 }
            return UInt64(left.seconds) * 1_000_000_000
                + UInt64(left.attoseconds / 1_000_000_000)
        }
    }

    /// Whether another try is due at `now`, which this then starts.
    package mutating func start(at now: ContinuousClock.Instant) -> Bool {
        guard let due, due <= now else { return false }
        self.due = nil
        return true
    }
}
