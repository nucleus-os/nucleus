import FramePlanning
import NucleusGraphics
import NucleusRendering
import RenderModel
import Testing

@testable import FrameExecution

/// Which frame an output takes next, and what becomes of what it was to show.
@MainActor @Suite struct FrameAdmissionTests {
    private func due(_ start: FrameAdmission.Start) throws -> FrameAdmission.DueFrame {
        guard case .due(let due) = start else {
            throw Refused(description: "the output took no frame: \(start)")
        }
        return due
    }

    private struct Refused: Error, CustomStringConvertible { let description: String }

    private func refusal(_ start: FrameAdmission.Start) -> OutputRenderOutcome? {
        if case .none(let outcome) = start { outcome } else { nil }
    }

    // MARK: - Starting

    @Test func anOutputTakesAFrameForWhatItLacks() throws {
        let bench = try FrameBench()
        // It has shown nothing yet, so it owes a frame whatever changed.
        let first = try due(bench.start())
        let claim = try #require(bench.claim(for: first))
        #expect(claim.isForced)
        #expect(claim.request.frame.fullDamage)
        // One frame at a time, while it is prepared and while it is decided on.
        #expect(refusal(bench.start(wantsFrame: true)) == .blocked)
        #expect(bench.claim() == nil)
        let offer = bench.offer(try #require(bench.finish(claim))).offer
        #expect(refusal(bench.start(wantsFrame: true)) == .blocked)
        bench.answer(offer)

        #expect(refusal(bench.start()) == .unchanged)
        let wanted = try due(bench.start(wantsFrame: true))
        #expect(!wanted.isForced && !wanted.isWhole)
        #expect(refusal(bench.start(isReady: false, wantsFrame: true)) == .blocked)
        #expect(refusal(bench.start(9)) == .blocked)

        // A layer moved: its damage is enough.
        try bench.move(to: 8)
        let moved = try due(bench.start())
        #expect(!moved.isForced && !moved.isWhole)
        // An image arrived, which no layer's damage covers.
        bench.content.images[1] = 1
        let arrived = try due(bench.start())
        #expect(arrived.isForced && arrived.isWhole)
        bench.answer(bench.offer(try bench.prepare()).offer)
        #expect(refusal(bench.start()) == .unchanged)
    }

    /// Another context counts the images it decodes from the start. What an
    /// output showed of the last one's says nothing of them, however the two
    /// counts compare.
    @Test(arguments: [1, 2, 50] as [UInt64])
    func anImageDecodedAgainByAnotherContextIsShown(revision: UInt64) throws {
        let bench = try FrameBench()
        bench.content.images[1] = revision
        try bench.show()
        #expect(refusal(bench.start()) == .unchanged)

        bench.content.loseContext()
        bench.content.images[1] = 0
        bench.admission.contextChanged()
        bench.admission.oweEveryOutput()
        // The first frame goes without the image, and still shows its scene.
        try bench.move(to: 8)
        try bench.show()
        #expect(bench.admission.everyOutputShows(bench.admission.adoptedRevision))
        #expect(refusal(bench.start()) == .unchanged)

        bench.content.images[1] = 2
        let arrived = try due(bench.start())
        #expect(arrived.isForced && arrived.isWhole)
        try bench.show()
        #expect(refusal(bench.start()) == .unchanged)
    }

    /// What changed, and what may be seen, is known of the scene adopted last.
    @Test func onlyTheAdoptedSceneIsStarted() throws {
        let bench = try FrameBench()
        let old = bench.publication
        try bench.move(to: 8)
        let start = bench.admission.start(
            outputID: 1, scene: old.scene, imageRevision: 0, isReady: { true },
            wantsFrame: { true })
        #expect(refusal(start) == .failed(.planning))
    }

    /// A lock that begins or ends has every output drawn whole once, though no
    /// layer changed. While it lasts each draws without pause.
    @Test func aLockDrawsEveryOutput() throws {
        let bench = try FrameBench(outputs: [1, 2])
        for output in UInt64(1)...2 { try bench.show(output) }
        try bench.publish(lock: [1: [compositorContextId]], lockGeneration: 1)
        #expect(bench.admission.lockComposition != nil)
        for output in UInt64(1)...2 {
            let begun = try due(bench.start(output))
            #expect(begun.isForced && begun.isWhole)
            let frame = try bench.show(output)
            // An output the lock names nothing for shows nothing.
            #expect(frame.plan.ops.isEmpty == (output == 2))
            let continued = try due(bench.start(output))
            #expect(continued.isForced && !continued.isWhole)
        }
        try bench.publish(lockGeneration: 2)
        #expect(try due(bench.start()).isWhole)
        #expect(try !bench.show().plan.ops.isEmpty)
        #expect(refusal(bench.start()) == .unchanged)
    }

    // MARK: - A frame that comes to nothing

    enum End: CaseIterable { case released, refused, withdrawn }

    /// Whichever way the frame ends, the output still lacks what it was to
    /// show, with what changed since.
    @Test(arguments: End.allCases) func whatAFrameWasToShowIsStillOwed(end: End) throws {
        let bench = try FrameBench()
        try bench.show()
        func damage(_ rect: RenderRect) throws {
            try bench.publish { change in
                var update = LayerPropertyUpdate(nodeId: 1)
                update.content = .external(ClientSurfaceID(raw: UInt32(FrameBench.client)))
                update.contentDamage = [rect]
                change.propertyUpdates = [update]
            }
        }
        let first = RenderRect(x: 0, y: 0, w: 4, h: 4)
        let second = RenderRect(x: 40, y: 40, w: 4, h: 4)
        try damage(first)
        let revision = bench.admission.adoptedRevision
        let claim = try #require(bench.claim())
        #expect(claim.request.damage?[1]?.localContentRects == [first])
        let frame = try #require(bench.finish(claim))
        let offer = end == .released ? nil : bench.offer(frame).offer
        try damage(second)
        switch end {
        case .released: _ = bench.admission.release(outputID: 1)
        case .refused: bench.answer(try #require(offer), .refused)
        case .withdrawn: bench.answer(try #require(offer), .withdrawn)
        }
        #expect(!bench.admission.everyOutputShows(revision))
        #expect(!bench.admission.awaitsFrame)
        let next = try #require(bench.claim())
        #expect(next.request.damage?[1]?.localContentRects == [first, second])
        bench.answer(bench.offer(try #require(bench.finish(next))).offer)
        #expect(bench.admission.everyOutputShows(bench.admission.adoptedRevision))
    }

    /// A frame the output owed is owed again, and drawn whole.
    @Test(arguments: End.allCases) func anOwedFrameIsOwedAgain(end: End) throws {
        let bench = try FrameBench()
        try bench.show()
        bench.admission.setHeadroom(outputID: 1, 2)
        let frame = try bench.prepare()
        #expect(frame.damage.full)
        switch end {
        case .released: _ = bench.admission.release(outputID: 1)
        case .refused: bench.answer(bench.offer(frame).offer, .refused)
        case .withdrawn: bench.answer(bench.offer(frame).offer, .withdrawn)
        }
        #expect(try due(bench.start()).isForced == false)
        #expect(try #require(bench.claim()).request.frame.fullDamage)
    }

    /// Only the display's first answer to a frame still offered counts.
    @Test func aLateAnswerSettlesNothing() throws {
        let bench = try FrameBench()
        let first = bench.offer(try bench.prepare()).offer
        #expect(bench.answer(first, .refused) != nil)
        #expect(bench.answer(first) == nil)
        let second = bench.offer(try bench.prepare()).offer
        #expect(bench.answer(first) == nil)
        #expect(bench.admission.offer(outputID: 1) == second)
        #expect(bench.answer(second) != nil)

        // The output goes and comes back while its frame is decided on.
        let third = bench.offer(try bench.prepare()).offer
        bench.answer(third, .withdrawn)
        bench.admission.detach(outputID: 1)
        bench.admission.attach(outputID: 1, target: FrameBench.target(1))
        #expect(bench.answer(third) == nil)
        #expect(!bench.admission.everyOutputShows(bench.admission.adoptedRevision))
    }

    // MARK: - A prepared frame

    /// Each way what a prepared frame may show, or what its composition
    /// lacks, moves on.
    @Test(arguments: FrameGenerations.Staleness.allCases)
    func aFrameOfWhatMovedOnIsStale(staleness: FrameGenerations.Staleness) throws {
        let bench = try FrameBench()
        try bench.show()
        try bench.move(to: 8)
        let frame = try bench.prepare()
        #expect(bench.admission.staleness(of: frame, holding: bench.content) == nil)
        // A newer scene is damage for the frame after it.
        try bench.move(to: 12)
        #expect(bench.admission.staleness(of: frame, holding: bench.content) == nil)
        switch staleness {
        case .device: bench.admission.contextChanged()
        case .output: bench.admission.updateTarget(outputID: 1, FrameBench.target(1, side: 32))
        case .lock: try bench.publish(lock: [:], lockGeneration: 1)
        case .resources: bench.content.clients[FrameBench.client] = 2
        case .history: bench.content.compositions.refuse(1)
        }
        #expect(bench.admission.staleness(of: frame, holding: bench.content) == staleness)
    }

    @Test func aRendererWithoutAContextHoldsNothingAFrameDraws() throws {
        let bench = try FrameBench()
        let frame = try bench.prepare()
        let none: FrameBench.Content? = nil
        #expect(bench.admission.staleness(of: frame, holding: none) == .device)
        _ = bench.admission.release(outputID: 1)
        let claim = bench.admission.claim(
            outputID: 1, of: bench.publication, holding: none, facts: { fatalError("unasked") })
        #expect(claim == nil)
        #expect(!bench.admission.preparesFrame)
    }

    /// A claim given up for another is told from it, so its late draft draws
    /// nothing.
    @Test func aReleasedClaimFinishesNothing() throws {
        let bench = try FrameBench()
        let old = try #require(bench.claim())
        _ = bench.admission.release(outputID: 1)
        #expect(bench.finish(old) == nil)
        let new = try #require(bench.claim())
        #expect(!bench.admission.holds(old) && bench.admission.holds(new))
        #expect(bench.finish(old) == nil)
        #expect(bench.finish(new) != nil)
    }

    /// What a frame being prepared still draws goes after it.
    @Test(arguments: [End.released, nil]) func whatScenesDropWaitsForTheClaim(end: End?) throws {
        let bench = try FrameBench(outputs: [1, 2])
        for output in UInt64(1)...2 { try bench.show(output) }
        let frame = try bench.prepare(1)
        try bench.publish { change in
            change.removed = [LayerRemoved(nodeId: 3)]
        }
        #expect(bench.dropped == [3])
        // Scenes after it add to what waits.
        try bench.publish { change in
            change.removed = [LayerRemoved(nodeId: 2)]
        }
        #expect(bench.dropped == [2])
        let dropped =
            end == nil ? bench.offer(frame).dropped : bench.admission.release(outputID: 1)
        #expect(dropped == [2, 3])
        // The other output prepared nothing that drew them.
        #expect(bench.admission.release(outputID: 2).isEmpty)
    }

    @Test func removalSurvivesSkippedDrawingAndIndependentClaims() throws {
        let bench = try FrameBench(outputs: [1, 2])
        for output in UInt64(1)...2 { try bench.show(output) }
        _ = try bench.prepare(1)
        try bench.move(to: 8)
        #expect(bench.dropped.isEmpty)
        _ = try bench.prepare(2)
        try bench.publish { change in
            change.removed = [LayerRemoved(nodeId: 3)]
        }
        #expect(bench.dropped == [3])
        #expect(bench.admission.release(outputID: 2) == [3])
        try bench.publish { change in
            change.removed = [LayerRemoved(nodeId: 2)]
        }
        #expect(bench.dropped == [2])
        #expect(bench.admission.release(outputID: 1) == [2, 3])
        #expect(bench.admission.release(outputID: 2).isEmpty)
    }

    // MARK: - Outputs

    /// A host can know a display's colors before it attaches the output.
    @Test func colorsGivenBeforeAnOutputAreKept() throws {
        let bench = try FrameBench()
        let admission = bench.admission
        #expect(admission.scanoutSpace(outputID: 2) == .sRGB)
        admission.setColor(outputID: 2, (.sRGBDefault, 8))
        admission.setHeadroom(outputID: 2, 3)
        #expect(admission.outputIDs == [1])
        #expect(admission.target(outputID: 2) == nil)
        admission.attach(outputID: 2, target: FrameBench.target(2))
        #expect(admission.colorPipeline(outputID: 2) != nil)
        #expect(admission.headroom(outputID: 2) == 3)
        #expect(try bench.prepare(2).target.headroom == 3)
        _ = admission.release(outputID: 2)

        admission.detach(outputID: 2)
        #expect(admission.colorPipeline(outputID: 2) == nil)
        #expect(admission.headroom(outputID: 2) == 1)
        // A display cannot show less than standard white.
        admission.setHeadroom(outputID: 1, .nan)
        #expect(admission.headroom(outputID: 1) == 1)
    }

    /// The same colors again change nothing an output shows.
    @Test func colorsThatStayTheSameOweNoFrame() throws {
        let bench = try FrameBench()
        bench.admission.setColor(outputID: 1, (.sRGBDefault, 8))
        bench.admission.setHeadroom(outputID: 1, 2)
        try bench.show()
        bench.admission.setColor(outputID: 1, (.sRGBDefault, 8))
        bench.admission.setHeadroom(outputID: 1, 2)
        bench.admission.setAdjustment(outputID: 1, OutputColorAdjustment())
        #expect(refusal(bench.start()) == .unchanged)
        bench.admission.setColor(outputID: 1, (.sRGBDefault, 10))
        #expect(try bench.show().damage.full)
    }

    @Test func resizingOneOutputLeavesTheOtherIdle() throws {
        let bench = try FrameBench(outputs: [1, 2])
        try bench.show(1)
        try bench.show(2)
        for side: UInt32 in [96, 64] {
            bench.admission.attach(outputID: 1, target: FrameBench.target(1, side: side))
            #expect(refusal(bench.start(2)) == .unchanged)
            #expect(try bench.show(1).damage.full)
            #expect(refusal(bench.start(2)) == .unchanged)
        }
    }

    /// Removing the output that lags finishes what the others show.
    @Test func theOutputsThatStayFinishARevision() throws {
        let bench = try FrameBench(outputs: [1, 2])
        let instant = ContinuousClock.now
        bench.admission.noteCommit(FrameBench.client, at: instant)
        let frame = try bench.prepare(1)
        let commits = bench.admission.commits(of: [FrameBench.client, 99])
        #expect(commits == [FrameBench.client: instant])
        bench.answer(bench.offer(frame, commits: commits).offer)
        #expect(!bench.admission.everyOutputShows(bench.admission.adoptedRevision))
        // The other output has yet to show the commit.
        #expect(bench.admission.commits(of: [FrameBench.client]) == commits)
        bench.admission.detach(outputID: 2)
        #expect(bench.admission.everyOutputShows(bench.admission.adoptedRevision))
        #expect(bench.admission.commits(of: [FrameBench.client]).isEmpty)

        bench.admission.detach(outputID: 1)
        #expect(!bench.admission.everyOutputShows(bench.admission.adoptedRevision))
    }

    /// A commit made while the frame before it was decided on waits for its
    /// own.
    @Test func aCommitIsForgottenOnceItIsShown() throws {
        let bench = try FrameBench()
        let first = ContinuousClock.now
        let second = first.advanced(by: .milliseconds(4))
        bench.admission.noteCommit(FrameBench.client, at: first)
        let offer = bench.offer(
            try bench.prepare(), commits: bench.admission.commits(of: [FrameBench.client])
        ).offer
        bench.admission.noteCommit(FrameBench.client, at: second)
        bench.answer(offer)
        #expect(
            bench.admission.commits(of: [FrameBench.client]) == [FrameBench.client: second])
    }

    // MARK: - What an output shows

    /// A client's buffer takes the place of the composition once its display
    /// accepts it. The composition after it changes everything shown.
    @Test func aClientIsShownOnceItsDisplayAcceptsIt() throws {
        let bench = try FrameBench()
        try bench.show()
        let admission = bench.admission
        let shown = admission.shownFrame(outputID: 1)
        func offerClient() throws -> FrameOffer {
            let due = try due(bench.start(wantsFrame: true))
            let offer = FrameOffer(
                outputID: 1, serial: 0, revision: bench.publication.scene.revision)
            admission.present(
                offer, client: FrameBench.client, for: due, of: bench.publication.scene)
            return offer
        }
        #expect(admission.settle(try offerClient(), as: .refused)?.isAccepted == false)
        guard case .composition = admission.shown(outputID: 1) else {
            Issue.record("a refused client is shown")
            return
        }
        #expect(admission.shownFrame(outputID: 1) == shown)

        let offer = try offerClient()
        #expect(!admission.offersComposition(outputID: 1))
        #expect(admission.copiesTakenByOffer(outputID: 1, waiting: [5])?.ids == [5])
        #expect(admission.settle(offer, as: .accepted)?.isAccepted == true)
        guard case .client(FrameBench.client) = admission.shown(outputID: 1) else {
            Issue.record("the client is not shown")
            return
        }
        #expect(admission.shownFrame(outputID: 1) == shown + 1)

        try bench.move(to: 8)
        let composed = bench.offer(try bench.prepare(copies: [7])).offer
        #expect(admission.offersComposition(outputID: 1))
        let taken = try #require(admission.copiesTakenByOffer(outputID: 1, waiting: [5]))
        #expect(taken.ids == [7] && taken.frame == shown + 2 && taken.damage == nil)
        bench.answer(composed)
        #expect(admission.changesOfNextFrame(outputID: 1, []) == [])
    }

    // MARK: - Records

    /// Every attempt ends once, whichever step it reaches.
    @Test func everyAttemptEndsOnce() throws {
        let bench = try FrameBench()
        let admission = bench.admission
        admission.noteUnavailable(outputID: 1, revision: 1)
        _ = bench.start(isReady: false)
        let claim = try #require(bench.claim(for: try due(bench.start())))
        // Its attempt ends once, whatever becomes of the claim afterwards.
        admission.endAttempt(outputID: 1, .failed(.recording))
        _ = admission.release(outputID: 1)
        #expect(!admission.holds(claim))
        bench.answer(bench.offer(try bench.prepare()).offer)
        _ = bench.start()
        _ = try bench.prepare()
        _ = admission.settleUnchanged(outputID: 1)
        bench.offer(try bench.prepare())
        admission.shutDown()

        var started: [FrameAttempt] = []
        var endings: [FrameAttempt: [FrameEnding]] = [:]
        var submitted: [SubmissionIdentity] = []
        var completed: [SubmissionIdentity] = []
        for record in bench.records {
            switch record {
            case .started(let attempt): started.append(attempt)
            case .submitted(_, let submission): submitted.append(submission)
            case .ended(let attempt, let ending, _): endings[attempt, default: []].append(ending)
            case .completed(let submission, _): completed.append(submission)
            }
        }
        #expect(
            started.map { endings[$0] } == [
                [.failed(.unavailable)], [.blocked], [.failed(.recording)], [.accepted],
                [.unchanged], [.unchanged], [.withdrawn],
            ])
        #expect(submitted.count == 2)
        #expect(completed == submitted)
        #expect(admission.outputIDs.isEmpty)
    }
}
