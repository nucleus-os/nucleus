import RenderModel
import Testing

@testable import FramePlanning

@Suite struct FrameDamageTests {
    private static func appearance(
        _ rect: RegionRect, drawing: UInt64 = 1, composition: UInt64 = 1, order: Int = 0,
        content: DrawnAppearance.ContentChange = .none
    ) -> DrawnAppearance {
        DrawnAppearance(
            coverage: rect, drawing: drawing, composition: composition, order: order,
            content: content)
    }

    private static func damage(
        _ drawn: [DrawnAppearance], since previous: [DrawnAppearance]?,
        cursor: [FrameCopyRegion] = [], backdrops: [PlacedBackdrop] = []
    ) -> FrameDamage {
        func keyed(_ list: [DrawnAppearance]) -> [LayerAppearance: DrawnAppearance] {
            Dictionary(
                uniqueKeysWithValues: list.enumerated().map {
                    (LayerAppearance(layer: UInt64($0.offset)), $0.element)
                })
        }
        return FrameDamage.plan(
            drawn: keyed(drawn), previous: previous.map(keyed), backdrops: backdrops,
            forceFull: false, width: 1920, height: 1080, cursorDamage: cursor)
    }

    private static let window = RegionRect(x: 40, y: 30, width: 320, height: 180)

    @Test func aTargetWithoutHistoryIsDrawnWhole() {
        #expect(Self.damage([Self.appearance(Self.window)], since: nil).full)
    }

    @Test func anUnchangedAppearanceIsLeftAlone() {
        // The content change belonged to the frame before.
        let damage = Self.damage(
            [Self.appearance(Self.window)], since: [Self.appearance(Self.window, content: .all)])
        #expect(damage.repair.isEmpty && damage.presented.isEmpty && !damage.full)
    }

    @Test func aMoveRepairsWhereItWasAndWhereItIs() {
        let old = RegionRect(x: 0, y: 0, width: 10, height: 10)
        let new = RegionRect(x: 1900, y: 1060, width: 10, height: 10)
        let damage = Self.damage(
            [Self.appearance(new, drawing: 2, composition: 2)], since: [Self.appearance(old)])
        // Opposite corners repair two corners, not everything between them.
        #expect(damage.repair == Region(rectangles: [old, new]))
        #expect(!damage.full)
    }

    @Test func aStableSurfaceWithNewContentRepairsItsCoverage() {
        let damage = Self.damage(
            [Self.appearance(Self.window, content: .all)], since: [Self.appearance(Self.window)])
        #expect(damage.repair == Region(Self.window))
    }

    @Test func aLocalContentChangeRepairsOnlyItsArea() {
        let area = RegionRect(x: 80, y: 60, width: 24, height: 18)
        #expect(
            Self.damage(
                [Self.appearance(Self.window, drawing: 2, content: .within([area]))],
                since: [Self.appearance(Self.window)]
            ).repair == Region(area))
        // Not when the layer is also drawn differently.
        #expect(
            Self.damage(
                [
                    Self.appearance(
                        Self.window, drawing: 2, composition: 2, content: .within([area]))
                ],
                since: [Self.appearance(Self.window)]
            ).repair == Region(Self.window))
    }

    /// Only the one that moved over the others is drawn again.
    @Test func aReorderRepairsWhatMoved() {
        let rects = (0..<4).map { RegionRect(x: Int32($0) * 5, y: 0, width: 20, height: 20) }
        let before = rects.enumerated().map { Self.appearance($0.element, order: $0.offset) }
        var after = before
        for (index, order) in [3, 0, 1, 2].enumerated() { after[index].order = order }
        #expect(Self.damage(after, since: before).repair == Region(rects[0]))
    }

    @Test func removedLayersKeepTheirSideOfTheSurvivingFilter() {
        let lower = RegionRect(x: 10, y: 10, width: 1, height: 1)
        let upper = RegionRect(x: 30, y: 10, width: 1, height: 1)
        let write = RegionRect(x: 50, y: 10, width: 10, height: 10)
        let survivor = Self.appearance(write, order: 2048)
        var previous = [survivor]
        for order in 0..<4097 where order != survivor.order {
            previous.append(Self.appearance(order < survivor.order ? lower : upper, order: order))
        }
        let exposed = Region(rectangles: [lower, upper])
        for source in [lower, upper] {
            let filter = PlacedBackdrop(
                id: BackdropID(layer: LayerAppearance(layer: 0)), order: 0,
                filter: .clear(reads: source), writes: write)
            let damage = Self.damage(
                [Self.appearance(write)], since: previous, backdrops: [filter])
            #expect(damage.presented == (source == lower ? exposed.union(Region(write)) : exposed))
        }
    }

    /// The cursor is over the composition, which it leaves alone: drawing the
    /// blur again there would read pixels that already hold the finished frame.
    @Test func aCursorOverABackdropRepairsNothingUnderIt() {
        let cursor = FrameCopyRegion(x: 50, y: 50, width: 24, height: 24)
        let region = RegionRect(x: 40, y: 40, width: 200, height: 200)
        let blur = PlacedBackdrop(
            id: BackdropID(layer: LayerAppearance(layer: 9)), order: 0,
            filter: .clear(reads: region), writes: region)
        let damage = Self.damage([], since: [], cursor: [cursor], backdrops: [blur])
        #expect(damage.repair.isEmpty)
        #expect(damage.presented == Region(RegionRect(x: 50, y: 50, width: 24, height: 24)))
    }

    @Test func aHaloEditPresentsTheEditAndBothFilterOutputs() {
        let edit = RegionRect(x: 9, y: 14, width: 1, height: 1)
        func clear(_ layer: UInt64, reads: RegionRect, writes: RegionRect) -> PlacedBackdrop {
            PlacedBackdrop(
                id: BackdropID(layer: LayerAppearance(layer: layer)), order: Int(layer),
                filter: .clear(reads: reads), writes: writes)
        }
        let first = clear(
            1, reads: RegionRect(x: 7, y: 7, width: 16, height: 16),
            writes: RegionRect(x: 10, y: 10, width: 10, height: 10))
        let second = clear(
            2, reads: RegionRect(x: 19, y: 10, width: 10, height: 10),
            writes: RegionRect(x: 19, y: 10, width: 10, height: 10))
        // The same edit above them both changes neither.
        let above = Self.damage(
            [Self.appearance(edit, order: 3)], since: [], backdrops: [first, second])
        #expect(above.repair == Region(edit) && above.presented == Region(edit))
        let damage = Self.damage([Self.appearance(edit)], since: [], backdrops: [first, second])
        #expect(damage.repair.contains(RegionRect(x: 7, y: 7, width: 16, height: 16)))
        #expect(
            damage.presented
                == Region(rectangles: [edit, RegionRect(x: 10, y: 10, width: 19, height: 10)]))
    }

    @Test func scatteredChangesStayBoundedAndCovered() {
        let rects = (0..<200).map {
            RegionRect(x: Int32($0 * 37 % 1900), y: Int32($0 * 53 % 1060), width: 9, height: 9)
        }
        let damage = Self.damage(rects.map { Self.appearance($0) }, since: [])
        #expect(damage.repair.rectangleCount <= FrameDamage.maximumRectangles)
        #expect(rects.allSatisfy(damage.repair.contains))
        for (index, rect) in damage.repair.rectangles.enumerated() {
            for other in damage.repair.rectangles.dropFirst(index + 1) {
                #expect(rect.intersection(other) == nil, "a pixel would be drawn twice")
            }
        }
    }
}
