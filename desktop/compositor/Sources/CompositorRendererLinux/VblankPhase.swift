/// Where one output's vblanks fall, as its flips tell. Commits aim at them.
///
/// The kernel times a frame's flip at the vblank that shows it. Some drivers,
/// NVIDIA's among them, complete a commit of the cursor plane alone as soon as
/// they take it, and the plane shows it at the next vblank: the time of such a
/// flip is no vblank. Taken for one, it would move every later commit off the
/// grid, and the cursor would commit more often than the display refreshes.
struct VblankPhase: Sendable, Equatable {
    /// The latest vblank: that of a flip, or the one the last commit of the
    /// cursor plane alone aimed at where its flip tells none.
    private(set) var lastNs: UInt64?
    /// `lastNs` follows from a frame's flip.
    private var isAnchored = false
    /// The driver completes a commit of the cursor plane alone without
    /// waiting for a vblank.
    private(set) var completesCursorEarly = false

    /// How far from a vblank the time of a flip can lie, and how soon after a
    /// commit one can come that waited for no vblank.
    static let toleranceNs = PlaneCursor.commitMarginNs / 2

    /// A frame flipped at `timeNs`.
    mutating func frameFlipped(atNs timeNs: UInt64) {
        lastNs = timeNs
        isAnchored = true
    }

    /// A commit of the cursor plane alone, made at `committedNs`, completed at
    /// `timeNs`. Returns when the plane shows it, and whether that is the time
    /// of a vblank rather than an estimate of one.
    mutating func cursorFlipped(
        atNs timeNs: UInt64, committedNs: UInt64, refreshNs: UInt64, variableRefresh: Bool
    ) -> (presentationNs: UInt64, isVblank: Bool) {
        if !completesCursorEarly, isAnchored, let lastNs, refreshNs > 0,
            timeNs >= lastNs, timeNs - lastNs <= PlaneCursor.gridLifetimeNs,
            timeNs >= committedNs, timeNs - committedNs < Self.toleranceNs
        {
            // No display flips again within a refresh. On a fixed grid a time
            // between two vblanks tells as much.
            let since = timeNs - lastNs
            let past = since % refreshNs
            completesCursorEarly =
                variableRefresh
                ? since + Self.toleranceNs < refreshNs
                : min(past, refreshNs - past) > Self.toleranceNs
        }
        guard completesCursorEarly, let phase = lastNs, refreshNs > 0,
            timeNs <= phase || timeNs - phase <= PlaneCursor.gridLifetimeNs
        else {
            lastNs = timeNs
            return (timeNs, !completesCursorEarly)
        }
        // The commit is made: the first vblank from here shows it, however
        // late in its margin it was. At variable refresh that comes a refresh
        // after the last flip, or at once.
        let next = phase &+ refreshNs
        let shownNs =
            if timeNs <= next {
                next
            } else if variableRefresh {
                timeNs
            } else {
                phase &+ (timeNs - phase + refreshNs - 1) / refreshNs &* refreshNs
            }
        lastNs = shownNs
        return (shownNs, false)
    }
}
