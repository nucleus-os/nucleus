/// Nonnegative elapsed time, truncating sub-nanosecond fractions.
/// This conversion carries no clock origin.
package func saturatingNanoseconds(_ duration: Duration) -> UInt64 {
    guard duration > .zero else { return 0 }
    let components = duration.components
    let whole = UInt64(components.seconds).multipliedReportingOverflow(by: 1_000_000_000)
    guard !whole.overflow else { return .max }
    let fraction = UInt64(components.attoseconds) / 1_000_000_000
    let sum = whole.partialValue.addingReportingOverflow(fraction)
    return sum.overflow ? .max : sum.partialValue
}

/// Truncates a finite reading or rounds to the nearest nanosecond, ties up.
/// Missing or negative readings yield zero. Positive overflow saturates.
package func saturatingNanoseconds(
    seconds: Double, roundToNearest: Bool
) -> UInt64 {
    guard seconds.isFinite, seconds > 0 else { return 0 }
    let scaled = seconds * 1_000_000_000
    // Double(UInt64.max) rounds up to 2^64, outside UInt64's range.
    guard scaled < Double(UInt64.max) else { return .max }
    let whole = UInt64(scaled)
    // Only values below 2^52 have a fractional part, so rounding a
    // fraction up cannot overflow. Avoid a dependency on system libm.
    if roundToNearest && scaled - Double(whole) >= 0.5 {
        return whole + 1
    }
    return whole
}
