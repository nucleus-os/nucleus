import FramePlanning
import NucleusGraphics
import RenderModel
import Testing

@testable import FrameExecution

/// When the image of the stationary stack is made, what of it a frame reads
/// and when it goes.
@MainActor @Suite struct RetainedGroupTests {
    private final class Lane {
        let bench: FrameBench
        let group: RetainedGroup<FrameBench.Image>
        var pending: Set<UInt64> = []
        var images: [CompositionFormat] = []
        var canMake = true

        @MainActor init(_ bench: FrameBench) {
            self.bench = bench
            group = RetainedGroup(storage: bench.content.storage)
        }

        /// The group work of a frame, which its display then accepts.
        /// `submits` says what became of its recording.
        @MainActor func work(
            _ output: UInt64 = 1, submits: Bool = true
        ) throws -> FrameComposition.Group? {
            let frame = try bench.prepare(output)
            _ = try #require(
                bench.content.compositions.begin(frame) { .made(FrameBench.Image($0)) })
            let held = group.prepare(frame, hasPendingAcquire: { pending.contains($0) }) {
                guard canMake else { return .unavailable }
                images.append($0)
                return .made(FrameBench.Image($0))
            }
            if frame.damage.full { bench.content.compositions.drewWhole(output) }
            group.settle(submitted: submits)
            bench.answer(bench.offer(frame).offer)
            return held?.work
        }

