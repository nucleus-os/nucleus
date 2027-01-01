package import FramePlanning
package import NucleusGraphics
package import RenderModel

/// Everything the pixels of a painting's image follow from.
package struct PaintKey: Hashable, Sendable {
    package var layerID: UInt64
    package var revision: UInt64
    package var pictures: PaintImageDependencies
    /// The whole painting's pixels.
    package var width: Int32
    package var height: Int32
    /// Two scales can give one painting as many pixels.
    package var scale: Double
    package var range: ContentRange
    var requiresRecording = false
    /// The painting's pixels the image holds; nil for all of them.
    package var area: RegionRect?

    package init(
        layerID: UInt64, revision: UInt64, pictures: PaintImageDependencies = .init(),
        width: Int32, height: Int32, scale: Double = 1, range: ContentRange = .standard,
        area: RegionRect? = nil
    ) {
        self.layerID = layerID
        self.revision = revision
        self.pictures = pictures
        self.width = width
        self.height = height
        self.scale = scale
        self.range = range
        self.area = area
    }

    /// The painting's pixels the image holds.
    package var held: RegionRect { area ?? RegionRect(x: 0, y: 0, width: width, height: height) }

    var bytes: UInt64 { imageBytes(held.width, held.height, range) }

    /// Whether `previous` holds this painting's pixels outside `damage`.
    /// Damage describes changes to the drawing since the paintings it names.
    /// A replacement picture can change pixels anywhere the old recording
    /// sampled that handle.
    func canPreservePixels(from previous: PaintKey, damage: PaintDamage) -> Bool {
        layerID == previous.layerID && revision != previous.revision
            && damage.paintings.contains { $0.raw == previous.revision }
            && pictures == previous.pictures
            && width == previous.width && height == previous.height && scale == previous.scale
            && range == previous.range && area == previous.area
            && requiresRecording == previous.requiresRecording
    }

    /// Whether this is all or some of what `painting` is.
    func isPart(of painting: PaintKey) -> Bool {
        layerID == painting.layerID && showsSame(as: painting)
            && width == painting.width && height == painting.height && scale == painting.scale
            && range == painting.range
    }

    /// Whether this is of the same drawing as `other`, at any scale.
    func showsSame(as other: PaintKey) -> Bool {
        revision == other.revision && pictures == other.pictures
            && requiresRecording == other.requiresRecording
    }
}

func imageBytes(_ width: Int32, _ height: Int32, _ range: ContentRange) -> UInt64 {
    UInt64(max(width, 0)) * UInt64(max(height, 0)) * range.bytesPerPixel
}

/// How much was drawn into images of their own since it was last asked.
package struct PaintWork: Equatable, Sendable {
    /// Paintings drawn whole, and those drawn only where they changed.
    package var whole: UInt64 = 0
    package var partial: UInt64 = 0
    /// Paintings whose commands were drawn where they are shown.
    package var inPlace: UInt64 = 0
    package var glyphs: UInt64 = 0
    package var glyphMisses: UInt64 = 0

    package init(whole: UInt64 = 0, partial: UInt64 = 0, inPlace: UInt64 = 0) {
        self.whole = whole
        self.partial = partial
        self.inPlace = inPlace
    }

    package var paintings: UInt64 { whole + partial }
}

