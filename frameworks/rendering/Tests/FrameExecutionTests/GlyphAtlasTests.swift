import NucleusGraphics
import RenderModel
import Testing

@testable import FrameExecution
@testable import FramePlanning

private extension GlyphAtlas {
    func resolve(
        _ label: PaintProduction, by painter: some ContentPainter<Image>, work: inout PaintWork
    ) -> [FrameDraws.Glyph]? {
        let request = FramePaintRequest(
            layerID: label.layerID,
            reference: .init(role: .paint, handle: .init(raw: label.revision)),
            extent: label.extent, glyphLayout: label.content.glyphLayout)
        guard let key = Run(request, scale: label.scale) else { return nil }
        if let hit = cached(key, work: &work) { return hit.glyphs }
        guard painter.range(of: label.content) == .standard else { return nil }
        return place(key, of: label, by: painter, work: &work)?.glyphs
    }
}

@Suite struct GlyphAtlasTests {
    private final class Run: AtlasRun {
        let count = 2
        var phase: Float = 0
        var face: UInt32 = 1
        var advance: Int32 = 5
        var measurements = 0

        func inkRows(_ index: Int) -> [UInt8]? {
            measurements += 1
            return [1, 3, 1, 3, 1, 3, 1, 3]
        }

        func glyph(_ index: Int) -> AtlasGlyph {
            AtlasGlyph(
                face: face, options: 0, glyph: 7, size: 14,
                phaseX: phase, phaseY: 0,
                area: RegionRect(x: Int32(index) * advance, y: 0, width: 4, height: 4))
        }
    }

    private final class Painter: ContentPainter {
        let run = Run()
        var reads = 0
        var rangeChecks = 0
        var writes: [RegionRect] = []

        func dependencies(on pictures: [UInt64], headroom: Float) -> PaintImageDependencies {
            .init()
        }

        func range(of content: PaintContentStore.Content) -> ContentRange {
            rangeChecks += 1
            return content.needsExtendedRange ? .extended : .standard
        }

        func glyphs(of production: PaintProduction) -> (any AtlasRun)? {
            reads += 1
            return run
        }

        func image(
            of production: PaintProduction, as drawing: PaintedImages<Int>.Drawing
        ) -> MadeImage<Int> {
            guard let place = drawing.place, drawing.glyph != nil else { return .unsupported }
            writes.append(place.area)
            return .made(place.page ?? writes.count)
        }
    }

    private func label(_ id: UInt64, red: Float = 1, scale: Double = 1) -> PaintProduction {
        var command = PaintCommand(kind: .textLayout, w: 16, h: 8, textLayoutHandle: id)
        command.color = Color(r: red, g: 1, b: 1, a: 1, in: .extendedSRGB)
        command.overridesForeground = true
        return PaintProduction(
            layerID: id, revision: id,
            content: .init(commands: [command], width: 16, height: 8), scale: scale,
            extent: .init(width: UInt32(16 * scale), height: UInt32(8 * scale)), localDamage: nil)
    }

    @Test func placementAndInkHaveSeparateIdentities() throws {
        let storage = ImageStorage(limits: .init(budget: 4096, ceiling: 4096))
        let painter = Painter()
        let atlas = GlyphAtlas<Int>(storage: storage, side: 32)
        var work = PaintWork()
        let first = try #require(atlas.resolve(label(1), by: painter, work: &work))
        #expect(first.count == 2 && first[0].dx == first[1].dx + 5)
        #expect(atlas.resolve(label(1), by: painter, work: &work) == first)
        #expect(painter.reads == 1)
        #expect(atlas.resolve(label(2), by: painter, work: &work) == first)
        #expect(painter.reads == 2 && painter.writes.count == 1)
        _ = atlas.resolve(label(3, red: 0.5), by: painter, work: &work)
        _ = atlas.resolve(label(4, scale: 2), by: painter, work: &work)
        painter.run.phase = 0.25
        _ = atlas.resolve(label(5), by: painter, work: &work)
        painter.run.face = 2
        _ = atlas.resolve(label(6), by: painter, work: &work)
        #expect(Set(painter.writes).count == 5)
        #expect(work.glyphMisses == 5 && work.glyphs == 14)
    }

