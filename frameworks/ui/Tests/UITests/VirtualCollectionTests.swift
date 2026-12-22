import Layers
import UITestSupport
import Testing

@testable import NucleusUI

@MainActor
@Suite(.uiContext) struct CollectionSnapshotTests {
    @Test func duplicateIdentityIsRejected() {
        #expect(
            throws: CollectionSnapshotError.duplicateItemID(
                CollectionItemID("same")
            )
        ) {
            try CollectionSnapshot(items: [
                CollectionItem(id: "same"),
                CollectionItem(id: "same"),
            ])
        }
    }

    @Test func listPreservesSelectionAndFocusThroughMoves() {
        let list = ListView()
        list.frame = Rect(x: 0, y: 0, width: 100, height: 100)
        list.rowHeight = 20
        list.makeRow = { View() }
        list.applySnapshot(try! CollectionSnapshot(ids: ["a", "b", "c"]))
        list.selectItem(id: CollectionItemID("b"))
        let retained = list.rowView(forItemID: "b")

        list.applySnapshot(try! CollectionSnapshot(ids: ["c", "a", "b"]))

        #expect(list.selectedItemIDs == [CollectionItemID("b")])
        #expect(list.focusedItemID == CollectionItemID("b"))
        #expect(list.rowView(forItemID: "b") === retained)
    }

    @Test func listKeyboardNavigationActivatesTheStableItem() {
        let list = ListView()
        list.frame = Rect(x: 0, y: 0, width: 100, height: 40)
        list.rowHeight = 20
        list.applySnapshot(try! CollectionSnapshot(ids: ["a", "b", "c"]))
        var activated: CollectionItemID?
        list.onActivateItem = { item, _ in activated = item.id }

        #expect(
            list.handleEvent(
                Event(
                    type: .keyDown, keyCode: .downArrow)) == .handled)
        #expect(list.focusedItemID == CollectionItemID("b"))
        #expect(
            list.handleEvent(
                Event(
                    type: .keyDown, keyCode: .return)) == .handled)
        #expect(activated == CollectionItemID("b"))
    }

    @Test func multipleSelectionExtendsFromStableAnchor() {
        let list = ListView()
        list.selectionMode = .multiple
        list.frame = Rect(x: 0, y: 0, width: 100, height: 100)
        list.rowHeight = 20
        list.applySnapshot(try! CollectionSnapshot(ids: Array(0..<5)))
        list.selectItem(id: CollectionItemID(1))
        list.selectItem(id: CollectionItemID(3), extendingSelection: true)
        #expect(
            list.selectedItemIDs
                == Set([
                    CollectionItemID(1),
                    CollectionItemID(2),
                    CollectionItemID(3),
                ]))
    }
}

@MainActor
@Suite(.uiContext) struct VirtualGridViewTests {
    private func makeGrid(
        count: Int = 10,
        width: Double = 210,
        height: Double = 100
    ) -> VirtualGridView {
        let grid = VirtualGridView()
        grid.frame = Rect(x: 0, y: 0, width: width, height: height)
        grid.columns = .fixed(count: 2)
        grid.columnGap = 10
        grid.rowGap = 5
        grid.cellSizing = .square
        grid.makeCell = { View() }
        grid.applySnapshot(
            try! CollectionSnapshot(ids: Array(0..<count)))
        grid.layoutIfNeeded()
        return grid
    }

    @Test func gridMotionUsesTheMaterializedRowExtentIncludingGaps() throws {
        let grid = makeGrid(count: 501)
        while grid.prepareAhead() {}
        grid.setContentOffset(Point(x: 0, y: 1_050), animated: true)
        let intent = try #require(grid.presentationIntent)
        #expect(intent.sample(progress: 0.1)?.sample == .covered(Point(x: 0, y: 105)))
        let far = try #require(intent.sample(progress: 1))
        #expect(far.sample == .requiresPreparation(Point(x: 0, y: 1_050)))
        grid.columns = .fixed(count: 3)
        grid.layoutIfNeeded()
        #expect(!grid.applyPresentation(far))
        #expect(grid.contentOffset == .zero)
    }

