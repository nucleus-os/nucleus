import BitmeadowGeometry
import RenderModel
import Testing

@testable import BitmeadowUI

/// Content is prepared beyond the visible area while nothing else happens,
/// and ahead of a motion, so a fling outlasts a busy UI.
@MainActor
@Suite struct ScrollPreparationTests {
    private static let rowHeight = 25.0

    @MainActor
    private final class Content {
        var list: ListView!
        var made = 0
    }

    private func makeList(rows: Int = 10_000, height: Double = 800) throws -> (
        ScrollStage, Content
    ) {
        let content = Content()
        let stage = try ScrollStage {
            let list = ListView()
            list.frame = Rect(x: 0, y: 0, width: 300, height: height)
            list.rowHeight = Self.rowHeight
            let context = list.uiContext
            list.makeRow = { [unowned content] in
                content.made += 1
                return context.construct { View() }
            }
            list.applySnapshot(try! CollectionSnapshot(ids: Array(0..<rows)))
            content.list = list
            return list
        }
        return (stage, content)
    }

    /// Frames until the scene asks for no more, and how many that took.
    private func settle(_ stage: ScrollStage, from time: inout UInt64) throws -> Int {
        for count in 0..<200 {
            guard stage.uiContext.needsAnotherFrame else { return count }
            time += 16
            _ = try stage.frame(at: ScrollStage.ms(time))
        }
        Issue.record("the scene never went idle")
        return 200
    }

    @Test func aListAtRestPreparesItsSurroundingsAndStops() throws {
        let (stage, content) = try makeList()
        let list = content.list!
        var time: UInt64 = 0
        _ = try stage.frame(at: ScrollStage.ms(time))
        var before = list.materializedRowCount
        #expect(before <= 32 + 17)
        while stage.uiContext.needsAnotherFrame {
            time += 16
            _ = try stage.frame(at: ScrollStage.ms(time))
            // Half a viewport a frame, so a frame's work stays small.
            #expect(list.materializedRowCount - before <= 17)
            before = list.materializedRowCount
        }
        // At the top there is nothing above to prepare.
        #expect(list.preparedCoverage.verticalSpan.low == 0)
        #expect(list.preparedCoverage.verticalSpan.high == 800 + 1_500)
        let made = content.made
        list.setNeedsLayout()
        _ = try stage.frame(at: ScrollStage.ms(time + 16))
        #expect(!stage.uiContext.needsAnotherFrame)
        #expect(content.made == made)
    }

    @Test func aFlingOutlastsAStalledUI() async throws {
        let (stage, content) = try makeList()
        let list = content.list!
        var time: UInt64 = 0
        _ = try stage.frame(at: ScrollStage.ms(time))
        _ = try settle(stage, from: &time)
        // 3,000 points per second, a sample every 8 ms.
        for step in 1...10 as ClosedRange<UInt64> {
            time += 8
            _ = list.handleEvent(
                Event(
                    type: .scrollWheel, timestampNanoseconds: ScrollStage.ms(time),
                    scrollDeltaY: 24, scrollSource: .finger,
                    scrollPhase: step == 1 ? .began : .changed))
            if step % 2 == 0 { _ = try stage.frame(at: ScrollStage.ms(time)) }
        }
        _ = list.handleEvent(
            Event(
                type: .scrollWheel, timestampNanoseconds: ScrollStage.ms(time + 1),
                scrollPhase: .ended))
        #expect(list.interactionPhase == .decelerating)
        time += 16
        let released = try stage.frame(at: ScrollStage.ms(time))

        // The UI now stands still for half a second.
        var last = try stage.offset(released, at: ScrollStage.ms(time))
        for step in 1...31 as ClosedRange<UInt64> {
            let now = try stage.offset(released, at: ScrollStage.ms(time + step * 16))
            #expect(now > last, "held at \(now) after \(step * 16) ms")
            last = now
        }
        #expect(last > 700)
        let resumed = try stage.frame(at: ScrollStage.ms(time + 500))
        #expect(try stage.offset(resumed, at: ScrollStage.ms(time + 500)) >= last)
        time += 500
        _ = try await stage.run(from: time, to: time + 4_000)
        #expect(list.interactionPhase == .idle)
    }

    @Test func aLongScrollHoldsABoundedNumberOfRows() throws {
        let (stage, content) = try makeList()
        let list = content.list!
        var time: UInt64 = 0
        _ = try stage.frame(at: ScrollStage.ms(time))
        var most = 0
        for step in 0..<120 {
            time += 16
            let down = step < 80
            _ = list.handleEvent(
                Event(
                    type: .scrollWheel, timestampNanoseconds: ScrollStage.ms(time),
                    scrollDeltaY: down ? 60 : -60, scrollSource: .finger,
                    scrollPhase: step == 0 ? .began : .changed))
            _ = try stage.frame(at: ScrollStage.ms(time))
            most = max(most, list.materializedRowCount)
        }
        // The viewport, one side at rest and twice that ahead of the motion.
        let bound = Int((800 + 1_500 + 3_000) / Self.rowHeight) + 4
        #expect(most <= bound)
        #expect(content.made <= bound + 34, "rows are reused")
        #expect(list.preparedCoverage.verticalSpan.low <= list.contentOffset.y)
    }

    @Test func memoryPressureLeavesTheVisibleRows() throws {
        let (stage, content) = try makeList()
        let list = content.list!
        var time: UInt64 = 0
        _ = try stage.frame(at: ScrollStage.ms(time))
        _ = try settle(stage, from: &time)
        #expect(list.materializedRowCount > 60)
        stage.uiContext.handleMemoryPressure()
        #expect(list.materializedRowCount == 32)
        #expect(list.reusePoolCount == 0)
        time += 16
        _ = try stage.frame(at: ScrollStage.ms(time))
        #expect(try settle(stage, from: &time) == 0)
        #expect(list.materializedRowCount == 32)

        list.contentOffset.y = 100
        _ = try settle(stage, from: &time)
        #expect(list.materializedRowCount > 60, "a scroll prepares again")
    }

    /// Any document can make its content as it is needed.
    @MainActor
    private final class Document: View {
        var requests: [Rect] = []
        var limit = Double.infinity

        override func prepareContent(in rect: Rect) {
            requests.append(rect)
            var rect = rect
            rect.size.height = min(rect.size.height, limit)
            super.prepareContent(in: rect)
        }
    }

    @Test func aDocumentPreparesItselfAndDecidesWhenToStop() throws {
        var scroll: ScrollView!
        var document: Document!
        let stage = try ScrollStage {
            scroll = ScrollView()
            scroll.frame = Rect(x: 0, y: 0, width: 200, height: 200)
            document = Document()
            document.frame = Rect(x: 0, y: 0, width: 200, height: 5_000)
            document.preparedContentRect = .zero
            document.limit = 350
            scroll.documentView = document
            return scroll
        }
        var time: UInt64 = 0
        _ = try stage.frame(at: ScrollStage.ms(time))
        #expect(document.requests.first == Rect(x: 0, y: 0, width: 200, height: 200))
        _ = try settle(stage, from: &time)
        #expect(document.preparedContentRect?.size.height == 350)
        #expect(document.requests.count <= 5)

        // Discarding the rest has it prepared again.
        document.limit = .infinity
        document.preparedContentRect = Rect(x: 0, y: 0, width: 200, height: 200)
        _ = try settle(stage, from: &time)
        #expect(document.preparedContentRect?.size.height == 600)
    }
}
