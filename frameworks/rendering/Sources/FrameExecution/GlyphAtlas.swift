internal import FramePlanning
internal import NucleusGraphics
package import RenderModel

/// A shaped, single-foreground run whose glyphs the producer can draw separately.
/// The producer owns its font only while the atlas is looking for missing ink.
package protocol AtlasRun: AnyObject {
    var count: Int { get }
    func glyph(_ index: Int) -> AtlasGlyph
    /// Left and exclusive right ink bounds for each row, relative to the slot.
    func inkRows(_ index: Int) -> [UInt8]?
}

/// One or more touching glyphs, in their original paint order.
package struct AtlasDrawing {
    package let run: any AtlasRun
    package let indices: Range<Int>
    package let bounds: RegionRect
}

package struct AtlasGlyph {
    let face: UInt32
    let options: UInt32
    let glyph: UInt32
    let size: Float
    let phaseX: Float
    let phaseY: Float
    let area: RegionRect

    package init(
        face: UInt32, options: UInt32, glyph: UInt32, size: Float,
        phaseX: Float, phaseY: Float, area: RegionRect
    ) {
        self.face = face
        self.options = options
        self.glyph = glyph
        self.size = size
        self.phaseX = phaseX
        self.phaseY = phaseY
        self.area = area
    }
}

/// Keep each run on a single page. Spill into at most two further
/// optional pages, each admitted and evicted by the shared image ledger.
final class GlyphAtlas<Image> {
    struct Run: Hashable {
        let revision: UInt64
        let layout: UInt64
        let scale: Double
        let width: Int32
        let height: Int32

        init?(_ request: FramePaintRequest, scale: Double) {
            guard let layout = request.glyphLayout, let extent = request.extent,
                let width = Int32(exactly: extent.width),
                let height = Int32(exactly: extent.height),
                scale.isFinite, scale > 0
            else { return nil }
            revision = request.reference.handle.raw
            self.layout = layout
            self.scale = scale
            self.width = width
            self.height = height
        }

        func hash(into hasher: inout Hasher) {
            // A revision already identifies an immutable painting. Equality
            // also checks the layout and exact pixel mapping.
            hasher.combine(revision)
            hasher.combine(scale)
        }
    }

    private let storage: ImageStorage
    private let side: Int32
    private static var maximumPages: Int { 3 }
    private var pages: [GlyphPage<Image>]
    private var recording: UInt64 = 1

    init(storage: ImageStorage, side: Int32 = 1024) {
        self.storage = storage
        self.side = side
        pages = [GlyphPage(storage: storage, side: side)]
    }

    func page(_ index: Int) -> Image? { pages.indices.contains(index) ? pages[index].page : nil }

    func cached(_ key: Run, work: inout PaintWork) -> FrameDraws.GlyphRun? {
        for index in pages.indices {
            let page = pages[index]
            if let glyphs = page.cached(key, work: &work) {
                page.used = recording
                return .init(page: index, glyphs: glyphs)
            }
        }
        return nil
    }

    func place(
        _ key: Run, of production: PaintProduction,
        by painter: some ContentPainter<Image>, work: inout PaintWork
    ) -> FrameDraws.GlyphRun? {
        // A run that straddles the end of a page starts over on the
        // next page. Earlier slots remain valid for other runs.
        for index in 0..<Self.maximumPages {
            if index == pages.count { pages.append(GlyphPage(storage: storage, side: side)) }
            let page = pages[index]
            if page.full { continue }
            if let glyphs = page.place(key, of: production, by: painter, work: &work) {
                page.used = recording
                return .init(page: index, glyphs: glyphs)
            }
            if !page.full || page.page == nil { return nil }
        }
        return nil
    }

    func settle(submitted: Bool) {
        for page in pages { page.settle(submitted: submitted) }
        // Only now have the encoders finished binding all the pages.
        // The ledger keeps a retired image charged until its readers finish.
        if pages.count == Self.maximumPages && pages.allSatisfy(\.full) {
            pages.min { $0.used < $1.used }?.discard()
        }
        recording &+= 1
    }