/// The images that paintings are drawn into once, for frames to sample until
/// their content changes.
///
/// `Image` is whatever a device samples. The store decides which are drawn,
/// what of an older one still holds, and when each goes; its caller draws
/// them. An image is drawn only once the recording that carries it is
/// submitted: one whose recording is discarded leaves the store, and so does
/// one that gave way to others. Its content is drawn again when next needed.
///
/// Every drawing gets an image of its own, or its own place on a page that
/// small paintings share. Even a partial one draws into a new image, so queued
/// readers keep sampling the old.
package final class PaintedImages<Image> {
    /// What to draw of a painting.
    package struct Drawing {
        package let key: PaintKey
        /// The image of an older painting that holds every pixel outside
        /// `damage`, which is in the new image's own pixels. Nil when all of
        /// it is to be drawn.
        package let previous: (image: Image, damage: PlanRect)?
        /// Where on a page all of it is to be drawn; nil for an image of its
        /// own.
        package let place: PaintPlace<Image>?
        package let glyph: AtlasDrawing?

        init(
            key: PaintKey, previous: (image: Image, damage: PlanRect)? = nil,
            place: PaintPlace<Image>? = nil, glyph: AtlasDrawing? = nil
        ) {
            self.key = key
            self.previous = previous
            self.place = place
            self.glyph = glyph
        }
    }

    /// An image of a painting, or of the tile of it that it holds.
    package struct Part {
        package let image: Image
        package let tile: PaintProduction.Tile?
        /// Where it lies in the image; nil when it is all of that.
        package let place: FrameDraws.Place?

        init(image: Image, tile: PaintProduction.Tile? = nil, place: FrameDraws.Place? = nil) {
            self.image = image
            self.tile = tile
            self.place = place
        }
    }

    /// What came of asking for an image.
    package enum Outcome<Value> {
        case drawn(Value)
        /// No such image can be made, and the frame shows nothing there.
        case failed
        /// No memory is left for it now. The frame cannot be drawn.
        case refused
    }

    /// A place outlives the revisions drawn into it. Keep its sampling data
    /// with it so a frame can use it without finding the page or allocating.
    private final class Spot {
        let page: PaintPages<Image>.Page
        let area: RegionRect
        let parts: [Part]
        /// The last recording that asked for these pixels.
        var read: UInt64

        init(_ page: PaintPages<Image>.Page, _ area: RegionRect, recording: UInt64) {
            self.page = page
            self.area = area
            read = recording
            parts = [Part(image: page.image, place: .init(page: page.number, x: area.x, y: area.y))]
        }
    }

    /// A painting, or a tile of one, that is drawn.
    private struct Entry {
        /// Its image can pass on to the next painting.
        var key: PaintKey
        let image: Image
        /// The image's, which all that lies on a page has in common.
        let lease: ImageStorage.Lease
        /// Where on which page it lies; nil in an image of its own.
        var spot: Spot?
        /// Whether a submitted recording drew it.
        var isDrawn = false
    }

    /// What there is of one layer's painting. A frame asks for that of every
    /// layer it shows. Of most it is one image, or one for each scale, and those
    /// are found by looking through them. A large painting has many tiles, and
    /// each is found by the pixels it holds.
    private struct Layer {
        private(set) var whole: [Entry] = []
        private(set) var tiles: [RegionRect: [Entry]] = [:]
        /// What cannot be made. The device is not asked again before the
        /// content changes.
        var failed: Set<PaintKey> = []
        /// What each output last drew of it. An image that no output draws any
        /// longer goes.
        var shown: [Showing] = []
        /// Whether it is among the `undrawnLayers`.
        var isUndrawn = false

        var isEmpty: Bool {
            whole.isEmpty && tiles.isEmpty && failed.isEmpty && shown.isEmpty
        }

        var count: Int { tiles.values.reduce(whole.count) { $0 + $1.count } }

        /// An edit can overwrite an earlier revision after its queued
        /// readers, or once the device `finished` them where the processor
        /// writes. Preserve any place this recording already sampled and
        /// every other scale of the current revision.
        func replacement(
            for key: PaintKey, by writer: PageWriter, recording: UInt64, finished: UInt64
        ) -> (Int, Spot)? {
            guard !failed.contains(key) else { return nil }
            var candidate: (Int, Spot)?
            for index in whole.indices {
                let old = whole[index].key
                if old == key { return nil }
                guard candidate == nil, let spot = whole[index].spot, spot.read != recording,
                    spot.page.writer == writer,
                    spot.page.canReplace(readBy: spot.read, finished: finished),
                    old.range == key.range, old.width == key.width, old.height == key.height,
                    !old.showsSame(as: key)
                else { continue }
                candidate = (index, spot)
            }
            return candidate
        }

        /// Whether `painting` takes `large` tiles, those that hold what shows of
        /// it: it has them, or it shows whole and is drawn anew where an older
        /// one was. `isRedrawn` when none of an older one's pixels hold for it.
        /// A first drawing does not tell that every later one changes it all.
        func takes(
            _ large: [PaintProduction.Tile], of painting: PaintKey, isRedrawn: Bool
        ) -> Bool {
            func holds(_ tile: PaintProduction.Tile) -> Bool {
                entries(of: tile.held).contains { $0.key.isPart(of: painting) }
            }
            if large.contains(where: holds) { return true }
            let shown = large.reduce(0) { $0 + Int($1.area.width) * Int($1.area.height) }
            guard isRedrawn, shown == Int(painting.width) * Int(painting.height) else {
                return false
            }
            let held = whole.map(\.key) + tiles.values.joined().map(\.key)
            return held.contains { !$0.showsSame(as: painting) }
                && !held.contains { $0.isPart(of: painting) }
        }

        /// Update an output and say whether anything might have fallen
        /// out of use. The usual edit has a single image and keeps it.
        mutating func show(_ showing: Showing) -> Bool {
            if let index = shown.firstIndex(where: { $0.output == showing.output }) {
                if shown[index] == showing { return false }
                shown[index] = showing
            } else {
                shown.append(showing)
            }
            if !failed.isEmpty {
                failed = failed.filter { $0.showsSame(as: showing.painting) }
            }
            return !tiles.isEmpty || whole.count != 1 || !showing.contains(whole[0].key)
        }

        /// The images that hold `area` of a painting, or all of it for nil.
        func entries(of area: RegionRect?) -> [Entry] {
            guard let area else { return whole }
            return tiles[area] ?? []
        }

        mutating func update(_ area: RegionRect?, _ change: (inout [Entry]) -> Void) {
            guard let area else { return change(&whole) }
            change(&tiles[area, default: []])
            if tiles[area]?.isEmpty == true { tiles[area] = nil }
        }

        /// Give `body` every entry, and keep those it returns true for.
        mutating func filter(_ body: (inout Entry) -> Bool) {
            func filter(_ entries: inout [Entry]) {
                var kept = 0
                for index in entries.indices {
                    guard body(&entries[index]) else { continue }
                    if kept != index { entries.swapAt(kept, index) }
                    kept += 1
                }
                entries.removeSubrange(kept...)
            }
            filter(&whole)
            for area in Array(tiles.keys) { update(area, filter) }
        }
    }

    /// What an output drew of a layer.
    private struct Showing: Equatable {
        let output: UInt64
        /// The painting, without regard to what of it an image holds.
        let painting: PaintKey
        /// The pixels each image holds; nil for one that holds all.
        let tiles: Set<RegionRect>?
        /// The pixels it was asked to fill, which a key does not tell.
        let extent: PixelSize?

        func contains(_ key: PaintKey) -> Bool {
            guard key.isPart(of: painting) else { return false }
            guard let area = key.area else { return tiles == nil }
            return tiles?.contains(area) == true
        }
    }

    private let storage: ImageStorage
    private var layers: [UInt64: Layer] = [:]
    /// The pages that small paintings share.
    private var pages = PaintPages<Image>()
    /// Two drawings in one recording may still need different revisions.
    private var recording: UInt64 = 1
    /// The recordings the device has yet to finish, oldest first, and what each
    /// was submitted as.
    private var unfinished: [(recording: UInt64, serial: UInt64)] = []
    /// The layers with something that no submitted recording has drawn yet.
    private var undrawnLayers: [UInt64] = []
    var work = PaintWork()
    let atlas: GlyphAtlas<Image>
    package func glyphPage(_ index: Int) -> Image? { atlas.page(index) }

    package init(storage: ImageStorage) {
        self.storage = storage
        atlas = GlyphAtlas(storage: storage)
    }

    /// How many paintings there are.
    package var count: Int { layers.values.reduce(0) { $0 + $1.count } }

    package func takeWork() -> PaintWork {
        defer { work = PaintWork() }
        return work
    }

    // MARK: - Paintings

    /// What `outputID` last drew the layer from, where `request` asks for the
    /// same and one image holds it. The recording being made reads that.
    ///
    /// Nearly all that a frame shows is as it was, so this looks at no more of
    /// it than its revision. A picture that a painting draws can change beneath
    /// it, so one with pictures is always looked at whole.
    package func unchanged(
        _ request: FramePaintRequest, scale: Double, outputID: UInt64
    ) -> Shown? {
        guard request.images.isEmpty, let layer = layers[request.layerID],
            let showing = layer.shown.first(where: { $0.output == outputID }),
            showing.extent == request.extent, showing.tiles == nil
        else { return nil }
        let painting = showing.painting
        guard painting.revision == request.reference.handle.raw, painting.scale == scale,
            painting.requiresRecording == request.requiresRecording,
            Int(painting.width) * Int(painting.height) <= PaintProduction.maximumWholePixels,
            let entry = layer.whole.first(where: { $0.key == painting })
        else { return nil }
        if entry.spot?.page.isSparse == true { return nil }
        entry.spot?.read = recording
        storage.read(entry.lease)
        return Shown(
            width: painting.width, height: painting.height,
            parts: entry.spot?.parts ?? [Part(image: entry.image)])
    }

    /// The images `outputID` draws `production` from: one, or those of a large
    /// painting's tiles that hold `shown`. `draw` makes each that is missing,
    /// as `writer` where that is on a page. The recording being made reads them
    /// all.
    package func paint(
        _ production: PaintProduction, pictures: PaintImageDependencies = .init(),
        range: ContentRange, writer: PageWriter = .recording, requiresRecording: Bool = false,
        shown: PlanRect? = nil,
        outputID: UInt64, draw: (Drawing) -> MadeImage<Image>
    ) -> Outcome<[Part]> {
        var painting = PaintKey(
            layerID: production.layerID, revision: production.revision, pictures: pictures,
            width: production.width, height: production.height, scale: production.scale,
            range: range)
        painting.requiresRecording = requiresRecording
        // Pages always repaint a place whole. Resolve a replacement before
        // computing damage or looking for tiles, without holding a copy of
        // the layer's entries across the write.
        if production.content.isPlain,
            let (index, spot) = layers[painting.layerID]?.replacement(
                for: painting, by: writer, recording: recording, finished: finishedRecording())
        {
            let result = drawOnPage(painting, spot, replacing: index, draw: draw)
            if case .refused = result { return .refused }
            show(
                Showing(
                    output: outputID, painting: painting, tiles: nil, extent: production.extent))
            if case .failed = result { return .drawn([]) }
            return .drawn(spot.parts)
        }
        let damage = production.localDamage.flatMap { since in
            production.pixels(damagedBy: since.rect).map { (pixels: $0, since: since) }
        }
        var tiles = production.tiles(showing: shown)
        if let large = tiles == nil ? nil : production.tiles(showing: shown, large: true),
            layers[painting.layerID]?.takes(large, of: painting, isRedrawn: damage == nil) == true
        {
            tiles = large
        }
        var parts: [Part] = []
        for index in 0..<(tiles?.count ?? 1) {
            let tile = tiles?[index]
            var key = painting
            key.area = tile?.held
            let shares = production.content.isPlain && PaintPages<Image>.takes(key)
            switch entry(of: key, damage: damage, onPageBy: shares ? writer : nil, draw: draw) {
            case .drawn(let entry):
                if let spot = entry.spot {
                    parts = spot.parts
                } else {
                    parts.append(Part(image: entry.image, tile: tile))
                }
            case .failed: break
            case .refused: return .refused
            }
        }
        // Where none of it shows, the output keeps what it had.
        if tiles?.isEmpty != true {
            show(
                Showing(
                    output: outputID, painting: painting, tiles: tiles.map { Set($0.map(\.held)) },
                    extent: production.extent))
        }
        return .drawn(parts)
    }

    /// `writer` draws it on a page; nil has it take an image of its own.
    private func entry(
        of key: PaintKey, damage: (pixels: PlanRect, since: PaintDamage)?,
        onPageBy writer: PageWriter?, draw: (Drawing) -> MadeImage<Image>
    ) -> Outcome<Entry> {
        let entries = layers[key.layerID]?.entries(of: key.area) ?? []
        if let entry = entries.first(where: { $0.key == key }) {
            storage.read(entry.lease)
            entry.spot?.read = recording
            return .drawn(movedOffSparsePage(entry, draw: draw) ?? entry)
        }
        if layers[key.layerID]?.failed.contains(key) == true { return .failed }

        let previous = damage.flatMap { damage in
            entries.firstIndex { key.canPreservePixels(from: $0.key, damage: damage.since) }
        }
        let local = damage.flatMap { damage -> PlanRect? in
            let held = key.held
            let left = max(damage.pixels.x - Float(held.x), 0)
            let top = max(damage.pixels.y - Float(held.y), 0)
            let right = min(damage.pixels.x + damage.pixels.w - Float(held.x), Float(held.width))
            let bottom = min(damage.pixels.y + damage.pixels.h - Float(held.y), Float(held.height))
            guard right > left, bottom > top else { return nil }
            return PlanRect(x: left, y: top, w: right - left, h: bottom - top)
        }
        if let previous, local == nil {
            // Nothing in this tile changed: its image is the new painting's
            // too.
            storage.read(entries[previous].lease)
            entries[previous].spot?.read = recording
            layers[key.layerID]?.update(key.area) { $0[previous].key = key }
            return .drawn(entries[previous])
        }
        if let writer, let outcome = drawOnPage(key, by: writer, draw: draw) { return outcome }
        // Drawing over an older image saves work, but takes room for both.
        // While that is short, the older one gives way to the new. Otherwise
        // it is read before anything gives way, so that it does not. On a page
        // the older one lies among others, and is too small to save much.
        let old =
            storage.isShort
            ? nil : previous.map { entries[$0] }.flatMap { $0.spot == nil ? $0 : nil }
        if let old { storage.read(old.lease) }
        let kept = old.flatMap { old in local.map { (image: old.image, damage: $0) } }
        let made = storage.make(
            .painting, bytes: key.bytes, need: .required,
            evict: { [weak self, layer = key.layerID, area = key.area] in
                self?.forget($0, ofLayer: layer, holding: area)
            }
        ) { draw(Drawing(key: key, previous: kept)) }
        switch made {
        case .made(let made):
            let entry = Entry(key: key, image: made.image, lease: made.lease)
            hold(entry, isWhole: kept == nil)
            return .drawn(entry)
        case .unsupported:
            layers[key.layerID, default: Layer()].failed.insert(key)
            return .failed
        case .unavailable: return .refused
        }
    }

    /// The recording being made draws `entry`.
    private func hold(_ entry: Entry, isWhole: Bool = true) {
        if isWhole { work.whole += 1 } else { work.partial += 1 }
        let layerID = entry.key.layerID
        layers[layerID, default: Layer()].update(entry.key.area) { $0.append(entry) }
        markUndrawn(layerID)
    }

    private func markUndrawn(_ layerID: UInt64) {
        if layers[layerID]?.isUndrawn == false {
            layers[layerID]?.isUndrawn = true
            undrawnLayers.append(layerID)
        }
    }

    /// The image of `lease` gave way with what it holds, `area` of the layer's
    /// painting.
    private func forget(
        _ lease: ImageStorage.Lease, ofLayer layerID: UInt64, holding area: RegionRect?
    ) {
        layers[layerID]?.update(area) { $0.removeAll { $0.lease == lease } }
        if layers[layerID]?.isEmpty == true { layers[layerID] = nil }
    }

    /// Let go of the layer's paintings that `goes` picks.
    private func release(ofLayer layerID: UInt64, where goes: (Entry) -> Bool) {
        layers[layerID]?.filter { entry in
            guard goes(entry) else { return true }
            vacate(entry)
            return false
        }
        if layers[layerID]?.isEmpty == true { layers[layerID] = nil }
    }

    private func vacate(_ entry: Entry) {
        guard let spot = entry.spot else { return storage.release(entry.lease) }
        pages.vacate(spot.area, readBy: spot.read, of: spot.page, in: storage)
    }

    // MARK: - Pages

    /// The page of that number, which a painting the recording shows lies on.
    package func page(_ number: UInt64) -> Image? { pages.page(number)?.image }

    /// Draw all of `key` on a page that has room, or on a new one. Nil when it
    /// takes an image of its own instead.
    private func drawOnPage(
        _ key: PaintKey, by writer: PageWriter, draw: (Drawing) -> MadeImage<Image>
    ) -> Outcome<Entry>? {
        if let (page, area) = pages.place(key, by: writer) {
            return drawOnPage(key, Spot(page, area, recording: recording), draw: draw)
        }
        // A page takes more room than there may be.
        guard !storage.isShort else { return nil }
        let new = pages.newPage(for: key, by: writer)
        let bytes = imageBytes(new.shelves.side, new.shelves.side, key.range)
        let made = storage.make(
            .painting, bytes: bytes, need: .optional,
            evict: { [weak self] in self?.forget(page: $0) }
        ) {
            draw(
                Drawing(
                    key: key,
                    place: PaintPlace(
                        writer: writer, page: nil, side: new.shelves.side, area: new.area,
                        isClear: true)))
        }
        guard case .made(let made) = made else { return nil }
        let page = pages.add(
            made.image, new.shelves, range: key.range, writer: writer, lease: made.lease)
        let entry = Entry(
            key: key, image: made.image, lease: made.lease,
            spot: Spot(page, new.area, recording: recording))
        hold(entry)
        return .drawn(entry)
    }

    /// The page of `lease` gave way with every painting on it.
    private func forget(page lease: ImageStorage.Lease) {
        for layer in Array(layers.keys) { forget(lease, ofLayer: layer, holding: nil) }
        pages.remove(lease)
    }

    private func drawOnPage(
        _ key: PaintKey, _ spot: Spot, replacing index: Int? = nil,
        draw: (Drawing) -> MadeImage<Image>
    ) -> Outcome<Entry> {
        let page = spot.page
        storage.read(page.lease)
        let entry = Entry(key: key, image: page.image, lease: page.lease, spot: spot)
        switch draw(Drawing(key: key, place: page.start(at: spot.area))) {
        case .made:
            if let index {
                spot.read = recording
                layers[key.layerID]?.update(nil) { $0[index] = entry }
                work.whole += 1
                markUndrawn(key.layerID)
            } else {
                hold(entry)
            }
            return .drawn(entry)
        case .unsupported:
            if index == nil { vacate(entry) }
            layers[key.layerID, default: Layer()].failed.insert(key)
            return .failed
        case .unavailable:
            if index == nil { vacate(entry) }
            storage.deviceRefused()
            return .refused
        }
    }

    /// A page that has emptied is let go of once what is left there was drawn
    /// on an older one.
    private func movedOffSparsePage(
        _ entry: Entry, draw: (Drawing) -> MadeImage<Image>
    ) -> Entry? {
        guard let spot = entry.spot, spot.page.isSparse,
            let (page, area) = pages.place(
                entry.key, by: spot.page.writer, before: spot.page.number),
            case .drawn(let moved) = drawOnPage(
                entry.key, Spot(page, area, recording: recording), draw: draw)
        else { return nil }
        release(ofLayer: entry.key.layerID) { $0.key == entry.key && $0.lease == entry.lease }
        return moved
    }

    /// An output draws the layer from the images of one painting. A revision
    /// replaces the layer's content, so no image of an older one is reachable,
    /// whatever its scale. Of this one, each output keeps what it draws.
    private func show(_ showing: Showing) {
        let painting = showing.painting
        let layerID = painting.layerID
        if layers[layerID, default: Layer()].show(showing) {
            releaseUnshown(layerID: layerID, of: painting)
        }
    }

    /// Let go of the layer's paintings that no output shows, and of those that
    /// show anything but `latest`.
    private func releaseUnshown(layerID: UInt64, of latest: PaintKey? = nil) {
        guard let shown = layers[layerID]?.shown else { return }
        if shown.isEmpty { return releasePaintings(ofLayer: layerID) }
        release(ofLayer: layerID) { entry in
            latest.map { !entry.key.showsSame(as: $0) } == true
                || !shown.contains { $0.contains(entry.key) }
        }
    }

    /// `outputID` draws the layer's commands where they are shown, and samples
    /// no image of it.
    package func drawsInPlace(layerID: UInt64, outputID: UInt64) {
        work.inPlace += 1
        dropShown(layerID: layerID, outputID: outputID)
    }

    private func dropShown(layerID: UInt64, outputID: UInt64) {
        guard let index = layers[layerID]?.shown.firstIndex(where: { $0.output == outputID })
        else { return }
        layers[layerID]?.shown.remove(at: index)
        releaseUnshown(layerID: layerID)
    }

    /// Let go of the layer's paintings: a picture they show has changed.
    package func releasePaintings(ofLayer layerID: UInt64) {
        guard let layer = layers.removeValue(forKey: layerID) else { return }
        for entry in layer.whole { vacate(entry) }
        for entries in layer.tiles.values { for entry in entries { vacate(entry) } }
    }

    // MARK: - What goes

    /// `outputID` is gone, and samples nothing.
    package func dropOutput(_ outputID: UInt64) {
        for layer in Array(layers.keys) { dropShown(layerID: layer, outputID: outputID) }
    }

    /// The last recording that the device finished with every one before it.
    private func finishedRecording() -> UInt64 {
        let done = unfinished.prefix { $0.serial <= storage.finished }.count
        if done > 0 { unfinished.removeFirst(done) }
        return (unfinished.first?.recording ?? recording) - 1
    }

    /// What became of the recording that drew what was made since the last
    /// one: it was submitted as `serial`, or discarded when that is nil. The
    /// content an image replaced went when it was made, so one that was never
    /// drawn is next drawn whole.
    package func settle(submitted serial: UInt64?) {
        atlas.settle(submitted: serial != nil)
        if let serial { unfinished.append((recording, serial)) }
        recording += 1
        for layer in undrawnLayers {
            layers[layer]?.isUndrawn = false
            guard serial != nil else {
                release(ofLayer: layer) { !$0.isDrawn }
                continue
            }
            layers[layer]?.filter { entry in
                entry.isDrawn = true
                return true
            }
        }
        pages.settle(finished: finishedRecording())
        undrawnLayers.removeAll(keepingCapacity: true)
    }

    /// The device's context is gone, with every image made in it.
    package func removeAll() {
        atlas.discard()
        for layer in layers.values {
            for entry in layer.whole { storage.release(entry.lease) }
            for entries in layer.tiles.values {
                for entry in entries { storage.release(entry.lease) }
            }
        }
        layers.removeAll()
        pages.removeAll()
        undrawnLayers.removeAll()
        unfinished.removeAll()
    }
}