        @MainActor func move(_ output: UInt64 = 1, to x: Float) throws -> FrameComposition.Group? {
            try bench.move(to: x)
            return try work(output)
        }
    }

    /// Two layers lie beneath the window, so an image of them spares a repair
    /// one of the two: as many pixels as it has.
    @Test func theImageHasToSpareAFrameEnough() throws {
        func firstMove(stackSaving: UInt64) throws -> FrameComposition.Group? {
            let lane = Lane(
                try FrameBench(limits: .init(deviceBytes: 0, stackSaving: stackSaving)))
            _ = try lane.work()
            return try lane.move(to: 8)
        }
        let repair = try #require(try firstMove(stackSaving: 1)).read.pixelCount
        #expect(try firstMove(stackSaving: repair) != nil)
        #expect(try firstMove(stackSaving: repair + 1) == nil)
    }

    /// Glass that moves over still glass takes the place of what that had
    /// filtered, so every frame would filter for both. The image is worth it
    /// for as long as they overlap, however few pixels they have, and not for
    /// the one filter that gives the still glass its samples back.
    @Test func theImageSparesFiltersThatEveryFrameRepeats() throws {
        let bench = try FrameBench(side: 192, limits: .init(deviceBytes: 0))
        let lane = Lane(bench)
        let moving: UInt64 = 5
        try bench.publish { change in
            for (id, w, h) in [(UInt64(4), Float(100), Float(30)), (moving, 40, 40)] {
                var glass = FrameBench.layer(id, x: 20, y: 20, w: w, h: h)
                glass.backdropAttachment = BackdropAttachment(
                    materialRole: .default, clearBlurSigma: nil, blendingMode: .behindWindow,
                    state: .active, appearance: .auto, emphasized: false, mask: .none,
                    shape: .rect((0, 0, w, h)))
                change.created.append(glass)
                change.inserted.append(LayerInserted(nodeId: id, parentId: 0, index: .max))
            }
        }
        func move(x: Float, y: Float) throws -> FrameComposition.Group? {
            try bench.publish { change in
                var update = LayerPropertyUpdate(nodeId: moving)
                update.position = Point2D(x: x, y: y)
                change.propertyUpdates = [update]
            }
            return try lane.work()
        }
        _ = try lane.work()
        for x in [24, 28, 32] as [Float] {
            #expect(try move(x: x, y: 20) != nil)
        }
        #expect(lane.images.count == 1)
        for y in [120, 124, 120] as [Float] {
            #expect(try move(x: 32, y: y) == nil)
        }
    }

    /// Moving back and forth over the same pixels draws the stack beneath
    /// once.
    @Test func aRepairReadsWhatTheImageHolds() throws {
        let lane = Lane(try FrameBench())
        // A frame drawn whole has no use for it.
        #expect(try lane.work() == nil)
        #expect(lane.images.isEmpty)

        let first = try #require(try lane.move(to: 8))
        #expect(first.held.isEmpty)
        #expect(first.write == first.read)
        let second = try #require(try lane.move(to: 12))
        #expect(!second.write.isEmpty && second.write != second.read)
        #expect(second.held == first.valid)
        let third = try #require(try lane.move(to: 8))
        #expect(third.write.isEmpty)
        #expect(lane.images == [CompositionFormat(width: 64, height: 64, range: .standard)])
    }

    /// A planned write counts once its recording was submitted. A discarded
    /// one may have overwritten what was held before.
    @Test func aDiscardedRecordingLeavesNothingToRead() throws {
        let lane = Lane(try FrameBench())
        _ = try lane.work()
        _ = try lane.move(to: 8)
        try lane.bench.move(to: 12)
        #expect(try lane.work(submits: false) != nil)
        let next = try #require(try lane.move(to: 8))
        #expect(next.held.isEmpty)
        #expect(next.write == next.read)
        #expect(lane.images.count == 1)
    }

    /// New content under the image, or a change of its layers, has the stack
    /// drawn again.
    @Test func contentThatChangesIsDrawnAgain() throws {
        let lane = Lane(try FrameBench())
        _ = try lane.work()
        _ = try lane.move(to: 8)
        lane.bench.content.clients[FrameBench.client] = 2
        let next = try #require(try lane.move(to: 12))
        #expect(next.held.isEmpty)
        #expect(lane.images.count == 1)
    }

    /// Nothing drawn under another lock or by another context is read.
    @Test func aLockOrContextChangeLetsGoOfTheImage() throws {
        let lane = Lane(try FrameBench())
        _ = try lane.work()
        _ = try lane.move(to: 8)
        try lane.bench.publish(lock: [1: [compositorContextId]], lockGeneration: 1)
        #expect(try lane.work() == nil)
        try lane.bench.publish(lockGeneration: 2)
        #expect(try lane.work() == nil)
        #expect(try #require(try lane.move(to: 12)).held.isEmpty)
        #expect(lane.images.count == 2)

        lane.bench.admission.contextChanged()
        #expect(try #require(try lane.move(to: 8)).held.isEmpty)
        #expect(lane.images.count == 3)
    }

    /// A client whose producer has yet to finish cannot be kept. The image
    /// ages while the frames go on without it.
    @Test func theImageGoesOnceNothingUsesIt() throws {
        let lane = Lane(try FrameBench())
        _ = try lane.work()
        _ = try lane.move(to: 8)
        lane.pending = [FrameBench.client]
        for step in 0..<(CompositionRetention.heldFrames - 1) {
            #expect(try lane.move(to: Float(10 + step % 2)) == nil)
        }
        lane.pending = []
        _ = try #require(try lane.move(to: 8))
        #expect(lane.images.count == 1)

        lane.pending = [FrameBench.client]
        for step in 0..<CompositionRetention.heldFrames {
            #expect(try lane.move(to: Float(10 + step % 2)) == nil)
        }
        lane.pending = []
        #expect(try #require(try lane.move(to: 8)).held.isEmpty)
        #expect(lane.images.count == 2)
    }

    /// Two outputs in turn would each evict the other's image. The first keeps
    /// it until it falls idle.
    @Test func anotherOutputDoesNotTakeTheImage() throws {
        let lane = Lane(try FrameBench(outputs: [1, 2]))
        _ = try lane.work(1)
        _ = try lane.work(2)
        for step in 0..<4 {
            #expect(try lane.move(1, to: Float(8 + step)) != nil)
            #expect(try lane.work(2) == nil)
        }
        #expect(lane.images.count == 1)
        // The second output's last frame was the first without a use for it.
        for step in 1..<CompositionRetention.heldFrames {
            #expect(try lane.move(2, to: Float(8 + step % 2)) == nil)
        }
        #expect(try lane.move(2, to: 14) != nil)
        #expect(lane.images.count == 2)
    }

    /// A system short of memory gets the image back once the device finished
    /// reading it. The next repair draws the stack again, into the
    /// composition, which nothing could draw again.
    @Test func anImageThatGaveWayIsDrawnAgain() throws {
        let lane = Lane(try FrameBench())
        let storage = lane.bench.content.storage
        _ = try lane.work()
        let shown = try #require(lane.bench.content.compositions.shown(by: 1)?.image)
        _ = try lane.move(to: 8)
        storage.relieve()
        #expect(try !#require(try lane.move(to: 12)).held.isEmpty)
        #expect(lane.images.count == 1)

        lane.bench.finishWork()
        storage.relieve()
        #expect(storage.bytes(of: .group) == 0)
        let next = try #require(try lane.move(to: 8))
        #expect(next.held.isEmpty && next.write == next.read)
        #expect(lane.images.count == 2)
        #expect(lane.bench.content.compositions.shown(by: 1)?.image === shown)
    }

    /// What an output shows takes the image's room, and the image never takes
    /// any beyond the budget.
    @Test func theImageGivesWayToACompositionAndStaysWithinTheBudget() throws {
        let bytes = CompositionFormat(width: 64, height: 64, range: .standard).bytes
        let lane = Lane(
            try FrameBench(
                outputs: [1, 2],
                limits: .init(budget: 2 * bytes, ceiling: 4 * bytes, stackSaving: 1)))
        _ = try lane.work(1)
        #expect(try lane.move(1, to: 8) != nil)
        lane.bench.finishWork()
        _ = try lane.work(2)
        #expect(lane.bench.content.storage.bytes(of: .group) == 0)
        #expect(try lane.move(1, to: 12) == nil)
        #expect(lane.images.count == 1)
    }

    /// The image is optional: without memory for it frames are drawn without,
    /// and while memory is short it goes and is not asked for. An output too
    /// large for the budget never asks.
    @Test func framesGoOnWithoutTheImage() throws {
        let lane = Lane(try FrameBench())
        let storage = lane.bench.content.storage
        _ = try lane.work()
        lane.canMake = false
        #expect(try lane.move(to: 8) == nil)
        lane.canMake = true
        #expect(storage.isShort)
        var frames = 0
        while try lane.move(to: Float(10 + frames % 2)) == nil, frames < 200 { frames += 1 }
        #expect(frames > 1 && frames < 200 && !storage.isShort)
        #expect(lane.images.count == 1)

        storage.deviceRefused()
        #expect(try lane.move(to: 14) == nil)
        lane.bench.finishWork()
        #expect(storage.bytes(of: .group) == 0)

        let side = UInt32(8192)
        #expect(
            UInt64(side) * UInt64(side) * ContentRange.standard.bytesPerPixel
                > RetainedGroup<FrameBench.Image>.budget)
        let large = Lane(try FrameBench(side: side))
        _ = try large.work()
        #expect(try large.move(to: 8) == nil)
        #expect(large.images.isEmpty)
    }
}