    func discard() {
        for page in pages { page.discard() }
    }
}

/// The ink is premultiplied in the painter's color space, including
/// foreground-dependent coverage. Each page is append-only.
private final class GlyphPage<Image> {
    typealias Run = GlyphAtlas<Image>.Run
    var used: UInt64 = 0

    private struct Ink: Hashable {
        let face: UInt32
        let options: UInt32
        let glyph: UInt32
        let size: Float
        let scale: Double
        let phaseX: Float
        let phaseY: Float
        let color: SIMD4<Float>
    }

    private struct Footprint {
        let id: Int
        let area: RegionRect
        let rows: [UInt8]

        // Drawing overlapping ink directly against the destination can
        // round differently from blending the finished label once.
        func overlaps(_ other: Footprint) -> Bool {
            guard let common = area.intersection(other.area) else { return false }
            for offset in 0..<common.height {
                let y = common.y + offset
                let a = Int(y - area.y) * 2
                let b = Int(y - other.area.y) * 2
                let left = max(area.x + Int32(rows[a]), other.area.x + Int32(other.rows[b]))
                let right = min(
                    area.x + Int32(rows[a + 1]), other.area.x + Int32(other.rows[b + 1]))
                if left < right { return true }
            }
            return false
        }
    }

    private struct Member: Hashable {
        let id: Int
        let x: Int32
        let y: Int32
    }

    private enum Shape: Hashable {
        case single(Int)
        case joined([Member])
    }

    private let storage: ImageStorage
    private var lease: ImageStorage.Lease?
    private(set) var page: Image?
    private var shelves: PageShelves
    private var ink: [Ink: Footprint] = [:]
    private var slots: [Shape: RegionRect] = [:]
    private var runs: [Run: [FrameDraws.Glyph]] = [:]
    private var order: [Run] = []
    private var oldest = 0
    private(set) var full = false
    private var failed = false
    private var wrote = false

    init(storage: ImageStorage, side: Int32 = 1024) {
        self.storage = storage
        shelves = PageShelves(side: side)
    }

    /// A hit reuses the exact mapping admitted on the first draw. The
    /// composition has already checked every appearance of this painting.
    func cached(_ key: Run, work: inout PaintWork) -> [FrameDraws.Glyph]? {
        guard let placed = runs[key], let lease else { return nil }
        storage.read(lease)
        work.glyphs += UInt64(placed.count)
        return placed
    }

    /// Only after a miss. The caller can paint the same production in
    /// isolation if the atlas or the painter declines the run.
    func place(
        _ key: Run, of production: PaintProduction,
        by painter: some ContentPainter<Image>, work: inout PaintWork
    ) -> [FrameDraws.Glyph]? {
        // A standalone texture uses the recording even when small labels
        // use processor pages. Keep the same rasterizer as isolated paint.
        let writer = painter.writer(of: production, range: .standard)
        guard !full, !failed, !storage.isShort,
            writer != .processor || PaintPages<Image>.fits(width: key.width, height: key.height),
            key.width == production.width, key.height == production.height,
            let command = production.content.commands.first,
            command.overridesForeground, command.alpha == 1, command.color.a == 1,
            command.transform == nil
                || command.transform == PaintTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0),
            command.x == 0, command.y == 0,
            let run = painter.glyphs(of: production),
            (1...64).contains(run.count)
        else { return nil }
        let color = command.color
        var footprints: [Footprint] = []
        footprints.reserveCapacity(run.count)
        var groups: [Range<Int>] = []
        groups.reserveCapacity(run.count)
        for index in 0..<run.count {
            let glyph = run.glyph(index)
            let identity = Ink(
                face: glyph.face, options: glyph.options, glyph: glyph.glyph, size: glyph.size,
                scale: production.scale, phaseX: glyph.phaseX, phaseY: glyph.phaseY,
                color: SIMD4(color.r, color.g, color.b, color.a))
            let area = glyph.area
            let footprint: Footprint
            if let existing = ink[identity] {
                guard existing.area.width == area.width, existing.area.height == area.height
                else { return nil }
                footprint = Footprint(id: existing.id, area: area, rows: existing.rows)
            } else {
                guard ink.count < 8192 else {
                    full = true
                    return nil
                }
                guard let rows = run.inkRows(index), rows.count == 2 * Int(area.height)
                else { return nil }
                footprint = Footprint(id: ink.count, area: area, rows: rows)
                ink[identity] = footprint
            }
            // Join back to the first collision, including any intervening
            // glyphs. This also preserves order for non-monotone positions.
            var first = index
            if let hit = footprints.firstIndex(where: { $0.overlaps(footprint) }) {
                while let last = groups.last, last.upperBound > hit {
                    first = last.lowerBound
                    groups.removeLast()
                }
            }
            groups.append(first..<(index + 1))
            footprints.append(footprint)
        }

