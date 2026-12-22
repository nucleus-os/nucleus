import Testing

@testable import CompositorRendererLinux

@Suite struct VblankPhaseTests {
    private static let refresh: UInt64 = 8_333_333
    private static let margin = PlaneCursor.commitMarginNs
    private static let start: UInt64 = 1_000_000_000

    /// How long after its deadline the display's thread wakes to commit.
    private static let lateness: UInt64 = 60_000

    /// A mouse that always moved again commits the plane at every deadline, or
    /// as soon after it as the thread wakes.
    /// `completion` says when the driver completes a commit made at a time,
    /// given the vblank it makes.
    private static func presentations(
        _ count: Int, of phase: inout VblankPhase, from nowNs: UInt64,
        completion: (_ committedNs: UInt64, _ vblankNs: UInt64) -> UInt64
    ) -> [UInt64] {
        var nowNs = nowNs
        return (0..<count).map { _ in
            nowNs =
                PlaneCursor().commitNs(
                    nowNs: nowNs, lastFlipNs: phase.lastNs, refreshNs: refresh,
                    variableRefresh: false)
                + lateness
            let vblankNs = start + (nowNs - start + refresh - 1) / refresh * refresh
            let completedNs = completion(nowNs, vblankNs)
            let shown = phase.cursorFlipped(
                atNs: completedNs, committedNs: nowNs, refreshNs: refresh, variableRefresh: false)
            nowNs = completedNs + 50_000
            return shown.presentationNs
        }
    }

    /// A driver that completes the commit at once: the cursor still shows once
    /// each refresh, at the vblanks the last frame phased, and none of the
    /// times passes for a vblank's.
    @Test func aCommitCompletedAtOnceKeepsTheGrid() {
        var phase = VblankPhase()
        phase.frameFlipped(atNs: Self.start)
        let shown = Self.presentations(200, of: &phase, from: Self.start + 100_000) { now, _ in
            now + 80_000
        }
        #expect(phase.completesCursorEarly)
        #expect(shown == (1...200).map { Self.start + $0 * Self.refresh })
        // The next frame's flip phases the grid again.
        phase.frameFlipped(atNs: Self.start + 201 * Self.refresh + 30_000)
        #expect(phase.lastNs == Self.start + 201 * Self.refresh + 30_000)
    }

    /// A driver that completes it at the vblank tells the grid, also where
    /// the commit came so late that the flip followed at once.
    @Test func aFlipAtTheVblankPhasesTheGrid() {
        var phase = VblankPhase()
        phase.frameFlipped(atNs: Self.start)
        let shown = Self.presentations(200, of: &phase, from: Self.start + 100_000) { $1 + 2_000 }
        #expect(
            shown.enumerated().allSatisfy {
                $1 == Self.start + UInt64($0 + 1) * Self.refresh + 2_000
            })
        let last = Self.start + 200 * Self.refresh + 2_000
        let late = phase.cursorFlipped(
            atNs: last + Self.refresh, committedNs: last + Self.refresh - 200_000,
            refreshNs: Self.refresh, variableRefresh: false)
        #expect(late.isVblank && late.presentationNs == last + Self.refresh)
        #expect(!phase.completesCursorEarly)
    }

    /// At variable refresh a flip can follow its commit at any time a refresh
    /// after the last, so only one sooner than that tells the drivers apart.
    /// The plane then shows the cursor a refresh after the last flip, or as
    /// soon as it is committed.
    @Test func atVariableRefreshAFlipWithinARefreshIsEarly() {
        var phase = VblankPhase()
        func flip(_ sinceStart: UInt64) -> (presentationNs: UInt64, isVblank: Bool) {
            phase.cursorFlipped(
                atNs: Self.start + sinceStart, committedNs: Self.start + sinceStart - 80_000,
                refreshNs: Self.refresh, variableRefresh: true)
        }
        // No frame's flip to go by.
        #expect(flip(0).isVblank)
        phase.frameFlipped(atNs: Self.start)
        #expect(flip(12_000_000).isVblank)
        #expect(!phase.completesCursorEarly)
        let early = flip(12_000_000 + Self.refresh - 900_000)
        #expect(phase.completesCursorEarly && !early.isVblank)
        #expect(early.presentationNs == Self.start + 12_000_000 + Self.refresh)
        let alone = flip(40_000_000)
        #expect(alone.presentationNs == Self.start + 40_000_000)
    }
}
