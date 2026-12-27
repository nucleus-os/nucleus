import FramePlanning
import NucleusGraphics
import RenderModel
import Testing

@testable import FrameExecution

/// Which image holds an output's composition, and what of it the next frame
/// can build on.
@MainActor @Suite struct CompositionStoreTests {
    /// Draw `frame` where the store says, counting the images it asks for.
    private func begin(
        _ frame: PreparedFrame, in bench: FrameBench, made: inout [CompositionFormat]
    ) -> CompositionStore<FrameBench.Image>.Destination? {
        bench.content.compositions.begin(frame) { format in
            made.append(format)
            return .made(FrameBench.Image(format))
        }
    }

    /// Draw `frame` into a new image where it needs one.
    private func begin(
        _ frame: PreparedFrame, in bench: FrameBench
    ) -> CompositionStore<FrameBench.Image>.Destination? {
        var made: [CompositionFormat] = []
        return begin(frame, in: bench, made: &made)
    }

    @Test func anImageIsMadeOnceAndBuiltOn() throws {
        let bench = try FrameBench()
        let compositions = bench.content.compositions
        var made: [CompositionFormat] = []
        #expect(compositions.shown(by: 1) == nil)

        let first = try bench.prepare()
        #expect(first.damage.full)
        guard case .kept(let image)? = begin(first, in: bench, made: &made) else {
            Issue.record("no image")
            return
        }
        #expect(made == [CompositionFormat(width: 64, height: 64, range: .standard)])
        // Until it was drawn whole, it holds nothing to show or repair.
        #expect(compositions.shown(by: 1) == nil)
        compositions.drewWhole(1)
        #expect(compositions.shown(by: 1)?.image === image)
        bench.answer(bench.offer(first).offer)

        try bench.move(to: 8)
        let second = try bench.prepare()
        #expect(!second.damage.full)
        guard case .kept(let again)? = begin(second, in: bench, made: &made) else {
            Issue.record("no image")
            return
        }
        #expect(again === image)
        #expect(made.count == 1)
    }

    /// Colors the image cannot hold take another, drawn whole.
    @Test func anotherFormatTakesAnotherImage() throws {
        let bench = try FrameBench()
        try bench.show()
        let image = try #require(bench.content.compositions.shown(by: 1)?.image)
        bench.content.range = .extended
        try bench.move(to: 8)
        let frame = try bench.show()
        #expect(frame.damage.full)
        let shown = try #require(bench.content.compositions.shown(by: 1))
        #expect(shown.image !== image)
        #expect(shown.format.range == .extended)
    }

    /// A device without memory for the image a new format needs gets back the
    /// one it replaces. The output is still due, and its next frame, drawn
    /// whole, finds the room.
    @Test func aDeviceWithoutMemoryGetsTheOldImageBack() throws {
        let bench = try FrameBench()
        let compositions = bench.content.compositions
        try bench.show()
        bench.content.range = .extended
        try bench.move(to: 8)
        #expect(compositions.begin(try bench.prepare()) { _ in .unavailable } == nil)
        #expect(compositions.shown(by: 1) == nil)
        #expect(bench.content.storage.shortages > 0)
        bench.discardRecording()
        bench.finishWork()
        #expect(bench.content.storage.takenBytes == 0)
        _ = bench.admission.release(outputID: 1)
        #expect(try bench.show().damage.full)
        #expect(compositions.shown(by: 1)?.format.range == .extended)
    }

    /// Where no such image can be made the frame comes to nothing, and what
    /// the output held is what it still holds.
    @Test func anImageThatCannotBeMadeChangesNothing() throws {
        let bench = try FrameBench()
        let compositions = bench.content.compositions
        try bench.show()
        let image = try #require(compositions.shown(by: 1)?.image)
        let generation = compositions.generation(of: 1)
        bench.content.range = .extended
        try bench.move(to: 8)
        #expect(compositions.begin(try bench.prepare()) { _ in .unsupported } == nil)
        #expect(compositions.shown(by: 1)?.image === image)
        #expect(compositions.generation(of: 1) == generation)
        _ = bench.admission.release(outputID: 1)
        bench.content.range = .standard
        #expect(try !bench.show().damage.full)
    }

    /// A second output finds no room. The first keeps what it shows, and the
    /// second is still due once there is some.
    @Test func anOutputWithoutRoomIsStillDue() throws {
        let bytes = CompositionFormat(width: 64, height: 64, range: .standard).bytes
        let bench = try FrameBench(outputs: [1, 2], limits: .init(budget: bytes, ceiling: bytes))
        let compositions = bench.content.compositions
        try bench.show(1)
        let image = try #require(compositions.shown(by: 1)?.image)
        var made: [CompositionFormat] = []
        #expect(begin(try bench.prepare(2), in: bench, made: &made) == nil)
        #expect(made.isEmpty)
        #expect(compositions.shown(by: 2) == nil)
        #expect(compositions.shown(by: 1)?.image === image)
        #expect(bench.content.storage.refusals == 1)

        bench.discardRecording()
        _ = bench.admission.release(outputID: 2)
        compositions.forget(1)
        bench.finishWork()
        #expect(try bench.show(2).damage.full)
        #expect(compositions.shown(by: 2) != nil)
    }

