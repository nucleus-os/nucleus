import NucleusGraphics
import RenderModel
import Testing

@testable import FrameExecution
@testable import FramePlanning

/// Which images paintings are drawn into, what of an older one still holds,
/// and when each goes. The images here hold, for each pixel, the revision that
/// drew it.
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
            if submitted { serial += 1 }
            images.settle(submitted: submitted ? serial : nil)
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

    /// Content with a path, which has an image of its own however small it is.
    private static func content(side: Float) -> PaintContentStore.Content {
        .init(commands: [PaintCommand(kind: .path)], width: side, height: side)
    }

    private static func production(
        _ revision: UInt64, layer: UInt64 = 1, side: Float = 8, scale: Double = 1,
        changed rect: RenderRect? = nil, since paintings: [UInt64] = []
    ) -> PaintProduction {
        PaintProduction(
            layerID: layer, revision: revision, content: content(side: side), scale: scale,
            localDamage: rect.map {
                PaintDamage(rect: $0, paintings: paintings.map { PaintContentHandle(raw: $0) })
            })
    }

    /// Paintings on pages, whose pixels hold the layer and revision that drew
    /// them. Like a device, it draws in the order it is given recordings, and
    /// clears a place only where it is told to. The processor draws at once,
    /// while the device can still read what it was given before.
    private final class PageBench {
        final class Page {
            let side: Int32
            /// Who draws on it, and whether others can lie on it too; nil for
            /// an image of its own.
            let writer: PageWriter?
            var pixels: [UInt64]

            init(side: Int32, writer: PageWriter?) {
                self.side = side
                self.writer = writer
                pixels = Array(repeating: 0, count: Int(side) * Int(side))
            }

            /// Every value inside `area`.
            func values(_ area: RegionRect) -> Set<UInt64> {
                Set(
                    (area.y..<area.y + area.height).flatMap { y in
                        pixels[Int(y * side + area.x)..<Int(y * side + area.x + area.width)]
                    })
            }
        }

        /// Where a painting shows, and how it was asked for.
        struct Shown {
            let page: Page
            let area: RegionRect
            /// Nil in an image of its own.
            let number: UInt64?
            let mark: UInt64
        }

        let storage: ImageStorage
        let images: PaintedImages<Page>
        private let writer: PageWriter
        private(set) var serial: UInt64 = 0
        private var recording: [() -> Void] = []
        /// What the recording being made shows, and what each one shows that
        /// the device has yet to finish.
        private var shown: [Shown] = []
        private var unfinished: [(serial: UInt64, shown: [Shown])] = []

        init(budget: UInt64 = 1 << 30, writer: PageWriter = .recording) {
            storage = ImageStorage(limits: .init(budget: budget, ceiling: budget))
            images = PaintedImages(storage: storage)
            self.writer = writer
        }

        func settle(submitted: Bool = true) {
            if submitted {
                for draw in recording { draw() }
                serial += 1
                unfinished.append((serial, shown))
            }
            recording.removeAll()
            shown.removeAll()
            images.settle(submitted: submitted ? serial : nil)
            storage.settle(submitted: submitted ? serial : nil)
        }

        /// The device finishes all but the last `count` submissions. It can
        /// have read what they show as late as that, so the processor has not
        /// written there.
        func finish(allBut count: Int = 0) {
            for (_, shown) in unfinished.dropLast(count) {
                for painting in shown where painting.page.writer == .processor {
                    #expect(painting.page.values(painting.area) == [painting.mark])
                }
            }
            unfinished = unfinished.suffix(count)
            storage.finished(through: unfinished.first.map { $0.serial - 1 } ?? serial)
        }

        /// Nil when there is no room for it now.
        func paint(
            _ revision: UInt64, layer: UInt64, width: Float = 60, height: Float = 20,
            commands: [PaintCommand] = [], output: UInt64 = 1, changed: RenderRect? = nil,
            writer: PageWriter? = nil
        ) -> Shown? {
            let mark = layer << 32 | revision
            let production = PaintProduction(
                layerID: layer, revision: revision,
                content: .init(commands: commands, width: width, height: height), scale: 1,
                localDamage: changed.map {
                    PaintDamage(rect: $0, paintings: [PaintContentHandle(raw: revision - 1)])
                })
            let outcome = images.paint(
                production, range: .standard, writer: writer ?? self.writer, outputID: output
            ) { drawing in
                // It would be taken for an image of this painting alone.
                if let previous = drawing.previous { #expect(previous.image.writer == nil) }
                let held = drawing.key.held
                let place = drawing.place
                let area =
                    place?.area
                    ?? RegionRect(x: 0, y: 0, width: held.width, height: held.height)
                // An image of its own is square here as well.
                let page =
                    place?.page
                    ?? Page(
                        side: place?.side ?? max(held.width, held.height), writer: place?.writer)
                #expect(page.writer == place?.writer)
                func draw() {
                    if place?.isClear == true { #expect(page.values(area) == [0]) }
                    for y in area.y..<area.y + area.height {
                        for x in area.x..<area.x + area.width {
                            page.pixels[Int(y * page.side + x)] = mark
                        }
                    }
                }
                if place?.writer == .processor { draw() } else { recording.append(draw) }
                return .made(page)
            }
            guard case .drawn(let parts) = outcome, let part = parts.first else { return nil }
            let painting = Shown(
                page: part.image,
                area: RegionRect(
                    x: part.place?.x ?? 0, y: part.place?.y ?? 0, width: production.width,
                    height: production.height), number: part.place?.page, mark: mark)
            shown.append(painting)
            return painting
        }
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

    /// A painting asked for as before is found without its content. Whatever
    /// else its pixels follow from has it looked at anew.
    @Test func onlyWhatIsAskedForAsBeforeIsUnchanged() throws {
        let bench = Bench()
        let asked = FramePaintRequest(
            layerID: 1, reference: .init(role: .content, handle: .init(raw: 7)),
            extent: PixelSize(width: 8, height: 8))
        func found(
            _ request: FramePaintRequest, scale: Double = 1, output: UInt64 = 1
        ) -> Pixels? {
            bench.images.unchanged(request, scale: scale, outputID: output)?.parts.first?.image
        }
        #expect(found(asked) == nil)
        let content = Self.content(side: 8)
        let drawn = try #require(bench.paint(asked.production(content: content, scale: 1)))
        #expect(found(asked) == drawn.first)

        var other = asked
        other.reference.handle = .init(raw: 8)
        #expect(found(other) == nil)
        other = asked
        other.layerID = 2
        #expect(found(other) == nil)
        other = asked
        other.extent = nil
        #expect(found(other) == nil)
        other = asked
        other.images = [3]
        #expect(found(other) == nil)
        #expect(found(asked, scale: 2) == nil)
        #expect(found(asked, output: 2) == nil)

        // Finding it reads it: it stays while the recording does.
        bench.settle()
        bench.finish()
        #expect(found(asked) != nil)
        bench.storage.relieve()
        #expect(found(asked) == drawn.first)
        bench.settle()
        bench.finish()
        bench.storage.relieve()
        #expect(found(asked) == nil && bench.images.count == 0)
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

    /// An image whose recording is discarded was never drawn, and what it
    /// replaced is gone: its content is drawn whole again.
    @Test func aDiscardedRecordingsImagesLeave() throws {
        let bench = Bench()
        _ = bench.paint(Self.production(1, layer: 1))
        bench.settle()
        _ = bench.paint(Self.production(1, layer: 2))
        #expect(bench.images.count == 2)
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

        // Nor can a painting be made that is larger than all images may take.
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

    /// A large painting that shows whole and changes everywhere takes larger
    /// tiles from its second drawing on. It stays in them while it keeps still,
    /// however little of it shows, and leaves with a change to some of it.
    @Test func aLargePaintingThatChangesEverywhereTakesLargeTiles() throws {
        let side: Float = 2100
        let bench = Bench()
        let all = PlanRect(x: 0, y: 0, w: 1, h: 1)
        let corner = PlanRect(x: 0, y: 0, w: 0.2, h: 0.2)
        let large = PaintWork(whole: 4)
        func paint(
            _ revision: UInt64, shown: PlanRect, changed: RenderRect? = nil
        ) throws -> (images: Int, work: PaintWork) {
            let production = Self.production(
                revision, side: side, changed: changed, since: [revision - 1])
            let images = try #require(bench.paint(production, shown: shown))
            for image in images { #expect(Set(image.revisions).max() == revision) }
            bench.settle()
            bench.finish()
            return (images.count, bench.images.takeWork())
        }
        let count = try paint(1, shown: all).images
        #expect(count == 9)
        #expect(try paint(1, shown: all) == (count, PaintWork()))
        #expect(try paint(2, shown: all) == (4, large))
        // Damage that covers it is a change everywhere.
        #expect(
            try paint(3, shown: all, changed: RenderRect(x: 0, y: 0, w: side, h: side))
                == (4, large))
        #expect(bench.images.count == 4)
        #expect(try paint(3, shown: corner) == (1, PaintWork()))
        #expect(bench.images.count == 1)
        #expect(try paint(3, shown: all) == (4, PaintWork(whole: 3)))

        let spot = RenderRect(x: 10, y: 10, w: 4, h: 4)
        #expect(
            try paint(4, shown: all, changed: spot) == (count, PaintWork(whole: UInt64(count))))
        #expect(
            try #require(
                bench.paint(
                    Self.production(5, side: side, changed: spot, since: [4]), shown: all)
            ).count == count)
        #expect(bench.images.takeWork() == PaintWork(partial: 1))
        // Some of it alone shows, and is drawn.
        #expect(try paint(6, shown: corner) == (1, PaintWork(whole: 1)))
        #expect(bench.images.count == 1)
        #expect(try paint(6, shown: all) == (count, PaintWork(whole: UInt64(count - 1))))
    }

    /// Tiles of either size cover the painting once, each with its neighbors'
    /// nearest pixels.
    @Test(arguments: [(3840, 2160), (2100, 2100), (9000, 500), (700, 6200), (7680, 4320)])
    func tilesCoverTheirPainting(width: Int32, height: Int32) throws {
        let production = PaintProduction(
            layerID: 1, revision: 1,
            content: .init(commands: [], width: Float(width), height: Float(height)), scale: 1,
            localDamage: nil)
        let bounds = RegionRect(x: 0, y: 0, width: width, height: height)
        let all = PlanRect(x: 0, y: 0, w: 1, h: 1)
        for (large, longest) in [(false, 1024), (true, 2048)] as [(Bool, Int32)] {
            let tiles = try #require(production.tiles(showing: all, large: large))
            var covered = Region()
            for tile in tiles {
                #expect(max(tile.area.width, tile.area.height) <= longest)
                #expect(Region(tile.area).intersection(covered).isEmpty)
                covered.formUnion(Region(tile.area))
                let around = RegionRect(
                    x: tile.area.x - 1, y: tile.area.y - 1, width: tile.area.width + 2,
                    height: tile.area.height + 2)
                #expect(tile.held == around.intersection(bounds))
            }
            #expect(covered == Region(bounds))
        }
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

    // MARK: - Pages

    /// Many small texts take one image between them. What is large, or draws a
    /// path, keeps an image of its own.
    @Test func smallPaintingsShareAPage() throws {
        let bench = PageBench()
        let shown = try (1...20).map { try #require(bench.paint(1, layer: $0)) }
        #expect(Set(shown.map(\.number)) == [1])
        #expect(bench.storage.takenBytes == 256 * 256 * 4)
        #expect(
            shown.reduce(into: Region()) { $0.formUnion(Region($1.area)) }.pixelCount
                == 20 * 60 * 20)
        let path = [PaintCommand(kind: .path, x: 0, y: 0, w: 8, h: 8)]
        #expect(try #require(bench.paint(1, layer: 21, commands: path)).number == nil)
        #expect(try #require(bench.paint(1, layer: 22, width: 1100)).number == nil)
        #expect(try #require(bench.paint(1, layer: 23, width: 600, height: 300)).number == nil)
        bench.settle()
        for painting in shown {
            #expect(painting.page.values(painting.area) == [painting.mark])
        }
        // Each page is larger than the last, as far as that goes.
        let tall = try (30..<60).map {
            try #require(bench.paint(1, layer: $0, width: 500, height: 200))
        }
        #expect(Set(tall.map(\.page.side)) == [512, 1024, 2048])
    }

    /// A line can fall on either side of a pixel when the output scales it.
    /// Both heights share the row, and fourteen rows fit without a second page.
    @Test func shortLinesShareAPageAcrossPixelRounding() throws {
        let bench = PageBench(budget: 256 * 256 * 4)
        let labels = try (1...56).map { (layer: UInt64) in
            try #require(
                bench.paint(1, layer: layer, width: 64, height: layer <= 27 ? 17 : 18))
        }
        bench.settle()
        #expect(Set(labels.map(\.number)) == [1])
        for label in labels {
            #expect(label.page.values(label.area) == [label.mark])
        }
    }

    /// A painting that no longer shares a page is drawn whole, however little of
    /// it changed: the page holds others too. After that, its changes alone are.
    @Test func whatLeavesAPageIsDrawnWhole() throws {
        let bench = PageBench()
        let corner = RenderRect(x: 0, y: 0, w: 8, h: 8)
        let path = [PaintCommand(kind: .path, x: 0, y: 0, w: 8, h: 8)]
        for layer in 1...3 as ClosedRange<UInt64> { _ = bench.paint(1, layer: layer) }
        bench.settle()
        _ = bench.images.takeWork()
        let own = try #require(bench.paint(2, layer: 2, commands: path, changed: corner))
        #expect(own.number == nil)
        #expect(bench.images.takeWork() == PaintWork(whole: 1))
        _ = try #require(bench.paint(3, layer: 2, commands: path, changed: corner))
        #expect(bench.images.takeWork() == PaintWork(partial: 1))
    }

    /// A full page has room for an edit, even while its last reader is queued.
    /// If the edit is discarded the next recording must draw it again.
    @Test func anEditKeepsItsPlaceOnAFullPage() throws {
        let bench = PageBench(budget: 256 * 256 * 4)
        var originals: [PageBench.Shown] = []
        for layer in 1...4 as ClosedRange<UInt64> {
            originals.append(try #require(bench.paint(1, layer: layer, width: 128, height: 128)))
        }
        bench.settle()
        let old = originals[2]
        _ = bench.images.takeWork()
        for submit in [false, true] {
            let edit = try #require(bench.paint(2, layer: 3, width: 128, height: 128))
            #expect(edit.page === old.page && edit.area == old.area)
            #expect(bench.images.takeWork() == PaintWork(whole: 1))
            bench.settle(submitted: submit)
            for (index, original) in originals.enumerated() {
                let expected = submit && index == 2 ? edit.mark : original.mark
                #expect(original.page.values(original.area) == [expected])
            }
        }
        #expect(bench.storage.refusals == 0)
    }

    @Test func anEditPreservesAnEarlierReadInTheSameRecording() throws {
        let bench = PageBench()
        _ = try #require(bench.paint(1, layer: 1))
        bench.settle()
        let read = try #require(bench.paint(1, layer: 1))
        let edit = try #require(bench.paint(2, layer: 1))
        bench.settle()
        for shown in [read, edit] {
            #expect(shown.page.values(shown.area) == [shown.mark])
        }
    }

    /// The encoder resolves a page by number after all paintings have been
    /// requested. Moving the last painting off it must not hide that number.
    @Test func aPageCanStillBeBoundAfterItsLastPaintingMoves() throws {
        let bench = PageBench()
        _ = try #require(bench.paint(1, layer: 1, width: 256, height: 256))
        bench.settle()
        let read = try #require(bench.paint(1, layer: 1, width: 256, height: 256))
        let number = try #require(read.number)
        let edit = try #require(bench.paint(2, layer: 1, width: 256, height: 256))
        #expect(edit.page !== read.page)
        let canBind = bench.images.page(number) === read.page
        #expect(canBind)
        bench.settle()
        #expect(bench.images.page(number) == nil)
        #expect(read.page.values(read.area) == [read.mark])
        #expect(edit.page.values(edit.area) == [edit.mark])
    }

    /// The recording being made can still show what a painting replaces, so its
    /// place is drawn into only in the next one.
    @Test func aPlaceIsGivenAwayAfterTheRecordingThatReadsIt() throws {
        let bench = PageBench()
        let kept = try #require(bench.paint(1, layer: 1))
        bench.settle()
        let old = try #require(bench.paint(1, layer: 2))
        let new = try #require(bench.paint(2, layer: 2))
        let other = try #require(bench.paint(1, layer: 3))
        #expect(new.area.intersection(old.area) == nil)
        #expect(other.area.intersection(old.area) == nil)
        bench.settle()
        let next = try #require(bench.paint(1, layer: 4))
        #expect(next.area == old.area && next.page === old.page)
        bench.settle()
        for painting in [kept, new, other, next] {
            #expect(painting.page === kept.page)
            #expect(painting.page.values(painting.area) == [painting.mark])
        }
    }

    /// The processor waits for no queue. It draws an edit elsewhere while the
    /// device can still read what it replaces, and there once it cannot.
    @Test func theProcessorDrawsOnlyWhereTheDeviceHasFinishedReading() throws {
        let bench = PageBench(writer: .processor)
        let first = try #require(bench.paint(1, layer: 1))
        _ = try #require(bench.paint(1, layer: 2))
        bench.settle()
        let second = try #require(bench.paint(2, layer: 1))
        #expect(second.page === first.page && second.area != first.area)
        bench.settle()
        // The device has yet to finish both. Neither place is free.
        let third = try #require(bench.paint(3, layer: 1))
        #expect(third.area != first.area && third.area != second.area)
        bench.settle()
        bench.finish(allBut: 1)
        bench.settle()
        let other = try #require(bench.paint(1, layer: 3))
        #expect(other.area == first.area)
        bench.settle()
        bench.finish()
        let fourth = try #require(bench.paint(4, layer: 1))
        #expect(fourth.area == third.area)
        bench.settle()
        bench.finish()
    }

    /// A page has one writer. Content that takes another moves to another page.
    @Test func thePagesOfTheProcessorAreItsOwn() throws {
        let bench = PageBench()
        let recorded = try #require(bench.paint(1, layer: 1))
        let label = try #require(bench.paint(1, layer: 2, writer: .processor))
        #expect(recorded.page !== label.page)
        bench.settle()
        bench.finish()
        let edit = try #require(bench.paint(2, layer: 1, writer: .processor))
        #expect(edit.page === label.page)
        let back = try #require(bench.paint(2, layer: 2))
        #expect(back.page.writer == .recording)
        bench.settle()
        bench.finish()
    }

    /// A page goes when nothing is left on it, one painting among others does
    /// not take it along, and one that gives way takes all it holds.
    @Test func aPageGoesWithTheLastPaintingOnIt() throws {
        let bench = PageBench()
        for layer in 1...3 as ClosedRange<UInt64> { _ = bench.paint(1, layer: layer) }
        bench.settle()
        bench.finish()
        bench.images.releasePaintings(ofLayer: 1)
        bench.images.releasePaintings(ofLayer: 2)
        #expect(bench.storage.takenBytes == 256 * 256 * 4)
        bench.images.releasePaintings(ofLayer: 3)
        #expect(bench.images.count == 0 && bench.storage.takenBytes == 0)

        for layer in 1...3 as ClosedRange<UInt64> { _ = bench.paint(1, layer: layer) }
        // Nothing of a page made in vain is there.
        bench.settle(submitted: false)
        #expect(bench.images.count == 0 && bench.storage.takenBytes == 0)

        for layer in 1...3 as ClosedRange<UInt64> { _ = bench.paint(1, layer: layer) }
        bench.settle()
        bench.finish()
        bench.storage.relieve()
        #expect(bench.images.count == 0 && bench.storage.takenBytes == 0)
        // Memory that is short goes to what is needed, not to a whole page.
        let small = PageBench(budget: 60 * 60 * 4)
        #expect(try #require(small.paint(1, layer: 1)).number == nil)
    }

    /// Little is left on a page that a scene scrolled away from. What is moves
    /// to an older one, and the page goes.
    @Test func whatIsLeftOnASparsePageMovesToAnOlderOne() throws {
        let bench = PageBench()
        // The first page holds 48 of these, and the second the rest.
        let count: UInt64 = 60
        for layer in 1...count { _ = try #require(bench.paint(1, layer: layer)) }
        bench.settle()
        let last = try #require(bench.paint(1, layer: count))
        #expect(last.number == 2)
        for layer in 2..<count { bench.images.releasePaintings(ofLayer: layer) }
        bench.settle()
        _ = bench.images.takeWork()
        _ = try #require(bench.paint(1, layer: 1))
        let moved = try #require(bench.paint(1, layer: count))
        #expect(moved.number == 1)
        #expect(bench.images.takeWork() == PaintWork(whole: 1))
        bench.settle()
        bench.finish()
        #expect(moved.page.values(moved.area) == [moved.mark])
        #expect(bench.storage.takenBytes == 256 * 256 * 4)
        #expect(try #require(bench.paint(1, layer: count)).area == moved.area)
        #expect(bench.images.takeWork() == PaintWork())
    }

    /// Whatever goes and comes, every painting a submitted recording showed is
    /// there, whole, and nothing else was drawn over it.
    @Test(arguments: 0..<6 as Range<UInt64>, [PageWriter.recording, .processor])
    func pagesHoldTheirPaintings(seed: UInt64, writer: PageWriter) throws {
        var random = Generator(state: seed &* 0x9E37_79B9_7F4A_7C15 | 1)
        let bench = PageBench(
            budget: seed.isMultiple(of: 2) ? 1 << 30 : 500 << 10, writer: writer)
        var revisions = Array(repeating: UInt64(1), count: 80)
        for _ in 0..<150 {
            var shown: [PageBench.Shown] = []
            // A window of the layers shows, as in a list that scrolls.
            let first = Int.random(in: 0..<60, using: &random)
            for layer in first..<first + 20 {
                if Int.random(in: 0..<4, using: &random) == 0 { revisions[layer] += 1 }
                // Sizes follow from the layer and the revision.
                let size = UInt64(layer) &* 31 &+ revisions[layer] &* 17
                let painting = bench.paint(
                    revisions[layer], layer: UInt64(layer + 1), width: Float(10 + size % 90),
                    height: Float(8 + size % 23))
                if let painting { shown.append(painting) }
            }
            for layer in revisions.indices where !(first..<first + 20).contains(layer) {
                if Int.random(in: 0..<3, using: &random) == 0 {
                    bench.images.releasePaintings(ofLayer: UInt64(layer + 1))
                }
            }
            let isSubmitted = Int.random(in: 0..<5, using: &random) != 0
            bench.settle(submitted: isSubmitted)
            if isSubmitted {
                for painting in shown {
                    #expect(painting.page.values(painting.area) == [painting.mark])
                }
            }
            if Bool.random(using: &random) {
                bench.finish(allBut: Int.random(in: 0..<3, using: &random))
            }
            if Int.random(in: 0..<12, using: &random) == 0 { bench.storage.relieve() }
        }
        bench.images.removeAll()
        bench.settle()
        bench.finish()
        #expect(bench.storage.takenBytes == 0)
    }

    @Test(arguments: 0..<6) func shelvesGiveEachPlaceToOne(seed: UInt64) throws {
        var random = Generator(state: seed &* 0x9E37_79B9_7F4A_7C15 | 1)
        var shelves = PageShelves(side: 256)
        var placed: [RegionRect] = []
        var refused = 0
        for _ in 0..<3000 {
            if !placed.isEmpty, Int.random(in: 0..<100, using: &random) < 45 {
                shelves.vacate(placed.remove(at: Int.random(in: placed.indices, using: &random)))
            } else {
                let width = Int32.random(in: 1...90, using: &random)
                let height = Int32.random(in: 1...40, using: &random)
                guard let area = shelves.place(width: width, height: height) else {
                    refused += 1
                    continue
                }
                #expect(area.width == width && area.height == height)
                #expect(area.x >= 0 && area.x + width <= 256)
                #expect(area.y >= 0 && area.y + height <= 256)
                #expect(!placed.contains { $0.intersection(area) != nil })
                placed.append(area)
            }
            #expect(shelves.taken == placed.reduce(0) { $0 + $1.pixelCount })
        }
        #expect(refused > 0)
        // What is all given back is one place again.
        for area in placed { shelves.vacate(area) }
        #expect(shelves.taken == 0)
        #expect(shelves.place(width: 256, height: 256) != nil)
        #expect(shelves.place(width: 257, height: 1) == nil)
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
