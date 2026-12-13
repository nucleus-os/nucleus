import Testing

@testable import NucleusRenderer

@Suite struct FrameDamageTests {
    @Test func movingOnlyTheFirstViewOfOneLayerRepairsBothBounds() {
        func frame(firstX: Int32) -> FramePlan {
            let plan = FramePlan()
            for x: Int32 in [firstX, 80] {
                plan.recordLayerSnapshot(
                    7,
                    LayerFrameSnapshot(
                        rect: PhysicalRect(x: x, y: 0, width: 10, height: 10),
                        visualSignature: 3, structural: false))
            }
            return plan
        }
        let damage = FrameDriver.planFrameDamage(
            plan: frame(firstX: 20), previous: frame(firstX: 0).layerSnapshots,
            forceFull: false, width: 100, height: 100)
        #expect(damage.bounds == PhysicalRect(x: 0, y: 0, width: 30, height: 10))
    }

    @Test func stableTextureHandleWithNewContentDamagesItsVisibleFootprint() {
        let rect = PhysicalRect(x: 40, y: 30, width: 320, height: 180)
        let previous = [
            LayerAppearance(layer: 7): LayerFrameSnapshot(
                rect: rect, visualSignature: 99,
                structural: false, contentDamaged: false)
        ]
        let plan = FramePlan()
        plan.reset(FrameInfo())
        plan.recordLayerSnapshot(
            7,
            LayerFrameSnapshot(
                rect: rect, visualSignature: 99,
                structural: false, contentDamaged: true))

        let damage = FrameDriver.planFrameDamage(
            plan: plan, previous: previous,
            forceFull: false, width: 1920, height: 1080)

        #expect(damage.rects == [rect])
        #expect(damage.bounds == rect)
        #expect(!damage.full)
    }

    @Test func clearedContentDamageDoesNotRedamageAnUnchangedLayer() {
        let rect = PhysicalRect(x: 40, y: 30, width: 320, height: 180)
        let previous = [
            LayerAppearance(layer: 7): LayerFrameSnapshot(
                rect: rect, visualSignature: 99,
                structural: false, contentDamaged: true)
        ]
        let plan = FramePlan()
        plan.reset(FrameInfo())
        plan.recordLayerSnapshot(
            7,
            LayerFrameSnapshot(
                rect: rect, visualSignature: 99,
                structural: false, contentDamaged: false))

        let damage = FrameDriver.planFrameDamage(
            plan: plan, previous: previous,
            forceFull: false, width: 1920, height: 1080)

        #expect(damage.rects.isEmpty)
        #expect(damage.bounds == nil)
        #expect(!damage.full)
    }

    /// A frame that changed the tree's structure redraws everything once; the
    /// frame after it, with nothing new, damages nothing.
    @Test func aStructuralChangeDamagesOnlyTheFrameThatMadeIt() {
        let background = PhysicalRect(x: 0, y: 0, width: 1920, height: 1080)
        let window = PhysicalRect(x: 40, y: 30, width: 320, height: 180)
        func plan(structural: Bool) -> FramePlan {
            let plan = FramePlan()
            plan.reset(FrameInfo())
            plan.recordLayerSnapshot(
                1, LayerFrameSnapshot(rect: background, visualSignature: 1, structural: structural))
            plan.recordLayerSnapshot(
                7, LayerFrameSnapshot(rect: window, visualSignature: 99, structural: structural))
            return plan
        }
        let structuralFrame = plan(structural: true)
        let previous = [
            LayerAppearance(layer: 1): LayerFrameSnapshot(
                rect: background, visualSignature: 1, structural: false)
        ]
        #expect(
            FrameDriver.planFrameDamage(
                plan: structuralFrame, previous: previous,
                forceFull: false, width: 1920, height: 1080
            ).full)

        let after = FrameDriver.planFrameDamage(
            plan: plan(structural: false), previous: structuralFrame.layerSnapshots,
            forceFull: false, width: 1920, height: 1080)
        #expect(after.rects.isEmpty)
        #expect(after.bounds == nil)
        #expect(!after.full)
    }

    @Test func localizedPaintChangeDamagesOnlyItsProjectedRegion() {
        let footprint = PhysicalRect(
            x: 40,
            y: 30,
            width: 320,
            height: 180)
        let local = PhysicalRect(
            x: 80,
            y: 60,
            width: 24,
            height: 18)
        let previous = [
            LayerAppearance(layer: 7): LayerFrameSnapshot(
                rect: footprint,
                visualSignature: 100,
                compositeSignature: 55,
                structural: false)
        ]
        let plan = FramePlan()
        plan.recordLayerSnapshot(
            7,
            LayerFrameSnapshot(
                rect: footprint,
                visualSignature: 101,
                compositeSignature: 55,
                structural: false,
                contentDamaged: true,
                localizedContentDamage: local))

        let damage = FrameDriver.planFrameDamage(
            plan: plan,
            previous: previous,
            forceFull: false,
            width: 1920,
            height: 1080)

        #expect(damage.rects == [local])
        #expect(damage.bounds == local)
        #expect(!damage.full)
    }

    @Test func simultaneousCompositeChangePromotesLocalPaintDamageToFullBounds() {
        let footprint = PhysicalRect(
            x: 40,
            y: 30,
            width: 320,
            height: 180)
        let previous = [
            LayerAppearance(layer: 7): LayerFrameSnapshot(
                rect: footprint,
                visualSignature: 100,
                compositeSignature: 55,
                structural: false)
        ]
        let plan = FramePlan()
        plan.recordLayerSnapshot(
            7,
            LayerFrameSnapshot(
                rect: footprint,
                visualSignature: 101,
                compositeSignature: 56,
                structural: false,
                contentDamaged: true,
                localizedContentDamage: PhysicalRect(
                    x: 80,
                    y: 60,
                    width: 24,
                    height: 18)))

        let damage = FrameDriver.planFrameDamage(
            plan: plan,
            previous: previous,
            forceFull: false,
            width: 1920,
            height: 1080)

        #expect(damage.rects == [footprint])
        #expect(damage.bounds == footprint)
    }
}