    @Test func changingScaleSeparatesInkEvenWhenPixelExtentsMatch() throws {
        let storage = ImageStorage(limits: .init(budget: 4096, ceiling: 4096))
        let painter = Painter()
        let atlas = GlyphAtlas<Int>(storage: storage, side: 32)
        var work = PaintWork()
        let first = try #require(atlas.resolve(label(1, scale: 1.5), by: painter, work: &work))
        for scale in [1.51, 3.0, 1.25] {
            let next = try #require(atlas.resolve(label(1, scale: scale), by: painter, work: &work))
            #expect(next != first)
        }
        #expect(atlas.resolve(label(1, scale: 1.5), by: painter, work: &work) == first)
        #expect(painter.reads == 4 && work.glyphMisses == 4)
        let request = FramePaintRequest(
            layerID: 1, reference: .init(role: .paint, handle: .init(raw: 1)),
            extent: .init(width: 24, height: 12), glyphLayout: 1)
        for scale in [0.0, -1.0, .infinity, .nan] {
            #expect(GlyphAtlas<Int>.Run(request, scale: scale) == nil)
        }
    }

    @Test func sharedGlyphsRequireNativeRoundingAtEveryUse() throws {
        let paints: FramePaints = [
            .init(raw: 1): .init(commands: label(1).content.commands, width: 7.75, height: 4.25)
        ]
        func request(_ widths: [Float]) throws -> FramePaintRequest {
            var plan = FramePlan(FrameInfo(width: 100, height: 100, scale: 2))
            for (index, width) in widths.enumerated() {
                plan.appendTextureQuad(
                    TextureQuad(
                        role: .paint, texture: .init(raw: 1),
                        dst: PlanRect(x: Float(index * 20), y: 0, w: width, h: index == 0 ? 9 : 8),
                        src: nil, alpha: 1))
            }
            let composition = FrameComposition(
                plan, output: RegionRect(x: 0, y: 0, width: 100, height: 100),
                repair: nil, paints: paints)
            try #require(composition.paintings.count == 1)
            return composition.paintings[0]
        }
        for widths: [Float] in [[15, 16], [16, 15], [15, 16, 15]] {
            let shared = try request(widths)
            #expect(shared.glyphLayout == 1)
            #expect(shared.extent == PixelSize(width: 16, height: 9))
        }
        #expect(try request([14, 15, 16]).glyphLayout == nil)
        #expect(try request([15, 16, 17]).glyphLayout == nil)
        #expect(try request([15.5, 16]).glyphLayout == nil)
        #expect(try request([16, 15.5]).glyphLayout == nil)
    }

    @Test func cachedPlacementRequiresEveryUseToMatch() throws {
        let storage = ImageStorage(limits: .init(budget: 8 << 20, ceiling: 8 << 20))
        let painter = Painter()
        let images = PaintedImages<Int>(storage: storage)
        let paints: FramePaints = [.init(raw: 1): label(1).content]
        let target = RenderTarget(
            outputId: 1, logicalRect: .init(x: 0, y: 0, width: 100, height: 100),
            pixelSize: .init(width: 100, height: 100), scale: 1, fractionalScale: 1,
            overlayUsableArea: UsableArea())
        func draw(_ width: Float, alpha: Float = 1) throws -> [FrameDraws.Glyph]? {
            var plan = FramePlan(FrameInfo(width: 100, height: 100))
            for (x, w, opacity) in [(Float(0), Float(16), Float(1)), (30, width, alpha)] {
                plan.appendTextureQuad(
                    TextureQuad(
                        role: .paint, texture: .init(raw: 1),
                        dst: PlanRect(x: x, y: 0, w: w, h: 8), src: nil, alpha: opacity))
            }
            let composition = FrameComposition(
                plan, output: RegionRect(x: 0, y: 0, width: 100, height: 100),
                repair: nil, paints: paints)
            try #require(composition.paintings.count == 1)
            var shown: [FrameComposition.Content: PaintedImages<Int>.Shown] = [:]
            _ = images.resolve(
                composition, paints: paints, target: target, by: painter, into: &shown)
            return shown[composition.paintings[0].content]?.glyphRun?.glyphs
        }

        let first = try #require(try draw(16))
        #expect(painter.rangeChecks == 1)
        #expect(try draw(16, alpha: 0.5) == nil)
        #expect(try draw(13) == nil)
        #expect(painter.rangeChecks == 3)
        #expect(try draw(16) == first)
        #expect(painter.reads == 1 && painter.rangeChecks == 3)
        var work = PaintWork()
        let atlas = images.atlas
        let original = label(1)
        let stretched = PaintProduction(
            layerID: 1, revision: 1, content: original.content, scale: 1,
            extent: .init(width: 32, height: 8), localDamage: nil)
        #expect(atlas.resolve(stretched, by: painter, work: &work) == nil)
        #expect(atlas.resolve(label(2, red: 2), by: painter, work: &work) == nil)
        #expect(painter.reads == 1)
    }

