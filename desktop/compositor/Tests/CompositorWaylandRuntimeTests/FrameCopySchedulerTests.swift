import BitmeadowRendering
import CompositorServer
import Renderer
import CompositorServerTypes
import Testing

@testable import CompositorWaylandRuntime

/// A server with one output and a render service that records frame copies,
/// and a scheduler over them.
@MainActor
private final class CopyScene {
    static let output: UInt64 = 4

    let server = BitmeadowCompositorServer()
    let service = RenderServiceSpy()
    let scheduler: FrameCopyScheduler
    private(set) var delivered: [UInt64: DeliveredFrameCopy?] = [:]

    init() {
        server.renderService = service
        var mode = WireDisplayMode()
        mode.pixelWidth = 640
        mode.pixelHeight = 480
        mode.refreshMhz = 60_000
        server.applyDisplay(OutputState(id: Self.output, name: "Test", mode: mode), primary: true)
        scheduler = FrameCopyScheduler(server: server)
    }

    /// Ask for a copy of the output's next frame; returns its id.
    func copy(taken: (@MainActor () -> Void)? = nil) -> UInt64 {
        // The server numbers requests from 1 in order.
        let id = UInt64(service.frameCopies.count + 1)
        let returned = scheduler.copy(
            RenderFrameCopy(
                outputID: Self.output, width: 640, height: 480, destination: .pixels),
            taken: taken
        ) { [unowned self] delivered in
            self.delivered[id] = .some(delivered)
        }
        #expect(returned == id)
        return id
    }

    /// The renderer is done with the copy `id`.
    func finish(_ id: UInt64, _ outcome: RenderFrameCopyOutcome = .copied(nil)) {
        service.frameCopies[Int(id) - 1].completion(outcome)
    }

    /// The reply to the output's frame `frame`, which took `ids`. Without a
    /// submission it showed nothing new.
    func reply(
        taking ids: [UInt64], frame: UInt64 = 1, damage: [RenderCaptureRegion]? = nil,
        submission: UInt64?, generation: UInt64 = 1, directScanout: Bool = false
    ) {
        scheduler.noteTaken(
            RenderTakenCopies(ids: ids, frame: frame, damage: damage),
            submission: submission.map {
                .init(outputID: Self.output, outputGeneration: generation, serial: $0)
            }, directScanout: directScanout)
    }

    func present(
        _ submission: UInt64, at presentationNs: UInt64, sequence: UInt64 = 1,
        generation: UInt64 = 1
    ) {
        scheduler.notePresented(
            .init(outputID: Self.output, outputGeneration: generation, serial: submission),
            presentationNs: presentationNs, sequence: sequence)
    }
}

@MainActor
@Suite struct FrameCopySchedulerTests {
    @Test func aTakenCallbackCanCancelTheNextCopyInItsBatch() {
        let scene = CopyScene()
        var calls = [Int]()
        let second = scene.copy { calls.append(2) }
        let first = scene.copy {
            calls.append(1)
            scene.scheduler.cancel(second)
        }
        scene.reply(taking: [first, second], submission: 1)
        #expect(calls == [1])
        scene.scheduler.cancel(first)
    }

    /// Each copy tells the renderer which lock generation it was asked for
    /// under, so no frame from before the session locked serves it.
    @Test func aCopyNamesTheLockItWasAskedForUnder() {
        let scene = CopyScene()
        let publisher = TestScenePublisher()
        scene.server.scenePublisher = publisher
        _ = scene.copy()
        publisher.lockGeneration = 1
        _ = scene.copy()
        #expect(scene.service.frameCopies.map(\.request.lockGeneration) == [0, 1])
    }

    /// The last reply of an output that is gone names copies that failed with
    /// it. The next output's copies, whose frames count from one again, wait
    /// for their own.
    @Test func aReplacementOutputCannotInheritASubmission() throws {
        let scene = CopyScene()
        var calls = 0
        let old = scene.copy { calls += 1 }
        scene.scheduler.outputRemoved(CopyScene.output)
        #expect(scene.delivered[old].map { $0 == nil } == true)

        let next = scene.copy { calls += 1 }
        scene.finish(next)
        scene.reply(taking: [old], frame: 9, submission: 1)
        scene.present(1, at: 1_000)
        #expect(scene.delivered[next] == nil)
        #expect(calls == 0)

        scene.reply(taking: [next], submission: 2)
        scene.present(2, at: 2_000)
        let delivered = try #require(scene.delivered[next] ?? nil)
        #expect(delivered.presentation?.presentationNs == 2_000)
        #expect(calls == 1)
    }