extension PaintProduction {
    /// The painting's pixels that `damage`, in its own units, can touch. Nil
    /// when that is none of them, or all.
    package func pixels(damagedBy damage: RenderRect) -> PlanRect? {
        guard damage.x.isFinite, damage.y.isFinite, damage.w.isFinite, damage.h.isFinite,
            damage.w > 0, damage.h > 0, scale.isFinite, scale > 0
        else { return nil }
        let touched = damage.paintedPixels(at: Float(scale))
        let left = max(0, touched.x)
        let top = max(0, touched.y)
        let right = min(Float(width), touched.x + touched.w)
        let bottom = min(Float(height), touched.y + touched.h)
        guard right > left, bottom > top else { return nil }
        if left == 0, top == 0, right == Float(width), bottom == Float(height) { return nil }
        return PlanRect(x: left, y: top, w: right - left, h: bottom - top)
    }

    /// The commands that reach the pixels to draw for `key`: those `damage`
    /// covers of its image, or all the image holds.
    package func commands(for key: PaintKey, within damage: PlanRect?) -> [PaintCommand] {
        let held = key.held
        guard
            let drawn = damage
                ?? key.area.map({
                    PlanRect(x: 0, y: 0, w: Float($0.width), h: Float($0.height))
                })
        else { return content.commands }
        // A pixel more on each side, for what filtering reaches.
        let scale = Float(scale)
        return content.commands(
            intersecting: RenderRect(
                x: (drawn.x + Float(held.x) - 1) / scale, y: (drawn.y + Float(held.y) - 1) / scale,
                w: (drawn.w + 2) / scale, h: (drawn.h + 2) / scale))
    }
}