    @Test func onlyOverlappingInkSharesOneSlot() {
        let storage = ImageStorage(limits: .init(budget: 4096, ceiling: 4096))
        let painter = Painter()
        let atlas = GlyphAtlas<Int>(storage: storage, side: 32)
        var work = PaintWork()
        painter.run.advance = 1
        #expect(atlas.resolve(label(1), by: painter, work: &work)?.count == 1)
        #expect(painter.writes.first?.width == 5)
        painter.run.advance = 2
        #expect(atlas.resolve(label(2), by: painter, work: &work)?.count == 2)
        painter.run.advance = 1
        #expect(atlas.resolve(label(3), by: painter, work: &work)?.count == 1)
        #expect(painter.run.measurements == 1 && painter.writes.count == 2)
    }

    @Test func pagesSurviveReadersButNeverARejectedWrite() throws {
        let storage = ImageStorage(limits: .init(budget: 256, ceiling: 256))
        let painter = Painter()
        let atlas = GlyphAtlas<Int>(storage: storage, side: 4)
        var work = PaintWork()
        #expect(atlas.resolve(label(1), by: painter, work: &work) != nil)
        atlas.settle(submitted: false)
        storage.settle(submitted: nil)
        #expect(atlas.page(0) == nil && storage.takenBytes == 0)
        #expect(atlas.resolve(label(1), by: painter, work: &work) != nil)
        #expect(work.glyphMisses == 2)
        let first = try #require(atlas.page(0))
        atlas.settle(submitted: true)
        storage.settle(submitted: 1)
        #expect(atlas.resolve(label(1), by: painter, work: &work) != nil)
        #expect(atlas.resolve(label(2, red: 0), by: painter, work: &work) != nil)
        let second = try #require(atlas.page(1))
        #expect(atlas.page(0) == first && first != second)
        atlas.settle(submitted: true)
        storage.settle(submitted: 2)
        #expect(storage.retiringBytes == 0)
        #expect(atlas.resolve(label(2, red: 0), by: painter, work: &work) != nil)
        #expect(work.glyphMisses == 3 && storage.takenBytes == 128)
        #expect(atlas.resolve(label(3, red: 0.25), by: painter, work: &work) != nil)
        #expect(atlas.resolve(label(4, red: 0.5), by: painter, work: &work) == nil)
        #expect(atlas.page(0) == first)
        atlas.settle(submitted: true)
        storage.settle(submitted: 3)
        #expect(atlas.page(0) == nil && atlas.page(1) == second)
        #expect(storage.retiringBytes == 64)
        storage.finished(through: 2)
        #expect(storage.takenBytes == 128)
        #expect(atlas.resolve(label(4, red: 0.5), by: painter, work: &work) != nil)
        #expect(atlas.page(0) != first)
        atlas.settle(submitted: false)
        storage.settle(submitted: nil)
        #expect(atlas.page(0) == nil && atlas.page(1) == second)
        storage.finished(through: 3)
        storage.relieve()
        #expect(atlas.page(1) == nil && atlas.page(2) == nil && storage.takenBytes == 0)
    }
}
