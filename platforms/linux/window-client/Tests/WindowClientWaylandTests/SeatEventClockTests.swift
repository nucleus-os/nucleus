import Testing

@testable import BitmeadowWindowClientWayland

@Suite struct SeatEventClockTests {
    private static let second: UInt64 = 1_000_000_000

    /// A client that stalled reads several events at once, and they keep the
    /// spacing the compositor gave them.
    @Test func eventsReadTogetherKeepTheirSpacing() {
        var clock = SeatEventClock()
        let now = 50 * Self.second
        let times = [49_900, 49_908, 49_916].map { (time: UInt32) in
            clock.nanoseconds(of: time, readAt: now + UInt64(time % 10) * 1_000)
        }
        #expect(times == [49_900_000_000, 49_908_000_000, 49_916_000_000])
    }

    @Test func spacingSurvivesTheWrapOfTheCompositorsMilliseconds() {
        var clock = SeatEventClock()
        let wrap = UInt64(1) << 32
        let before = clock.nanoseconds(
            of: UInt32(truncatingIfNeeded: wrap - 4), readAt: (wrap - 3) * 1_000_000)
        let after = clock.nanoseconds(
            of: UInt32(truncatingIfNeeded: wrap + 4), readAt: (wrap + 5) * 1_000_000)
        #expect(after - before == 8_000_000)
        #expect(before == (wrap - 4) * 1_000_000)
    }

    /// A compositor may count from any base. The first event happens as it is
    /// read, and the rest keep their distance from it.
    @Test func anotherBaseMapsOntoTheMonotonicClock() {
        var clock = SeatEventClock()
        let now = 90_000 * Self.second
        let times = [1_000, 1_100, 1_200].map { (time: UInt32) in
            clock.nanoseconds(of: time, readAt: now)
        }
        #expect(times == [now, now + 100_000_000, now + 200_000_000])
    }
}
