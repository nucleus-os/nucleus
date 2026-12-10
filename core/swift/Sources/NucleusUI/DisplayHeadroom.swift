/// How bright a color can be on a display, as a multiple of standard white.
///
/// A component of `1` in extended sRGB is standard (SDR) white. A display
/// with headroom shows components above `1` up to ``current`` without
/// clipping them; ``potential`` is the most it can reach, as when the user
/// raises its brightness. A standard display has `1` for both.
public struct DisplayHeadroom: Equatable, Sendable {
    /// The largest extended sRGB component the display shows now.
    public let current: Float
    /// The largest extended sRGB component the display can show.
    public let potential: Float

    /// Headroom of `current` now and `potential` at most. Neither is below
    /// `1`, and `potential` is never below `current`.
    public init(current: Float, potential: Float) {
        let current = current.isFinite ? Swift.max(current, 1) : 1
        self.current = current
        self.potential = potential.isFinite ? Swift.max(potential, current) : current
    }

    /// A display without headroom: standard white is its brightest.
    public static let standard = DisplayHeadroom(current: 1, potential: 1)
}
