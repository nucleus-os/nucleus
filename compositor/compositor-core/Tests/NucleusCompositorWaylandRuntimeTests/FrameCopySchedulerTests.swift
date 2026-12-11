import NucleusCompositorServer
import NucleusCompositorServerTypes
import Testing

@testable import NucleusCompositorWaylandRuntime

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
    func copy() -> UInt64 {
        // The spy numbers copies from 1 in order.
        let id = UInt64(service.frameCopies.count + 1)
        let returned = scheduler.copy(
            RenderFrameCopy(
                outputID: Self.output, width: 640, height: 480, destination: .pixels)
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
    /// The backend reports the frame's submission inside the pass, before or
    /// after the renderer reports the copy as taken: either way the copy
    /// carries that submission's presentation.
    @Test(arguments: [true, false])
    func aCopyCarriesThePresentationOfTheFrameThatTookIt(submissionFirst: Bool) throws {
        let scene = CopyScene()
        let id = scene.copy()
        #expect(scene.server.layout.display(id: CopyScene.output)?.clock.hasDemand == true)

        if submissionFirst {
            scene.scheduler.noteSubmitted(outputID: CopyScene.output, submissionID: 7)
            scene.event(.presented(directScanout: true), for: id)
        } else {
            scene.event(.presented(directScanout: true), for: id)
            scene.scheduler.noteSubmitted(outputID: CopyScene.output, submissionID: 7)
        }
        scene.scheduler.renderPassEnded()
        scene.event(.copied(nil), for: id)
        #expect(scene.delivered[id] == nil)

        scene.scheduler.notePresented(
            outputID: CopyScene.output, submissionID: 7, presentationNs: 5_000, sequence: 31)
        let delivered = try #require(scene.delivered[id] ?? nil)
        #expect(
            delivered.presentation == FrameCopyPresentation(sequence: 31, presentationNs: 5_000))
        #expect(delivered.directScanout)
    }

    /// A submission reported after its pass ended is still the frame's: the
    /// copy waits for the output's next submission, not an earlier one's
    /// presentation.
    @Test func aLateSubmissionReportStillPairsWithItsFrame() throws {
        let scene = CopyScene()
        scene.scheduler.noteSubmitted(outputID: CopyScene.output, submissionID: 2)
        scene.scheduler.renderPassEnded()

        let id = scene.copy()
        scene.event(.presented(directScanout: false), for: id)
        scene.scheduler.renderPassEnded()
        scene.event(.copied(nil), for: id)
        scene.scheduler.notePresented(
            outputID: CopyScene.output, submissionID: 2, presentationNs: 1_000, sequence: 10)
        #expect(scene.delivered[id] == nil)

        scene.scheduler.noteSubmitted(outputID: CopyScene.output, submissionID: 3)
        scene.scheduler.renderPassEnded()
        scene.scheduler.notePresented(
            outputID: CopyScene.output, submissionID: 3, presentationNs: 2_000, sequence: 11)
        let delivered = try #require(scene.delivered[id] ?? nil)
        #expect(delivered.presentation?.sequence == 11)
        #expect(!delivered.directScanout)
    }

    /// A pass that draws nothing new copies what the output shows: its
    /// latest presentation.
    @Test func anUnchangedFrameCarriesTheShownPresentation() throws {
        let scene = CopyScene()
        scene.scheduler.notePresented(
            outputID: CopyScene.output, submissionID: 1, presentationNs: 9_000, sequence: 4)
        let id = scene.copy()
        scene.event(.unchanged, for: id)
        scene.event(.copied(nil), for: id)
        let delivered = try #require(scene.delivered[id] ?? nil)
        #expect(delivered.presentation == FrameCopyPresentation(sequence: 4, presentationNs: 9_000))
    }

    /// A flip without a usable time delivers the copy without a presentation.
    @Test func aDiscardedPresentationDeliversWithoutOne() throws {
        let scene = CopyScene()
        let id = scene.copy()
        scene.event(.presented(directScanout: false), for: id)
        scene.scheduler.noteSubmitted(outputID: CopyScene.output, submissionID: 5)
        scene.scheduler.renderPassEnded()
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
        scene.event(.presented(directScanout: false), for: cancelled)
        scene.event(.copied(nil), for: cancelled)

        let removed = scene.copy()
        scene.scheduler.outputRemoved(CopyScene.output)
        #expect(scene.delivered[cancelled] == nil)
        #expect(scene.delivered[removed].map { $0 == nil } == true)
        #expect(scene.service.cancelledFrameCopies == [cancelled, removed])
    }
}
