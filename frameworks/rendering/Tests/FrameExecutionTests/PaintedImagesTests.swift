import NucleusGraphics
import RenderModel
import Testing

@testable import FrameExecution
@testable import FramePlanning

/// Which images paintings and shadows are drawn into, what of an older one
/// still holds, and when each goes. The images here hold, for each pixel, the
/// revision that drew it.
@Suite struct PaintedImagesTests {
    private struct Pixels: Equatable {
        let width: Int32
        var revisions: [UInt64]

        init(width: Int32, height: Int32, revision: UInt64) {
            self.width = width
            revisions = Array(repeating: revision, count: Int(width) * Int(height))
        }

        mutating func fill(_ rect: PlanRect, with revision: UInt64) {
            for y in Int(rect.y)..<Int(rect.y + rect.h) {
                for x in Int(rect.x)..<Int(rect.x + rect.w) {
                    revisions[y * Int(width) + x] = revision
                }
            }
        }
    }

    private typealias Images = PaintedImages<Pixels>

    /// Images of `budget` bytes, and the serials they are submitted under.
    private final class Bench {
        let storage: ImageStorage
        let images: Images
        private(set) var serial: UInt64 = 0

        init(budget: UInt64 = 1 << 30) {
            storage = ImageStorage(limits: .init(budget: budget, ceiling: budget))
            images = Images(storage: storage)
        }

        /// The recording made so far is submitted, or discarded.
        func settle(submitted: Bool = true) {
            images.settle(submitted: submitted)
            if submitted { serial += 1 }
            storage.settle(submitted: submitted ? serial : nil)
        }

        func finish() { storage.finished(through: serial) }

        func paint(
            _ production: PaintProduction, output: UInt64 = 1, shown: PlanRect? = nil,
            pictures: PaintImageDependencies = .init()
        ) -> [Pixels]? {
            let outcome = images.paint(
                production, pictures: pictures, range: .standard, shown: shown, outputID: output
            ) { drawing in
                let revision = drawing.key.revision
                guard var pixels = drawing.previous?.image, let damage = drawing.previous?.damage
                else {
                    return .made(
                        Pixels(
                            width: drawing.key.held.width, height: drawing.key.held.height,
                            revision: revision))
                }
                pixels.fill(damage, with: revision)
                return .made(pixels)
            }
            guard case .drawn(let parts) = outcome else { return nil }
            return parts.map(\.image)
        }
    }

    private static func production(
        _ revision: UInt64, layer: UInt64 = 1, side: Float = 8, scale: Double = 1,
        changed rect: RenderRect? = nil, since paintings: [UInt64] = []
    ) -> PaintProduction {
        PaintProduction(
            layerID: layer, revision: revision,
            content: .init(commands: [], payload: [], width: side, height: side), scale: scale,
            localDamage: rect.map {
                PaintDamage(rect: $0, paintings: paintings.map { PaintContentHandle(raw: $0) })
            })
    }

    private static func shadow(_ sigma: Float) -> ShadowKey {
        ShadowKey(
            ShadowMaterial(
                layerId: 1, rasterWidth: 8, rasterHeight: 8,
                shapeRect: PlanRect(x: 2, y: 2, w: 4, h: 4), cornerRadii: (1, 1, 1, 1),
                blurSigma: sigma, color: (0, 0, 0, 1)))
    }

    @Test func aPaintingIsDrawnOnceAndItsChangeAloneAfterThat() throws {
        let bench = Bench()
        let first = try #require(bench.paint(Self.production(1)))
        #expect(first == [Pixels(width: 8, height: 8, revision: 1)])
        bench.settle()
        #expect(bench.paint(Self.production(1)) == first)
        #expect(bench.images.takeWork() == PaintWork(whole: 1))

        let corner = RenderRect(x: 0, y: 0, w: 2, h: 3)
        let changed = try #require(
            bench.paint(Self.production(2, changed: corner, since: [1])))
        var expected = first[0]
        expected.fill(PlanRect(x: 0, y: 0, w: 3, h: 4), with: 2)
        #expect(changed == [expected])
        #expect(bench.images.takeWork() == PaintWork(partial: 1))
        #expect(bench.images.count == 1)