    /// An image of another format does not fit beside the one it replaces,
    /// which therefore goes first, even if the device must finish with it
    /// before the output can show anything new.
    @Test(arguments: [false, true])
    func anImageGoesFirstWhereItsReplacementDoesNotFitBesideIt(isRead: Bool) throws {
        let bytes = CompositionFormat(width: 64, height: 64, range: .extended).bytes
        let bench = try FrameBench(limits: .init(budget: bytes, ceiling: bytes))
        let compositions = bench.content.compositions
        try bench.show()
        if !isRead { bench.finishWork() }
        bench.content.range = .extended
        try bench.move(to: 8)
        if isRead {
            var made: [CompositionFormat] = []
            let frame = try bench.prepare()
            #expect(begin(frame, in: bench, made: &made) == nil)
            #expect(made.isEmpty)
            #expect(compositions.shown(by: 1) == nil)
            #expect(bench.admission.staleness(of: frame, holding: bench.content) == .history)
            bench.discardRecording()
            _ = bench.admission.release(outputID: 1)
            bench.finishWork()
        }
        #expect(try bench.show().damage.full)
        #expect(compositions.shown(by: 1)?.format.range == .extended)
        #expect(bench.content.storage.takenBytes == bytes)
    }

    /// A discarded recording may have left anything in the image. A frame that
    /// repairs it is refused, and one drawn whole takes it.
    @Test func aDiscardedRecordingLeavesNothingToRepair() throws {
        let bench = try FrameBench()
        let compositions = bench.content.compositions
        try bench.show()
        try bench.move(to: 8)
        let repair = try bench.prepare()
        #expect(!repair.damage.full)
        #expect(begin(repair, in: bench) != nil)
        compositions.settle(submitted: false)
        #expect(compositions.shown(by: 1) == nil)
        #expect(begin(repair, in: bench) == nil)
        // The frame was of a composition that is no more.
        #expect(bench.admission.staleness(of: repair, holding: bench.content) == .history)
        _ = bench.admission.release(outputID: 1)
        #expect(try bench.show().damage.full)
        #expect(compositions.shown(by: 1) != nil)
    }

    /// The next frame's damage compares with what the display accepted. A
    /// refused frame may have drawn over that.
    @Test func onlyAnAcceptedFrameIsBuiltOn() throws {
        let bench = try FrameBench()
        let compositions = bench.content.compositions
        let first = try bench.show()
        #expect(compositions.history(of: 1).layers == first.plan.drawn)
        try bench.move(to: 8)
        let second = try bench.prepare()
        #expect(begin(second, in: bench) != nil)
        let offer = bench.offer(second).offer
        #expect(compositions.history(of: 1).layers == first.plan.drawn)
        bench.answer(offer, .refused)
        let history = compositions.history(of: 1)
        #expect(history.layers == first.plan.drawn)
        #expect(!history.isIntact)
        #expect(try bench.show().damage.full)
    }

    /// An output whose frames go into the display's images keeps an image for
    /// a copy, and a while after it. Getting it back costs a full draw.
    @Test func anImageOutlastsTheFramesThatNeedIt() throws {
        let bench = try FrameBench()
        let compositions = bench.content.compositions
        #expect(try bench.show(isDirect: true).isDirect)
        #expect(compositions.drawsDirectly(1))
        #expect(compositions.shown(by: 1) == nil)

        try bench.move(to: 5)
        #expect(try !bench.show(copies: [7], isDirect: true).isDirect)
        #expect(!compositions.drawsDirectly(1))
        for step in 0..<CompositionRetention.heldFrames {
            try bench.move(to: Float(6 + step % 2))
            let frame = try bench.show(isDirect: true)
            #expect(!frame.isDirect && !frame.damage.full, "step \(step)")
        }
        try bench.move(to: 9)
        #expect(try bench.show(isDirect: true).isDirect)
        #expect(compositions.shown(by: 1) == nil)
        #expect(compositions.drawsDirectly(1))
    }

    /// Keeping an image that no frame needs saves work, which is no reason to
    /// go without something a frame does need.
    @Test func anImageNoFrameNeedsGoesWhileMemoryIsShort() throws {
        let bench = try FrameBench()
        #expect(try !bench.show(copies: [7], isDirect: true).isDirect)
        try bench.move(to: 5)
        #expect(try !bench.show(isDirect: true).isDirect)
        bench.content.storage.deviceRefused()
        try bench.move(to: 6)
        #expect(try bench.show(isDirect: true).isDirect)
        #expect(bench.content.compositions.drawsDirectly(1))
    }

    /// Recording for one output says nothing of another's image, and nothing
    /// is drawn whole that no recording was begun for.
    @Test func eachOutputHasACompositionOfItsOwn() throws {
        let bench = try FrameBench(outputs: [1, 2])
        let compositions = bench.content.compositions
        try bench.show(1)
        compositions.drewWhole(2)
        #expect(compositions.shown(by: 2) == nil)
        try bench.show(2)
        let first = try #require(compositions.shown(by: 1)?.image)
        let second = try #require(compositions.shown(by: 2)?.image)
        #expect(first !== second)

        try bench.move(to: 8)
        #expect(begin(try bench.prepare(1), in: bench) != nil)
        compositions.settle(submitted: false)
        #expect(compositions.shown(by: 1) == nil)
        #expect(compositions.shown(by: 2)?.image === second)
        compositions.forget(2)
        #expect(compositions.shown(by: 2) == nil)
        #expect(compositions.history(of: 2).layers == nil)
    }
}
