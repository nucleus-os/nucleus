import UITestSupport
import Testing

@testable import BitmeadowUI

/// A list of titled sections, whose headers float.
@MainActor
@Suite(.uiContext) struct ListSectionTests {
    /// Sections named by letter, with rows of 20 below headers of 30.
    private func sections(_ counts: [Int]) -> CollectionSnapshot {
        var next = 0
        return try! CollectionSnapshot(
            sections: counts.enumerated().map { index, count in
                defer { next += count }
                return CollectionSection(
                    id: "section \(index)",
                    items: (next..<next + count).map { CollectionItem(id: $0) })
            })
    }

    private func makeList(_ counts: [Int], height: Double = 100, measures: Bool = false)
        -> ListView
    {
        let list = ListView()
        list.frame = Rect(x: 0, y: 0, width: 200, height: height)
        list.rowHeight = 20
        list.sectionHeaderHeight = 30
        if measures { list.measureRow = { _, _ in 20 } }
        list.makeRow = { View() }
        list.makeSectionHeader = { View() }
        list.applySnapshot(sections(counts))
        list.layoutIfNeeded()
        return list
    }

    @Test(arguments: [false, true]) func rowsLieBelowTheirHeaders(measures: Bool) {
        // The second section is empty, and still has a header.
        let list = makeList([3, 0, 5], measures: measures)
        #expect(list.contentHeight == 3 * 30 + 8 * 20)
        #expect((0..<4).map(list.offset(forRow:)) == [30, 50, 70, 150])
        #expect(list.rowIndex(at: Point(x: 0, y: 10)) == nil)
        #expect(list.rowIndex(at: Point(x: 0, y: 30)) == 0)
        #expect(list.rowIndex(at: Point(x: 0, y: 89)) == 2)
        #expect(list.rowIndex(at: Point(x: 0, y: 95)) == nil)
        #expect(list.visibleRowRange() == 0..<3)
        list.contentOffset.y = 100
        #expect(list.visibleRowRange() == 3..<6)
        #expect(list.rect(forHeaderOfSection: 1)?.origin.y == 90, "the next one pushes it")
        #expect(list.rect(forHeaderOfSection: 3) == nil)
    }

    @Test func aHeaderStaysUntilTheNextPushesIt() throws {
        let list = makeList([10, 10])
        list.contentOffset.y = 60
        let header = try #require(list.headerView(forSection: 0))
        #expect(header.frame.origin.y == 60)
        #expect(list.rowIndex(at: Point(x: 0, y: 10)) == nil, "the header covers the row")
        #expect(list.rowIndex(at: Point(x: 0, y: 30)) == 3)
        // The next header is 15 from the top, so half of this one is left.
        list.contentOffset.y = 215
        #expect(header.frame.origin.y == 200)
        #expect(list.headerView(forSection: 1)?.frame.origin.y == 230)

        list.contentInsets.top = 10
        list.contentOffset.y = 60
        #expect(header.frame.origin.y == 70, "it stays below what covers the list")
        list.floatsSectionHeaders = false
        #expect(header.frame.origin.y == 0)
    }

    @Test func headersAreReusedAndReconfigured() {
        let list = makeList(Array(repeating: 2, count: 200))
        var made = 0
        var titles: [ObjectIdentifier: Int] = [:]
        list.makeSectionHeader = {
            made += 1
            return View()
        }
        list.configureSectionHeader = { view, _, index in titles[ObjectIdentifier(view)] = index }
        for offset in stride(from: 0.0, through: 10_000, by: 90) {
            list.contentOffset.y = offset
            let section = Int(offset / 70)
            let header = list.headerView(forSection: section)
            #expect(header?.isHidden == false)
            if section > 10 { #expect(header.map { titles[ObjectIdentifier($0)] } == section) }
        }
        #expect(made < 30)
    }

    @Test func aRowIsScrolledClearOfTheHeader() {
        let list = makeList([20])
        list.contentOffset.y = 300
        list.scrollRowToVisible(5)
        #expect(list.contentOffset.y == list.offset(forRow: 5) - 30)
        #expect(list.rowIndex(at: Point(x: 0, y: 30)) == 5)
        list.scrollRowToVisible(12)
        #expect(list.contentOffset.y == list.offset(forRow: 12) + 20 - 100)
    }

    @Test func rowsAddedAboveMoveNothingOnScreen() {
        let list = makeList([10, 10])
        // The top lies in the second header.
        list.contentOffset.y = 240
        let row = list.offset(forRow: 10) - list.contentOffset.y
        list.applySnapshot(
            try! CollectionSnapshot(
                sections: [
                    CollectionSection(id: "new", items: [CollectionItem(id: "added")])
                ] + list.snapshot.sections))
        #expect(list.offset(forRow: 11) - list.contentOffset.y == row)
    }

    @Test func rowsStayBelowHeadersInTheViewOrder() throws {
        let list = makeList([50, 50])
        list.contentOffset.y = 700
        let header = try #require(list.headerView(forSection: 0))
        let document = try #require(list.documentView)
        #expect(header.parentView === document.childViews.last)
        #expect(document.childViews.count > 4)
    }

    @Test func aSectionIsNamedOnce() {
        #expect(throws: CollectionSnapshotError.duplicateSectionID(CollectionItemID("a"))) {
            try CollectionSnapshot(sections: [
                CollectionSection(id: "a", items: []), CollectionSection(id: "a", items: []),
            ])
        }
        #expect(throws: CollectionSnapshotError.duplicateItemID(CollectionItemID(1))) {
            try CollectionSnapshot(sections: [
                CollectionSection(id: "a", items: [CollectionItem(id: 1)]),
                CollectionSection(id: "b", items: [CollectionItem(id: 1)]),
            ])
        }
    }

    /// Drag the row at `start` to `end`, and return each section's items.
    private func drag(_ list: ListView, from start: Double, to end: Double) async -> [[Int]] {
        let before = list.snapshot
        let window = Window(title: "List", frame: list.frame)
        window.setContentView(list)
        window.orderFront()
        let scene = WindowScene(inMemoryWindows: [window])
        scene.displayBounds = list.frame
        scene.makeKey(window)
        list.layoutIfNeeded()
        _ = list.handleEvent(
            Event(
                type: .pointerDown, location: Point(x: 20, y: start), pointerTool: .mouse))
        #expect(scene.beginDrag(from: list, at: Point(x: 20, y: start)) != nil)
        _ = scene.updateDrag(at: Point(x: 20, y: end))
        #expect(await scene.drop(at: Point(x: 20, y: end)) == .performed(.move))
        let all = Dictionary(
            uniqueKeysWithValues: (0..<before.items.count).map { (CollectionItemID($0), $0) })
        return list.snapshot.sections.map { $0.items.compactMap { all[$0.id] } }
    }

    @Test(arguments: [
        // Rows 0 and 1 lie at 30 and 50, and 2 and 3 at 100 and 120.
        (35.0, 68.0, [[1, 0], [2, 3]]),
        (35.0, 75.0, [[1], [0, 2, 3]]),
        (35.0, 138.0, [[1], [2, 3, 0]]),
        (125.0, 32.0, [[3, 0, 1], [2]]),
        (125.0, 66.0, [[0, 1, 3], [2]]),
        (125.0, 102.0, [[0, 1], [3, 2]]),
    ]) func aRowIsDraggedBetweenSections(start: Double, end: Double, expected: [[Int]]) async {
        let list = makeList([2, 2], height: 140)
        list.reordering = CollectionReorderingConfiguration()
        #expect(await drag(list, from: start, to: end) == expected)
    }
}