    @Test func fixedColumnsAndSquareCellsResolveDeterministically() {
        let grid = makeGrid()
        #expect(grid.resolvedColumnCount == 2)
        #expect(grid.resolvedCellSize == Size(width: 100, height: 100))
        #expect(
            grid.frameForItem(at: 3)
                == Rect(
                    x: 110, y: 105, width: 100, height: 100))
    }

    @Test func adaptiveColumnsRespectMinimumWidth() {
        let grid = VirtualGridView()
        grid.frame = Rect(x: 0, y: 0, width: 320, height: 100)
        grid.columnGap = 10
        grid.columns = .adaptive(minimumWidth: 100)
        grid.applySnapshot(try! CollectionSnapshot(ids: Array(0..<20)))
        grid.layoutIfNeeded()
        #expect(grid.resolvedColumnCount == 3)
        #expect(grid.resolvedCellSize.width == 100)
    }

    @Test func onlyTheViewportIsMaterializedAndReused() {
        var built = 0
        let grid = makeGrid(count: 10_000)
        grid.makeCell = {
            built += 1
            return View()
        }
        // Force fresh materialization after installing the counting factory.
        grid.applySnapshot(
            try! CollectionSnapshot(ids: Array(10_000..<20_000)))
        #expect(grid.materializedCellCount < 12)
        grid.contentOffset.y = 5_000
        let initial = built
        grid.contentOffset.y = 10_000
        #expect(built == initial)
    }

    @Test func gapHitTestingDoesNotSelectACell() {
        let grid = makeGrid()
        #expect(grid.itemIndex(at: Point(x: 50, y: 50)) == 0)
        #expect(grid.itemIndex(at: Point(x: 105, y: 50)) == nil)
        #expect(grid.itemIndex(at: Point(x: 50, y: 102)) == nil)
    }

    @Test func movedItemKeepsItsCellAndRevisionChangesReconfigureIt() {
        let grid = makeGrid(count: 4, height: 210)
        var configured: [CollectionItemID] = []
        grid.configureCell = { _, item, _ in configured.append(item.id) }
        grid.reloadVisibleCells()
        let retained = grid.cellView(forItemID: 1)
        configured.removeAll()

        grid.applySnapshot(
            try! CollectionSnapshot(items: [
                CollectionItem(id: 3),
                CollectionItem(id: 1, revision: 1),
                CollectionItem(id: 0),
                CollectionItem(id: 2),
            ]))
        #expect(grid.cellView(forItemID: 1) === retained)
        #expect(configured == [CollectionItemID(1)])
    }

    @Test func keyboardNavigationUsesResolvedColumnsAndScrolls() {
        let grid = makeGrid(count: 20, height: 100)
        grid.setSelectedItemIDs([CollectionItemID(0)])
        #expect(
            grid.handleEvent(
                Event(
                    type: .keyDown, keyCode: .downArrow)) == .handled)
        #expect(grid.focusedItemID == CollectionItemID(2))
        #expect(grid.contentOffset.y > 0)
    }

    @Test func continuousScrollingKeepsPublishedLayersBounded() throws {
        let grid = makeGrid(count: 10_000)
        let publisher = ViewLayerPublisher(
            context: Application.makeInMemoryVisualContext())
        _ = try publisher.publish(roots: [grid])
        var maximumPublished = publisher.publishedVisualLayerCount

        for step in 1...200 {
            grid.contentOffset.y = Double(step * 75)
            _ = try publisher.publish(roots: [grid])
            maximumPublished = max(
                maximumPublished,
                publisher.publishedVisualLayerCount)
        }

        #expect(grid.materializedCellCount < 12)
        // The viewport's cells and those of the two viewports behind it.
        #expect(maximumPublished <= 20)
        #expect(publisher.retainedPaintRegistrationCount <= 1)
    }

    /// Rows that stay in view move with the list. Only rows that come into
    /// view are drawn and registered, and rows just left behind stay ready.
    @Test func scrollingPublishesPaintOnlyForExposedRows() throws {
        let list = ListView()
        list.frame = Rect(x: 0, y: 0, width: 200, height: 100)
        list.rowHeight = 20
        list.makeRow = { NumberedRow() }
        list.configureRow = { row, _, index in (row as? NumberedRow)?.number = index }
        list.applySnapshot(try CollectionSnapshot(ids: Array(0..<1_000)))
        let publisher = ViewLayerPublisher(context: Application.makeInMemoryVisualContext())
        _ = try publisher.publish(roots: [list])

        for (offset, exposed) in [(5.0, 1), (15, 0), (25, 1), (65, 2), (45, 0)] {
            list.contentOffset.y = offset
            _ = try publisher.publish(roots: [list])
            #expect(
                publisher.lastMetrics.registrationsCreated == UInt64(exposed),
                "scrolled to \(offset)")
        }
    }
}

@MainActor
private final class NumberedRow: View {
    var number = 0 {
        didSet { if number != oldValue { setNeedsDisplay() } }
    }

    override func draw(in context: GraphicsContext) {
        context.fillColor = Color(0.2, 0.2, 0.2, 1)
        context.fill(Rect(x: 0, y: 0, width: Double(number + 1), height: 10))
    }
}