    /// The pixels can be in place before the reply, after it, or after the
    /// flip. Each order delivers once, with the frame's own presentation.
    @Test(arguments: 0..<3)
    func aCopyCarriesThePresentationOfTheFrameThatTookIt(copiedAfter step: Int) throws {
        let scene = CopyScene()
        var taken = 0
        let id = scene.copy { taken += 1 }
        #expect(scene.server.layout.display(id: CopyScene.output)?.clock.hasDemand == true)

        if step == 0 { scene.finish(id) }
        #expect(taken == 0)
        scene.reply(taking: [id], submission: 7, directScanout: true)
        #expect(taken == 1)
        if step == 1 { scene.finish(id) }
        #expect(scene.delivered[id] == nil)

        scene.present(7, at: 5_000, sequence: 31)
        if step == 2 {
            #expect(scene.delivered[id] == nil)
            scene.finish(id)
        }
        let delivered = try #require(scene.delivered[id] ?? nil)
        #expect(
            delivered.presentation == FrameCopyPresentation(sequence: 31, presentationNs: 5_000))
        #expect(delivered.directScanout)
        #expect(taken == 1)
    }

    /// A frame's reply can come after its copy is ready and after an earlier
    /// frame flips: only its own submission times it.
    @Test func aCopyCannotBorrowAnotherFramesTime() throws {
        let scene = CopyScene()
        let id = scene.copy()
        scene.finish(id)
        scene.present(1, at: 1_000, sequence: 10)
        #expect(scene.delivered.isEmpty)

        scene.reply(taking: [id], frame: 3, submission: 3)
        scene.present(2, at: 1_500, sequence: 11)
        #expect(scene.delivered.isEmpty)
        scene.present(3, at: 2_000, sequence: 12)
        let delivered = try #require(scene.delivered[id] ?? nil)
        #expect(
            delivered.presentation == FrameCopyPresentation(sequence: 12, presentationNs: 2_000))
    }

    /// A copy that fails before its frame's reply is over: the reply names it
    /// to no effect.
    @Test func aReplyNamingAFailedCopyDoesNothing() {
        let scene = CopyScene()
        var taken = 0
        let id = scene.copy { taken += 1 }
        scene.finish(id, .failed)
        #expect(scene.delivered[id].map { $0 == nil } == true)
        scene.reply(taking: [id], submission: 1)
        scene.present(1, at: 1_000)
        #expect(taken == 0)
        #expect(scene.delivered[id].map { $0 == nil } == true)
    }

    @Test func anOldCopyAndItsReplacementCanShareASerial() throws {
        let scene = CopyScene()
        scene.scheduler.applyBindings([CopyScene.output: 1])
        let first = scene.copy()
        scene.reply(taking: [first], submission: 7)
        scene.scheduler.applyBindings([CopyScene.output: 2])
        let next = scene.copy()
        scene.reply(taking: [next], submission: 7, generation: 2)
        scene.finish(next)
        scene.present(7, at: 200, generation: 2)
        scene.present(7, at: 100)
        scene.finish(first)
        let still = scene.copy()
        scene.reply(taking: [still], submission: nil)
        scene.finish(still)
        let a = try #require(scene.delivered[first] ?? nil)
        let b = try #require(scene.delivered[next] ?? nil)
        let c = try #require(scene.delivered[still] ?? nil)
        #expect(a.presentation?.presentationNs == 100)
        #expect(b.presentation?.presentationNs == 200)
        #expect(c.presentation == b.presentation)
    }

    /// A frame with no change copies the latest presentation.
    @Test func anUnchangedFrameCarriesTheShownPresentation() throws {
        let scene = CopyScene()
        scene.present(1, at: 9_000, sequence: 4)
        var taken = 0
        let id = scene.copy { taken += 1 }
        scene.reply(taking: [id], submission: nil)
        #expect(taken == 1)
        #expect(scene.delivered[id] == nil)
        scene.finish(id)
        let delivered = try #require(scene.delivered[id] ?? nil)
        #expect(delivered.presentation == FrameCopyPresentation(sequence: 4, presentationNs: 9_000))
    }

    /// A discarded submission delivers the copy without a presentation.
    @Test func aDiscardedPresentationDeliversWithoutOne() throws {
        let scene = CopyScene()
        let id = scene.copy()
        scene.reply(taking: [id], submission: 5)
        scene.finish(id)
        scene.scheduler.noteDiscarded(
            .init(outputID: CopyScene.output, outputGeneration: 1, serial: 5))
        let delivered = try #require(scene.delivered[id] ?? nil)
        #expect(delivered.presentation == nil)
    }

    /// A removed output fails its copies; a cancelled copy never completes.
    @Test func removalFailsAndCancellationSilences() throws {
        let scene = CopyScene()
        let cancelled = scene.copy()
        scene.scheduler.cancel(cancelled)
        #expect(scene.service.cancelledFrameCopies == [cancelled])
        scene.reply(taking: [cancelled], submission: nil)
        scene.finish(cancelled)

        let removed = scene.copy()
        scene.scheduler.outputRemoved(CopyScene.output)
        #expect(scene.delivered[cancelled] == nil)
        #expect(scene.delivered[removed].map { $0 == nil } == true)
        #expect(scene.service.cancelledFrameCopies == [cancelled, removed])
    }

    /// The renderer says that it cannot make a copy after the call that asked
    /// for it. The copy is over then: there is nothing left to cancel.
    @Test func aRefusedCopyFailsWhenTheRendererSaysSo() {
        let scene = CopyScene()
        let id = scene.copy()
        #expect(scene.delivered.isEmpty)
        scene.finish(id, .failed)
        #expect(scene.delivered[id].map { $0 == nil } == true)
        scene.scheduler.cancel(id)
        #expect(scene.service.cancelledFrameCopies.isEmpty)
    }

    /// A copy that waits for a change asks the output for no frame; a cursor
    /// move releases it when it draws the cursor, with the cursor then.
    @Test func aWaitingCopyAsksForNoFrameUntilTheCursorMoves() throws {
        let scene = CopyScene()
        let cursor = OutputCursor(
            pixels: [0, 0, 0, 255], width: 1, height: 1, x: 3, y: 4, generation: 1)
        var drawn = cursor
        let id = scene.scheduler.copy(
            RenderFrameCopy(
                outputID: CopyScene.output, width: 640, height: 480, destination: .pixels,
                cursor: cursor, waitsForChange: true),
            cursor: { drawn }
        ) { _ in }
        #expect(id == 1)
        #expect(scene.server.layout.display(id: CopyScene.output)?.clock.hasDemand == false)

        drawn = OutputCursor(
            pixels: [0, 0, 0, 255], width: 1, height: 1, x: 9, y: 9, generation: 1)
        scene.scheduler.cursorMoved(on: CopyScene.output)
        #expect(scene.service.releasedFrameCopies.map(\.id) == [1])
        #expect(scene.service.releasedFrameCopies.first?.cursor == drawn)
        #expect(scene.server.layout.display(id: CopyScene.output)?.clock.hasDemand == true)

        // Released once: a second move leaves it alone.
        scene.scheduler.cursorMoved(on: CopyScene.output)
        #expect(scene.service.releasedFrameCopies.count == 1)
    }

    @Test func anInitiallyHiddenCursorUpdatesUntilTheFrameTakesTheCopy() throws {
        let scene = CopyScene()
        var image: OutputCursor?
        let id = try #require(
            scene.scheduler.copy(
                RenderFrameCopy(
                    outputID: CopyScene.output, width: 640, height: 480, destination: .pixels,
                    cursor: nil, waitsForChange: true), cursor: { image }
            ) { _ in })
        image = OutputCursor(
            pixels: [1, 2, 3, 255], width: 1, height: 1, x: 6, y: 4, generation: 1)
        #expect(scene.scheduler.refreshCursor(on: CopyScene.output))
        image = OutputCursor(
            pixels: [1, 2, 3, 255], width: 1, height: 1, x: 8, y: 7, generation: 1)
        #expect(!scene.scheduler.refreshCursor(on: CopyScene.output))
        #expect(scene.service.releasedFrameCopies.last?.cursor == image)
        scene.reply(taking: [id], damage: [], submission: 1)
        image = nil
        #expect(!scene.scheduler.refreshCursor(on: CopyScene.output))
        #expect(scene.service.releasedFrameCopies.count == 2)
    }

    /// A copy's damage covers what changed since an earlier copy only when
    /// that copy held the frame before, or the same frame.
    @Test func aCopysDamageIsKnownOnlySinceTheFrameBefore() throws {
        let scene = CopyScene()
        let id = scene.copy()
        let changed = [RenderCaptureRegion(x: 1, y: 2, width: 3, height: 4)]
        scene.reply(taking: [id], frame: 8, damage: changed, submission: 1)
        scene.finish(id)
        scene.present(1, at: 1)
        let delivered = try #require(scene.delivered[id] ?? nil)
        #expect(delivered.frame == 8)
        #expect(delivered.damage(since: 7) == changed)
        #expect(delivered.damage(since: 8) == [])
        #expect(delivered.damage(since: 6) == nil)
        #expect(delivered.damage(since: nil) == nil)
    }
}