        // Its damage is since a painting that was never drawn.
        let skipped = try #require(bench.paint(Self.production(4, changed: corner, since: [3])))
        #expect(skipped == [Pixels(width: 8, height: 8, revision: 4)])
        #expect(bench.images.takeWork() == PaintWork(whole: 1))
    }

    /// What changed since a painting says nothing of the pixels of an image
    /// that another painting, picture or scale drew.
    @Test func onlyThePaintingItsDamageNamesKeepsPixels() {
        let held = PaintKey(
            layerID: 7, revision: 3,
            pictures: PaintImageDependencies(versions: [
                ImageDependencyVersion(handle: 1, version: 2, phase: .ready(generation: 1))
            ]), width: 10, height: 10, scale: 1.25)
        func since(_ paintings: UInt64...) -> PaintDamage {
            PaintDamage(
                rect: RenderRect(x: 0, y: 0, w: 1, h: 1),
                paintings: paintings.map { PaintContentHandle(raw: $0) })
        }
        var next = held
        next.revision = 5
        #expect(next.canPreservePixels(from: held, damage: since(3, 4)))
        // A covered layer is not painted, so the image can be older than what
        // its display showed last.
        #expect(!next.canPreservePixels(from: held, damage: since(4)))

        var decoded = next
        decoded.pictures.versions[0] = ImageDependencyVersion(
            handle: 1, version: 4, phase: .ready(generation: 2))
        #expect(!decoded.canPreservePixels(from: held, damage: since(3)))
        var brighter = next
        brighter.pictures.headroom = 2
        #expect(!brighter.canPreservePixels(from: held, damage: since(3)))
        var rescaled = next
        rescaled.scale = 1.3
        #expect(!rescaled.canPreservePixels(from: held, damage: since(3)))
        rescaled.revision = held.revision
        #expect(rescaled != held)
    }

    /// Antialiasing colors the pixel beyond an edge, also where the edge lies
    /// between two pixels.
    @Test func damageCoversEachPixelItTouchesAndTheNext() {
        let painting = Self.production(1, scale: 2)
        #expect(
            painting.pixels(damagedBy: RenderRect(x: 1.25, y: -2, w: 3.5, h: 4.5))
                == PlanRect(x: 1, y: 0, w: 10, h: 6))
        #expect(
            painting.pixels(damagedBy: RenderRect(x: 2, y: 3, w: 1, h: 1))
                == PlanRect(x: 3, y: 5, w: 4, h: 4))
        #expect(painting.pixels(damagedBy: RenderRect(x: 0, y: 0, w: 8, h: 8)) == nil)
        #expect(painting.pixels(damagedBy: RenderRect(x: 9, y: 0, w: 1, h: 1)) == nil)
    }

    @Test func eachOutputKeepsTheScaleItDraws() throws {
        let bench = Bench()
        _ = bench.paint(Self.production(1), output: 1)
        _ = bench.paint(Self.production(1, scale: 2), output: 2)
        #expect(bench.images.count == 2)
        // The first output moves to the other's scale.
        _ = bench.paint(Self.production(1, scale: 2), output: 1)
        #expect(bench.images.count == 1)
        bench.images.dropOutput(1)
        #expect(bench.images.count == 1)
        bench.images.drawsInPlace(layerID: 1, outputID: 2)
        #expect(bench.images.count == 0)
        bench.settle()
        bench.finish()
        #expect(bench.storage.takenBytes == 0)
    }

    @Test func aShadowIsSharedUntilNothingCastsIt() throws {
        let bench = Bench()
        var drawn = 0
        func cast(_ sigma: Float, layer: UInt64, output: UInt64 = 1) {
            let outcome = bench.images.shadow(
                Self.shadow(sigma), layerID: layer, outputID: output
            ) {
                drawn += 1
                return .made(Pixels(width: 8, height: 8, revision: 1))
            }
            guard case .drawn = outcome else {
                Issue.record("no shadow")
                return
            }
        }
        cast(4, layer: 1)
        cast(4, layer: 2)
        cast(4, layer: 1, output: 2)
        #expect(drawn == 1 && bench.images.count == 1)
        cast(5, layer: 1)
        #expect(drawn == 2 && bench.images.count == 2)
        bench.images.dropOutput(2)
        bench.images.release(layer: 2)
        #expect(bench.images.count == 1)
        // A layer can lose its shadow and keep its painting.
        _ = bench.paint(Self.production(1, layer: 1))
        bench.images.releaseShadows(ofLayer: 1)
        #expect(bench.images.count == 1)
        bench.images.release(layer: 1)
        #expect(bench.images.count == 0)
    }

    /// An image whose recording is discarded was never drawn, and what it
    /// replaced is gone: its content is drawn whole again.
    @Test func aDiscardedRecordingsImagesLeave() throws {
        let bench = Bench()
        _ = bench.paint(Self.production(1, layer: 1))
        bench.settle()
        _ = bench.paint(Self.production(1, layer: 2))
        _ = bench.images.shadow(Self.shadow(4), layerID: 2, outputID: 1) {
            .made(Pixels(width: 8, height: 8, revision: 1))
        }
        #expect(bench.images.count == 3)
        bench.settle(submitted: false)
        #expect(bench.images.count == 1)
        _ = bench.images.takeWork()
        _ = bench.paint(Self.production(1, layer: 1))
        #expect(bench.images.takeWork() == PaintWork())
        _ = bench.paint(Self.production(1, layer: 2))
        #expect(bench.images.takeWork() == PaintWork(whole: 1))
    }

    @Test func aRefusedImageIsAskedForAgain() throws {
        let bench = Bench(budget: 8 * 8 * 4)
        _ = try #require(bench.paint(Self.production(1, layer: 1)))
        bench.settle()
        #expect(bench.paint(Self.production(1, layer: 2)) == nil)
        bench.finish()
        #expect(bench.paint(Self.production(1, layer: 2)) != nil)
        #expect(bench.images.count == 1)
    }

    /// Memory comes back, so a device without any is asked again, and until
    /// it has some the frame is refused rather than drawn without the
    /// painting. A painting no device can make is left out of its frame, and
    /// nobody asks for it twice.
    @Test func onlyWhatCannotBeMadeIsLeftOut() throws {
        let bench = Bench()
        var asked = 0
        func paint(
            _ layer: UInt64, _ made: MadeImage<Pixels>
        ) -> PaintedImages<Pixels>.Outcome<[Images.Part]> {
            bench.images.paint(
                Self.production(1, layer: layer), range: .standard, outputID: 1
            ) { _ in
                asked += 1
                return made
            }
        }
        for attempt in 1...3 {
            guard case .refused = paint(1, .unavailable) else {
                Issue.record("a frame goes on without the painting")
                return
            }
            #expect(asked == attempt)
            #expect(bench.storage.takenBytes == 0)
            bench.settle(submitted: false)
        }
        guard case .drawn(let parts) = paint(1, .made(Pixels(width: 8, height: 8, revision: 1)))
        else {
            Issue.record("the painting stays missing")
            return
        }
        #expect(parts.count == 1)
        bench.settle()

        asked = 0
        for _ in 0..<3 {
            guard case .drawn(let parts) = paint(2, .unsupported) else {
                Issue.record("a painting nobody can make keeps its frame from being drawn")
                return
            }
            #expect(parts.isEmpty)
            bench.settle()
        }
        #expect(asked == 1)

        // A shadow is no different, nor is a painting larger than all that
        // images may take.
        guard
            case .refused = bench.images.shadow(
                Self.shadow(4), layerID: 1, outputID: 1, draw: { .unavailable }),
            case .failed = bench.images.shadow(
                Self.shadow(4), layerID: 1, outputID: 1, draw: { .unsupported })
        else {
            Issue.record("a shadow comes to something else")
            return
        }
        let small = Bench(budget: 8 * 8 * 4 - 1)
        #expect(small.paint(Self.production(1)) == [])
        #expect(!small.storage.isShort)
    }

    /// Drawing a change alone takes the image before it as well as the new one.
    /// Where the two never fit together, the change is drawn whole in the
    /// room of the older, though every layer of the frame changed at once.
    @Test(arguments: [1, 2, 3] as [UInt64])
    func aChangeIsDrawnWhereOnlyItsPaintingsFit(layers: UInt64) throws {
        let bench = Bench(budget: layers * 8 * 8 * 4)
        for layer in 1...layers {
            _ = try #require(bench.paint(Self.production(1, layer: layer)))
        }
        bench.settle()
        bench.finish()
        let corner = RenderRect(x: 0, y: 0, w: 2, h: 3)
        for revision in UInt64(2)...4 {
            var isDrawn = false
            // The first attempt may find that both do not fit.
            for _ in 0..<2 where !isDrawn {
                isDrawn = (1...layers).allSatisfy { layer in
                    bench.paint(
                        Self.production(
                            revision, layer: layer, changed: corner, since: [revision - 1])) != nil
                }
                bench.settle(submitted: isDrawn)
                bench.finish()
            }
            #expect(isDrawn, "revision \(revision) is never drawn")
        }
    }

    /// The tiles a change leaves alone pass to the new painting. They give way
    /// under its name, not the one they were drawn under.
    @Test func aTilePassedOnGivesWayAsTheNewPaintings() throws {
        let side: Float = 2100
        let bench = Bench()
        let all = PlanRect(x: 0, y: 0, w: 1, h: 1)
        let count = try #require(bench.paint(Self.production(1, side: side), shown: all)).count
        bench.settle()
        _ = bench.images.takeWork()
        let change = Self.production(
            2, side: side, changed: RenderRect(x: 10, y: 10, w: 4, h: 4), since: [1])
        let tiles = try #require(bench.paint(change, shown: all))
        #expect(tiles.count == count && count > 1)
        #expect(bench.images.takeWork() == PaintWork(partial: 1))
        bench.settle()
        bench.finish()
        bench.storage.relieve()
        #expect(bench.images.count == 0)
        #expect(bench.storage.takenBytes == 0)
        #expect(try #require(bench.paint(change, shown: all)).count == count)
        #expect(bench.images.takeWork() == PaintWork(whole: UInt64(count)))
    }

    /// Whatever gave way, was refused or came to nothing, each image shows its
    /// painting: every pixel is of the last revision that changed it.
    @Test(arguments: 0..<8) func imagesShowTheirPaintingsUnderPressure(seed: UInt64) throws {
        var random = Generator(state: seed &* 0x9E37_79B9_7F4A_7C15 | 1)
        // Room for three of the five layers' paintings at the larger scale.
        let bench = Bench(budget: 3 * 16 * 16 * 4)
        struct Layer {
            var revision: UInt64 = 1
            var change: RenderRect?
            var pixels = Pixels(width: 8, height: 8, revision: 1)
        }
        var layers = Array(repeating: Layer(), count: 5)
        var refused = 0
        for _ in 0..<400 {
            let index = Int.random(in: 0..<layers.count, using: &random)
            if Bool.random(using: &random) {
                let rect = PlanRect(
                    x: Float(Int.random(in: 0..<6, using: &random)),
                    y: Float(Int.random(in: 0..<6, using: &random)), w: 2, h: 2)
                layers[index].revision += 1
                layers[index].change = RenderRect(x: rect.x, y: rect.y, w: rect.w, h: rect.h)
                layers[index].pixels.fill(rect, with: layers[index].revision)
            }
            let layer = layers[index]
            let scale = Bool.random(using: &random) ? 1 : 2
            let shown = bench.paint(
                Self.production(
                    layer.revision, layer: UInt64(index + 1), scale: Double(scale),
                    changed: layer.change, since: [layer.revision - 1]),
                output: UInt64(scale))
            if let shown {
                let image = try #require(shown.first)
                for y in 0..<8 * scale {
                    for x in 0..<8 * scale {
                        let shown = image.revisions[y * 8 * scale + x]
                        let changed = layer.pixels.revisions[y / scale * 8 + x / scale]
                        // A whole drawing is of its own revision throughout.
                        #expect(shown >= changed && shown <= layer.revision)
                    }
                }
            } else {
                refused += 1
            }
            #expect(bench.storage.takenBytes <= bench.storage.limits.ceiling)
            switch Int.random(in: 0..<10, using: &random) {
            case 0..<5: bench.settle()
            case 5: bench.settle(submitted: false)
            case 6: bench.storage.relieve()
            default: break
            }
            if Bool.random(using: &random) { bench.finish() }
        }
        #expect(refused > 0 && bench.storage.evictions > 0)
        bench.images.removeAll()
        bench.settle()
        bench.finish()
        #expect(bench.storage.takenBytes == 0)
    }

    private struct Generator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
    }
}
