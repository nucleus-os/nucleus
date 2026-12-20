import NucleusRendering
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

    let server = NucleusCompositorServer()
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

    /// The renderer's report for the copy `id`.
    func event(_ event: RenderFrameCopyEvent, for id: UInt64) {
        service.frameCopies[Int(id) - 1].onEvent(event)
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
        for id in [first, second] {
            scene.event(.presented(directScanout: false, frame: 1, damage: nil), for: id)
        }
        scene.scheduler.noteSubmitted(outputID: CopyScene.output, submissionID: 1, frame: 1)
        #expect(calls == [1])
        scene.scheduler.cancel(first)
    }

    @Test func aReplacementOutputCannotInheritASubmission() throws {
        let scene = CopyScene()
        var calls = 0
        let old = scene.copy { calls += 1 }
        scene.event(.presented(directScanout: false, frame: 9, damage: nil), for: old)
        scene.scheduler.outputRemoved(CopyScene.output)
        #expect(scene.delivered[old].map { $0 == nil } == true)

        // The replacement counts its frames from one again, and the old
        // binding's reply still comes.
        let next = scene.copy { calls += 1 }
        scene.event(.presented(directScanout: false, frame: 1, damage: nil), for: next)
        scene.event(.copied(nil), for: next)
        scene.scheduler.noteSubmitted(outputID: CopyScene.output, submissionID: 1, frame: 9)
        scene.scheduler.notePresented(
            outputID: CopyScene.output, submissionID: 1, presentationNs: 1_000, sequence: 1)
        #expect(scene.delivered[next] == nil)
        #expect(calls == 0)

        scene.scheduler.noteSubmitted(outputID: CopyScene.output, submissionID: 2, frame: 1)
        scene.scheduler.notePresented(
            outputID: CopyScene.output, submissionID: 2, presentationNs: 2_000, sequence: 1)
        let delivered = try #require(scene.delivered[next] ?? nil)
        #expect(delivered.presentation?.presentationNs == 2_000)
        #expect(calls == 1)
    }

    @Test func aCopyCarriesThePresentationOfTheFrameThatTookIt() throws {
        let scene = CopyScene()
        var taken = 0
        let id = scene.copy { taken += 1 }
        #expect(scene.server.layout.display(id: CopyScene.output)?.clock.hasDemand == true)

        scene.event(.presented(directScanout: true, frame: 1, damage: nil), for: id)
        scene.event(.copied(nil), for: id)
        #expect(taken == 0)
        scene.scheduler.noteSubmitted(outputID: CopyScene.output, submissionID: 7, frame: 1)
        #expect(taken == 1)
        #expect(scene.delivered[id] == nil)

        scene.scheduler.notePresented(
            outputID: CopyScene.output, submissionID: 7, presentationNs: 5_000, sequence: 31)
        let delivered = try #require(scene.delivered[id] ?? nil)
        #expect(
            delivered.presentation == FrameCopyPresentation(sequence: 31, presentationNs: 5_000))
        #expect(delivered.directScanout)
    }

    /// A frame's reply can come after its copy is ready and after an earlier
    /// frame flips: only its own submission times it. A copy whose frame
    /// never had a reply fails at the next one.
    @Test func aCopyCannotBorrowAnotherFramesTime() throws {
        let scene = CopyScene()
        let lost = scene.copy()
        scene.event(.presented(directScanout: false, frame: 2, damage: nil), for: lost)
        scene.event(.copied(nil), for: lost)
        let id = scene.copy()
        scene.event(.presented(directScanout: false, frame: 3, damage: nil), for: id)
        scene.event(.copied(nil), for: id)

        scene.scheduler.noteSubmitted(outputID: CopyScene.output, submissionID: 1, frame: 1)
        scene.scheduler.notePresented(
            outputID: CopyScene.output, submissionID: 1, presentationNs: 1_000, sequence: 10)
        #expect(scene.delivered.isEmpty)

        scene.scheduler.noteSubmitted(outputID: CopyScene.output, submissionID: 3, frame: 3)
        #expect(scene.delivered[lost].map { $0 == nil } == true)
        scene.scheduler.notePresented(
            outputID: CopyScene.output, submissionID: 3, presentationNs: 2_000, sequence: 11)
        let delivered = try #require(scene.delivered[id] ?? nil)
        #expect(
            delivered.presentation == FrameCopyPresentation(sequence: 11, presentationNs: 2_000))
    }

    /// A frame that draws nothing new copies what the output shows: its
    /// latest presentation.
    @Test func anUnchangedFrameCarriesTheShownPresentation() throws {
        let scene = CopyScene()
        scene.scheduler.notePresented(
            outputID: CopyScene.output, submissionID: 1, presentationNs: 9_000, sequence: 4)
        var taken = 0
        let id = scene.copy { taken += 1 }
        scene.event(.unchanged(frame: 1), for: id)
        #expect(taken == 0)
        scene.scheduler.noteUnchanged(outputID: CopyScene.output)
        #expect(taken == 1)
        scene.event(.copied(nil), for: id)
        let delivered = try #require(scene.delivered[id] ?? nil)
        #expect(delivered.presentation == FrameCopyPresentation(sequence: 4, presentationNs: 9_000))
    }

    /// A flip without a usable time delivers the copy without a presentation.
    @Test func aDiscardedPresentationDeliversWithoutOne() throws {
        let scene = CopyScene()
        let id = scene.copy()
        scene.event(.presented(directScanout: false, frame: 1, damage: nil), for: id)
        scene.scheduler.noteSubmitted(outputID: CopyScene.output, submissionID: 5, frame: 1)
        scene.event(.copied(nil), for: id)
        scene.scheduler.noteDiscarded(outputID: CopyScene.output, submissionID: 5)
        let delivered = try #require(scene.delivered[id] ?? nil)
        #expect(delivered.presentation == nil)
    }

    /// A removed output fails its copies; a cancelled copy never completes.
    @Test func removalFailsAndCancellationSilences() throws {
        let scene = CopyScene()
        let cancelled = scene.copy()
        scene.scheduler.cancel(cancelled)
        #expect(scene.service.cancelledFrameCopies == [cancelled])
        scene.event(.presented(directScanout: false, frame: 1, damage: nil), for: cancelled)
        scene.event(.copied(nil), for: cancelled)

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
        scene.event(.failed, for: id)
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
        scene.event(.presented(directScanout: false, frame: 1, damage: []), for: id)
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
        scene.event(.presented(directScanout: false, frame: 8, damage: changed), for: id)
        scene.scheduler.noteSubmitted(outputID: CopyScene.output, submissionID: 1, frame: 8)
        scene.event(.copied(nil), for: id)
        scene.scheduler.notePresented(
            outputID: CopyScene.output, submissionID: 1, presentationNs: 1, sequence: 1)
        let delivered = try #require(scene.delivered[id] ?? nil)
        #expect(delivered.frame == 8)
        #expect(delivered.damage(since: 7) == changed)
        #expect(delivered.damage(since: 8) == [])
        #expect(delivered.damage(since: 6) == nil)
        #expect(delivered.damage(since: nil) == nil)
    }
}