        var placed: [FrameDraws.Glyph] = []
        placed.reserveCapacity(groups.count)
        for group in groups {
            let first = footprints[group.lowerBound]
            var area = first.area
            let shape: Shape
            if group.count == 1 {
                shape = .single(first.id)
            } else {
                for member in footprints[group].dropFirst() { area = area.union(member.area) }
                guard area.width <= 256, area.height <= 256 else { return nil }
                shape = .joined(
                    footprints[group].map {
                        Member(id: $0.id, x: $0.area.x - area.x, y: $0.area.y - area.y)
                    })
            }
            let slot: RegionRect
            if let existing = slots[shape] {
                slot = existing
            } else {
                guard let space = shelves.place(width: area.width, height: area.height) else {
                    full = true
                    return nil
                }
                let drawing = PaintedImages<Image>.Drawing(
                    key: PaintKey(
                        layerID: production.layerID, revision: production.revision,
                        width: area.width, height: area.height, scale: production.scale),
                    place: PaintPlace(
                        writer: writer, page: page, side: shelves.side, area: space, isClear: true),
                    glyph: AtlasDrawing(run: run, indices: group, bounds: area))
                if let lease {
                    storage.read(lease)
                    guard case .made = painter.image(of: production, as: drawing) else {
                        failed = true
                        return nil
                    }
                } else {
                    let bytes = imageBytes(shelves.side, shelves.side, .standard)
                    let made = storage.make(
                        .painting, bytes: bytes, need: .optional,
                        evict: { [weak self] _ in self?.reset() }
                    ) { painter.image(of: production, as: drawing) }
                    guard case .made(let result) = made else {
                        failed = true
                        return nil
                    }
                    lease = result.lease
                    page = result.image
                }
                wrote = true
                slot = space
                slots[shape] = space
                work.glyphMisses += 1
            }
            placed.append(.init(area: area, dx: slot.x - area.x, dy: slot.y - area.y))
        }
        guard let lease else { return nil }
        storage.read(lease)
        if order.count == 4096 {
            runs[order[oldest]] = nil
            order[oldest] = key
            oldest = (oldest + 1) % order.count
        } else {
            order.append(key)
        }
        runs[key] = placed
        work.glyphs += UInt64(placed.count)
        return placed
    }

    func settle(submitted: Bool) {
        if failed || (full && lease == nil) || (wrote && !submitted) { discard() }
        wrote = false
    }

    func discard() {
        if let lease { storage.release(lease) }
        reset()
    }

    private func reset() {
        lease = nil
        page = nil
        full = false
        failed = false
        used = 0
        wrote = false
        shelves = PageShelves(side: shelves.side)
        ink.removeAll()
        slots.removeAll()
        runs.removeAll()
        order.removeAll()
        oldest = 0
    }
}
