/// When one output's display refreshes, predicted from the last refresh the
/// kernel dated and the mode's period.
///
/// The display that drives the output keeps the timeline and sends it with
/// every completion, so the commits of its cursor plane, the fences it waits
/// for and the desktop's frames aim at the same refreshes. What it predicts
/// schedules work, and never says when something showed. Every time is on
/// `CLOCK_MONOTONIC`, the clock of the kernel's timestamps, of input and of
/// clients. Network time adjusts that clock's rate, so a prediction holds for a
/// second and then ends: work that follows starts at once, and its completion
/// dates the timeline again.
package struct RefreshTimeline: Sendable, Equatable {
    /// How long before a refresh a commit is made to be sure of it.
    package static let commitMarginNs: UInt64 = 1_000_000
    /// How long a dated refresh predicts those that follow.
    package static let lifetimeNs: UInt64 = 1_000_000_000

    /// The mode's period; at variable refresh, the shortest the panel takes.
    package let refreshNs: UInt64
    /// The panel refreshes when a commit reaches it, not at the mode's period.
    package let isVariable: Bool
    /// The last refresh the kernel dated.
    package private(set) var refreshedNs: UInt64?
    /// The refresh that shows the last completed frame. The next frame needs a
    /// later one, which a commit of the cursor plane alone does not.
    package private(set) var takenNs: UInt64?
    /// Counts what the display learned, so that of two reports of a binding's
    /// timeline the later is known in whichever order they arrive.
    package private(set) var revision: UInt64 = 0

    package init(refreshNs: UInt64, isVariable: Bool = false) {
        self.refreshNs = max(refreshNs, 1)
        self.isVariable = isVariable
    }

    /// The timeline that replaces this one where nothing shown before tells of
    /// the refreshes to come.
    package func restarted(isVariable: Bool) -> Self {
        var next = Self(refreshNs: refreshNs, isVariable: isVariable)
        next.revision = revision &+ 1
        return next
    }

    /// The first refresh after the last dated one that shows a commit made by
    /// `ns`, with nothing to spare. Nil where none is predicted.
    package func refresh(reachedAt ns: UInt64) -> UInt64? {
        guard let refreshedNs, predicts(from: ns) else { return nil }
        let next = refreshedNs &+ refreshNs
        guard ns > next else { return next }
        return isVariable ? ns : refresh(from: ns)
    }

    /// The first refresh that shows a frame committed by `ns`, with nothing to
    /// spare. Nil where none is predicted.
    package func frameRefresh(reachedAt ns: UInt64) -> UInt64? {
        guard let takenNs else { return refresh(reachedAt: ns) }
        // Half a period past the refresh taken lies between it and the next,
        // however the last date moved the grid by a few microseconds.
        return refresh(reachedAt: max(ns, takenNs &+ (isVariable ? refreshNs : refreshNs / 2)))
    }

    /// Whether the last dated refresh still predicts one from `ns` on.
    package func predicts(from ns: UInt64) -> Bool {
        guard let refreshedNs else { return false }
        return ns <= refreshedNs || ns - refreshedNs <= Self.lifetimeNs
    }

    /// The first refresh of the grid at or after `ns`.
    private func refresh(from ns: UInt64) -> UInt64? {
        guard !isVariable, let refreshedNs, predicts(from: ns) else { return nil }
        guard ns > refreshedNs else { return refreshedNs }
        return refreshedNs &+ (ns - refreshedNs + refreshNs - 1) / refreshNs &* refreshNs
    }

    /// The commit of a frame, or else of the cursor plane alone, accepted at
    /// `acceptedNs` completed, which the kernel dated `datedNs`; nil where it
    /// gave no usable date.
    ///
    /// The kernel dates a completion with the refresh that shows the commit.
    /// NVIDIA's driver completes a commit as soon as it took it and dates it
    /// with the refresh `before`, which at variable refresh tells nothing.
    package mutating func completed(
        acceptedNs: UInt64, datedNs: UInt64?, before: Bool = false, isFrame: Bool
    ) {
        revision &+= 1
        let isTold = !before || !isVariable
        if isTold, let datedNs { refreshedNs = max(datedNs, refreshedNs ?? 0) }
        guard isFrame else { return }
        if !isTold {
            takenNs = nil
        } else if before {
            takenNs = refresh(from: max(acceptedNs, (datedNs ?? 0) &+ refreshNs / 2))
        } else {
            takenNs = datedNs ?? refresh(from: acceptedNs)
        }
    }
}
