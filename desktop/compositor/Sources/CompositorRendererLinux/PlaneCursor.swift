package import NucleusRendering

/// A cursor the desktop authorized a display to show on one output.
package struct CursorAuthorization: Sendable {
    /// Where the cursor shows: on the plane, hidden, or in the frames the
    /// desktop asks for, which leave the plane to them.
    package let plan: CursorPlan
    /// The desktop asked for a frame with this cursor, which carries it.
    package let withFrame: Bool

    package init(plan: CursorPlan, withFrame: Bool = false) {
        self.plan = plan
        self.withFrame = withFrame
    }
}

/// One output's cursor plane as its display arbitrates it: the newest cursor
/// the desktop authorized, what the plane shows, and when the plane commits
/// alone. The desktop decides what the pointer looks like and where it is,
/// under its locks, constraints and hiding; the display decides when the
/// plane shows it, and shows nothing the desktop did not authorize.
///
/// A frame committed for a presentation carries the newest authorized cursor,
/// whatever cursor the frame was asked with, unless its image holds the
/// cursor. Otherwise the plane commits alone, at the commit deadline of the
/// earliest presentation it can still make. A frame ready for that
/// presentation reaches the display before its deadline and carries the
/// cursor, so motion never keeps a frame from its vblank, and one that
/// arrives later could not have made it.
package struct PlaneCursor: Sendable {
    /// How long before a vblank a commit is made to be sure of it.
    package static let commitMarginNs: UInt64 = 1_000_000

    /// The newest cursor the desktop authorized; nil before the first.
    package private(set) var authorized: CursorPlan?
    /// A frame the desktop asked for with the cursor is yet to commit, until
    /// a refresh after the request at most. Where the plane would commit at
    /// once, with no vblank to aim at or at variable refresh, it waits for
    /// the frame, which carries the cursor, rather than push the frame a
    /// refresh back.
    private var frameAskedUntilNs: UInt64?
    /// Latest submitted plane state, including eventless position changes.
    package private(set) var shown: OutputCursor?
    private var movedWithoutEvent = false
    /// A primary flip cannot date a separate cursor store.
    var cursorAtFlip: OutputCursor? { movedWithoutEvent ? nil : shown }
    /// The primary image holds the cursor, so only a frame can take it away.
    package private(set) var imageHoldsCursor = false
    /// The newest image the plane refused, by generation. Every image has its
    /// own, so a refused one never comes back.
    private var refusedImage: UInt64?
    /// When the authorization came that left the plane something to commit,
    /// the earliest it could commit then.
    private var dueSinceNs: UInt64?

    package init() {}

    /// The desktop authorized `authorization` at `nowNs`, on an output that
    /// refreshes every `refreshNs` at most.
    package mutating func authorize(
        _ authorization: CursorAuthorization, nowNs: UInt64, refreshNs: UInt64
    ) {
        if due == nil { dueSinceNs = nowNs }
        authorized = authorization.plan
        if authorization.withFrame { frameAskedUntilNs = nowNs &+ refreshNs }
    }

    /// The display answered the frame the desktop asked for without
    /// committing it.
    package mutating func frameAnswered() { frameAskedUntilNs = nil }

    /// The newest authorized cursor where the plane alone can show it.
    private var planeShows: CursorPlan? {
        switch authorized {
        case .hidden: .hidden
        case .plane(let image) where image.generation != refusedImage: .plane(image)
        case .plane, .composed, nil: nil
        }
    }

    /// What the plane is to commit alone, to show the newest authorized
    /// cursor; nil where it shows it or only a frame can.
    package var due: CursorPlan? {
        guard !imageHoldsCursor, let plan = planeShows, plan.image != shown else { return nil }
        return plan
    }

    /// What a frame asked with `asked` shows of the cursor when it commits
    /// now: the newest authorized cursor, unless the frame's image holds a
    /// cursor or the plane cannot show the newest one.
    package func plan(for asked: CursorPlan) -> CursorPlan {
        guard asked.composed == nil, let plan = planeShows else { return asked }
        return plan
    }

    /// A position-only update has no event. Advance submitted state only
    /// on success and leave the newest authorization due on refusal.
    mutating func moveAuthorized(_ move: (OutputCursor) -> Bool) {
        guard let old = shown, case .plane(let image) = due,
            image.generation == old.generation, image.width == old.width,
            image.height == old.height,
            image.x != old.x || image.y != old.y,
            Int16(exactly: image.x) != nil, Int16(exactly: image.y) != nil,
            move(image)
        else { return }
        shown = image
        movedWithoutEvent = true
    }

    /// Whether the plane refused `plan`'s image before.
    package func refuses(_ plan: CursorPlan) -> Bool {
        plan.isOnPlane && plan.image?.generation == refusedImage
    }

    /// The display took a commit that shows the cursor as `plan` has it.
    package mutating func committed(_ plan: CursorPlan) {
        shown = plan.isOnPlane ? plan.image : nil
        movedWithoutEvent = false
        imageHoldsCursor = plan.composed != nil
        frameAskedUntilNs = nil
    }

    /// The plane does not take `plan`'s image, which only a frame can show.
    package mutating func refuse(_ plan: CursorPlan) {
        if let generation = plan.image?.generation { refusedImage = generation }
    }

    /// When the plane may commit alone, asked at `nowNs`: the commit margin
    /// before the earliest presentation a commit could make once the cursor
    /// was due and the last flip freed the plane. That moment stays put, so a
    /// display that wakes after the deadline commits at once, for the next
    /// vblank, rather than aim a refresh further at every wake. Without a
    /// grid it would commit now, and at variable refresh the panel flips as
    /// soon as a commit reaches it: there the plane waits for a frame asked
    /// for with the cursor, which carries it, a refresh at most. On a fixed grid a frame that makes the vblank
    /// reaches the display before the deadline anyway.
    package func commitNs(
        nowNs: UInt64, lastFlipNs: UInt64?, refreshNs: UInt64, variableRefresh: Bool
    ) -> UInt64 {
        let frameNs = max(frameAskedUntilNs ?? 0, nowNs)
        let freeNs = min(max(dueSinceNs ?? nowNs, lastFlipNs ?? 0), nowNs)
        guard
            let presentation = Self.presentationNs(
                nowNs: freeNs, lastFlipNs: lastFlipNs, refreshNs: refreshNs,
                variableRefresh: variableRefresh)
        else { return frameNs }
        return max(presentation &- Self.commitMarginNs, variableRefresh ? frameNs : nowNs)
    }

    /// How long a vblank grid holds after the flip that phases it. The
    /// display's clock drifts from its mode's nominal rate by the crystal's
    /// tolerance, some 50 µs a second.
    package static let gridLifetimeNs: UInt64 = 1_000_000_000

    /// The earliest presentation a commit made at `nowNs`, with the commit
    /// margin, still makes. On a fixed refresh it is the first vblank of the
    /// grid `lastFlipNs` phases that far ahead; at variable refresh, a refresh
    /// after the last flip or as soon as the commit is made. Nil without a
    /// grid: no flip yet, or none for longer than it holds.
    package static func presentationNs(
        nowNs: UInt64, lastFlipNs: UInt64?, refreshNs: UInt64, variableRefresh: Bool
    ) -> UInt64? {
        guard let phase = lastFlipNs, refreshNs > 0,
            nowNs <= phase || nowNs - phase <= gridLifetimeNs
        else { return nil }
        let reach = nowNs &+ commitMarginNs
        let next = phase &+ refreshNs
        guard reach > next else { return next }
        if variableRefresh { return reach }
        return phase &+ (reach - phase + refreshNs - 1) / refreshNs &* refreshNs
    }
}
