import TimeConversion

let durations: [(Duration, UInt64)] = [
    (.seconds(-1), 0),
    (.zero, 0),
    (Duration(secondsComponent: 0, attosecondsComponent: 1_999_999_999), 1),
    (.milliseconds(700), 700_000_000),
    (.seconds(18_446_744_073 as Int64) + .nanoseconds(709_551_614), .max - 1),
    (.seconds(18_446_744_073 as Int64) + .nanoseconds(709_551_616), .max),
    (.seconds(Int64.max), .max),
]
for (duration, expected) in durations {
    let result = saturatingNanoseconds(duration)
    precondition(result == expected)
    print(result)
}

let seconds: [(Double, UInt64, UInt64)] = [
    (-1, 0, 0), (.nan, 0, 0), (.infinity, 0, 0),
    (0.000_000_001_5, 1, 2),
    (0.000_000_001_75, 1, 2),
    (2.5, 2_500_000_000, 2_500_000_000),
    (Double(UInt64.max) / 1_000_000_000, .max, .max),
    (.greatestFiniteMagnitude, .max, .max),
]
for (value, truncated, nearest) in seconds {
    let elapsed = saturatingNanoseconds(seconds: value, roundToNearest: false)
    let timestamp = saturatingNanoseconds(seconds: value, roundToNearest: true)
    precondition(elapsed == truncated && timestamp == nearest)
    print(elapsed, timestamp)
}
