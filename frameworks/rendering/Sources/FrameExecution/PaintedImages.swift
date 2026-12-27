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
    }

    /// Whether this is of the same drawing as `other`, at any scale.
    func showsSame(as other: PaintKey) -> Bool {
        revision == other.revision && pictures == other.pictures
    }
}

/// Everything the pixels of a shadow's image follow from. Placement and
/// inherited opacity belong to the quad that draws it. Fractional geometry
/// matters even where two images are as large.
package struct ShadowKey: Hashable, Sendable {
    package var width: Int32
    package var height: Int32
    package var shape: SIMD4<Float>
    package var cornerRadii: SIMD4<Float>
    package var blurSigma: Float
    package var color: SIMD4<Float>

    package init(_ material: ShadowMaterial) {
        let shape = material.shapeRect
        let radii = material.cornerRadii
        let color = material.color
        width = material.rasterWidth
        height = material.rasterHeight
        self.shape = SIMD4(shape.x, shape.y, shape.w, shape.h)
        cornerRadii = SIMD4(radii.0, radii.1, radii.2, radii.3)
        blurSigma = material.blurSigma
        self.color = SIMD4(color.0, color.1, color.2, color.3)
    }

    /// Whether the color lies beyond sRGB, which needs half-float storage.
    package var range: ContentRange {
        [color.x, color.y, color.z].contains { $0 < 0 || $0 > 1 } ? .extended : .standard
    }

    var bytes: UInt64 { imageBytes(width, height, range) }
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
    package var shadows: UInt64 = 0

    package init(
        whole: UInt64 = 0, partial: UInt64 = 0, inPlace: UInt64 = 0, shadows: UInt64 = 0
    ) {
        self.whole = whole
        self.partial = partial
        self.inPlace = inPlace
        self.shadows = shadows
    }

    package var paintings: UInt64 { whole + partial }
}

/// The images that paintings and shadows are drawn into once, for frames to
/// sample until their content changes.
///
/// `Image` is whatever a device samples. The store decides which are drawn,
/// what of an older one still holds, and when each goes; its caller draws
/// them. An image is drawn only once the recording that carries it is
/// submitted: one whose recording is discarded leaves the store, and so does
/// one that gave way to others. Its content is drawn again when next needed.
///
/// Every drawing gets an image of its own. Even a partial one draws into a new
/// image, so queued readers keep sampling the old.
package final class PaintedImages<Image> {
    /// What to draw of a painting.
    package struct Drawing {
        package let key: PaintKey
        /// The image of an older painting that holds every pixel outside
        /// `damage`, which is in the new image's own pixels. Nil when all of
        /// it is to be drawn.
        package let previous: (image: Image, damage: PlanRect)?
    }

    /// An image of a painting, or of the tile of it that it holds.
    package struct Part {
        package let image: Image
        package let tile: PaintProduction.Tile?
    }

    /// What came of asking for an image.
    package enum Outcome<Value> {
        case drawn(Value)
        /// No such image can be made, and the frame shows nothing there.
        case failed
        /// No memory is left for it now. The frame cannot be drawn.
        case refused
    }

    private struct Entry {
        let image: Image
        let lease: ImageStorage.Lease
    }

    private let storage: ImageStorage
    private var paintings: [PaintKey: Entry] = [:]
    /// Whose image each lease holds now: an image can pass from one painting
    /// to the next.
    private var keysByLease: [ImageStorage.Lease: PaintKey] = [:]
    private var keysByLayer: [UInt64: Set<PaintKey>] = [:]
    /// The images no submitted recording has drawn yet.
    private var undrawnPaintings: Set<ImageStorage.Lease> = []
    private var undrawnShadows: Set<ShadowKey> = []
    /// What cannot be made. The device is not asked again before the content
    /// changes.
    private var failed: Set<PaintKey> = []
    /// The images each output last drew of each layer. One that no output
    /// draws any longer goes.
    private var shownByLayer: [UInt64: [UInt64: Set<PaintKey>]] = [:]
    /// Layers and outputs that cast the same shadow share its image.
    private var shadows: [ShadowKey: Entry] = [:]
    private var shadowsByLayer: [UInt64: [UInt64: ShadowKey]] = [:]
    private var work = PaintWork()

    package init(storage: ImageStorage) { self.storage = storage }

    package var count: Int { paintings.count + shadows.count }

    package func takeWork() -> PaintWork {
        defer { work = PaintWork() }
        return work
    }

    // MARK: - Paintings

    /// The images `outputID` draws `production` from: one, or those of a large
    /// painting's tiles that hold `shown`. `draw` makes each that is missing.
    /// The recording being made reads them all.
    package func paint(
        _ production: PaintProduction, pictures: PaintImageDependencies = .init(),
        range: ContentRange, shown: PlanRect? = nil, outputID: UInt64,
        draw: (Drawing) -> MadeImage<Image>
    ) -> Outcome<[Part]> {
        let damage = production.localDamage.flatMap { since in
            production.pixels(damagedBy: since.rect).map { (pixels: $0, since: since) }
        }
        var keys: Set<PaintKey> = []
        var parts: [Part] = []
        for tile in production.tiles(showing: shown)?.map(Optional.some) ?? [nil] {
            let key = PaintKey(
                layerID: production.layerID, revision: production.revision, pictures: pictures,
                width: production.width, height: production.height, scale: production.scale,
                range: range, area: tile?.held)
            keys.insert(key)
            switch image(of: key, damage: damage, draw: draw) {
            case .drawn(let image): parts.append(Part(image: image, tile: tile))
            case .failed: break
            case .refused: return .refused
            }
        }
        show(keys, layerID: production.layerID, outputID: outputID)
        return .drawn(parts)
    }

    private func image(
        of key: PaintKey, damage: (pixels: PlanRect, since: PaintDamage)?,
        draw: (Drawing) -> MadeImage<Image>
    ) -> Outcome<Image> {
        if let entry = paintings[key] {
            storage.read(entry.lease)
            return .drawn(entry.image)
        }
        if failed.contains(key) { return .failed }

        let previous = damage.flatMap { damage in
            keysByLayer[key.layerID]?.first {
                key.canPreservePixels(from: $0, damage: damage.since)
            }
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
        if let previous, local == nil, let entry = forget(previous) {
            // Nothing in this tile changed: its image is the new painting's
            // too.
            storage.read(entry.lease)
            hold(entry, as: key)
            return .drawn(entry.image)
        }
        // Drawing over an older image saves work, but takes room for both.
        // While that is short, the older one gives way to the new. Otherwise
        // it is read before anything gives way, so that it does not.
        let old = storage.isShort ? nil : previous.flatMap { paintings[$0] }
        if let old { storage.read(old.lease) }
        let kept = old.flatMap { old in local.map { (image: old.image, damage: $0) } }
        let made = storage.make(
            .painting, bytes: key.bytes, need: .required,
            evict: { [weak self] lease in
                if let self, let key = keysByLease[lease] { _ = forget(key) }
            }
        ) { draw(Drawing(key: key, previous: kept)) }
        switch made {
        case .made(let made):
            if kept == nil { work.whole += 1 } else { work.partial += 1 }
            hold(Entry(image: made.image, lease: made.lease), as: key)
            undrawnPaintings.insert(made.lease)
            return .drawn(made.image)
        case .unsupported:
            failed.insert(key)
            return .failed
        case .unavailable: return .refused
        }
    }

    private func hold(_ entry: Entry, as key: PaintKey) {
        paintings[key] = entry
        keysByLease[entry.lease] = key
        keysByLayer[key.layerID, default: []].insert(key)
    }

    /// Drop what is known of `key`, leaving its lease to the caller.
    private func forget(_ key: PaintKey) -> Entry? {
        guard let entry = paintings.removeValue(forKey: key) else { return nil }
        keysByLease[entry.lease] = nil
        keysByLayer[key.layerID]?.remove(key)
        if keysByLayer[key.layerID]?.isEmpty == true { keysByLayer[key.layerID] = nil }
        return entry
    }

    private func release(_ keys: some Sequence<PaintKey>) {
        for key in keys {
            guard let entry = forget(key) else { continue }
            undrawnPaintings.remove(entry.lease)
            storage.release(entry.lease)
        }
    }

    /// `outputID` draws the layer from `keys`, the images of one painting. A
    /// revision replaces the layer's content, so no image of an older one is
    /// reachable, whatever its scale. Of this one, each output keeps what it
    /// draws.
    private func show(_ keys: Set<PaintKey>, layerID: UInt64, outputID: UInt64) {
        guard let key = keys.first else { return }
        release((keysByLayer[layerID] ?? []).filter { !$0.showsSame(as: key) })
        failed = failed.filter { $0.layerID != layerID || $0.showsSame(as: key) }
        shownByLayer[layerID, default: [:]][outputID] = keys
        releaseUnshown(layerID: layerID)
    }

    private func releaseUnshown(layerID: UInt64) {
        let shown = shownByLayer[layerID] ?? [:]
        if shown.isEmpty { return releasePaintings(ofLayer: layerID) }
        release(
            (keysByLayer[layerID] ?? []).filter { key in
                !shown.values.contains { $0.contains(key) }
            })
    }

    /// `outputID` draws the layer's commands where they are shown, and samples
    /// no image of it.
    package func drawsInPlace(layerID: UInt64, outputID: UInt64) {
        work.inPlace += 1
        guard shownByLayer[layerID]?.removeValue(forKey: outputID) != nil else { return }
        releaseUnshown(layerID: layerID)
    }

    /// Let go of the layer's paintings: a picture they show has changed.
    package func releasePaintings(ofLayer layerID: UInt64) {
        shownByLayer[layerID] = nil
        release(keysByLayer[layerID] ?? [])
        failed = failed.filter { $0.layerID != layerID }
    }

    // MARK: - Shadows

    /// The image of the shadow that the layer casts on `outputID`. `draw`
    /// makes it when no layer casts the same. The recording being made reads
    /// it.
    package func shadow(
        _ key: ShadowKey, layerID: UInt64, outputID: UInt64, draw: () -> MadeImage<Image>
    ) -> Outcome<Image> {
        let image: Image
        if let entry = shadows[key] {
            storage.read(entry.lease)
            image = entry.image
        } else {
            let made = storage.make(
                .shadow, bytes: key.bytes, need: .required,
                evict: { [weak self] _ in self?.shadows[key] = nil }, draw)
            switch made {
            case .made(let made):
                shadows[key] = Entry(image: made.image, lease: made.lease)
                image = made.image
            case .unsupported: return .failed
            case .unavailable: return .refused
            }
            undrawnShadows.insert(key)
            work.shadows += 1
        }
        let old = shadowsByLayer[layerID, default: [:]].updateValue(key, forKey: outputID)
        if let old, old != key { releaseUncast(old) }
        return .drawn(image)
    }

    /// Let go of the shadow's image unless some layer still casts it.
    private func releaseUncast(_ key: ShadowKey) {
        guard !shadowsByLayer.values.contains(where: { $0.values.contains(key) }) else { return }
        releaseShadow(key)
    }

    private func releaseShadow(_ key: ShadowKey) {
        undrawnShadows.remove(key)
        if let entry = shadows.removeValue(forKey: key) { storage.release(entry.lease) }
    }

    // MARK: - What goes

    /// The layer is gone.
    package func release(layer layerID: UInt64) {
        releasePaintings(ofLayer: layerID)
        releaseShadows(ofLayer: layerID)
    }

    /// The layer casts no shadow any more.
    package func releaseShadows(ofLayer layerID: UInt64) {
        for key in shadowsByLayer.removeValue(forKey: layerID).map({ Set($0.values) }) ?? [] {
            releaseUncast(key)
        }
    }

    /// `outputID` is gone, and samples nothing.
    package func dropOutput(_ outputID: UInt64) {
        for layer in Array(shadowsByLayer.keys) {
            guard let key = shadowsByLayer[layer]?.removeValue(forKey: outputID) else { continue }
            if shadowsByLayer[layer]?.isEmpty == true { shadowsByLayer[layer] = nil }
            releaseUncast(key)
        }
        for layer in Array(shownByLayer.keys)
        where shownByLayer[layer]?.removeValue(forKey: outputID) != nil {
            releaseUnshown(layerID: layer)
        }
    }

    /// What became of the recording that drew what was made since the last
    /// one. The content an image replaced went when it was made, so one that
    /// was never drawn is next drawn whole.
    package func settle(submitted: Bool) {
        if !submitted {
            release(undrawnPaintings.compactMap { keysByLease[$0] })
            for key in undrawnShadows { releaseShadow(key) }
        }
        undrawnPaintings.removeAll(keepingCapacity: true)
        undrawnShadows.removeAll(keepingCapacity: true)
    }

    /// The device's context is gone, with every image made in it.
    package func removeAll() {
        for entry in paintings.values { storage.release(entry.lease) }
        for entry in shadows.values { storage.release(entry.lease) }
        paintings.removeAll()
        keysByLease.removeAll()
        undrawnPaintings.removeAll()
        undrawnShadows.removeAll()
        keysByLayer.removeAll()
        failed.removeAll()
        shownByLayer.removeAll()
        shadows.removeAll()
        shadowsByLayer.removeAll()
    }
}

extension PaintProduction {
    /// The painting's pixels that `damage`, in its own units, can touch. Nil
    /// when that is none of them, or all.
    package func pixels(damagedBy damage: RenderRect) -> PlanRect? {
        guard damage.x.isFinite, damage.y.isFinite, damage.w.isFinite, damage.h.isFinite,
            damage.w > 0, damage.h > 0, scale.isFinite, scale > 0
        else { return nil }
        let scale = Float(scale)
        // Rounding up reaches the last pixel, which the painting's far edges
        // may only touch.
        let left = max(0, (damage.x * scale).rounded(.down))
        let top = max(0, (damage.y * scale).rounded(.down))
        let right = min(Float(width), ((damage.x + damage.w) * scale).rounded(.up))
        let bottom = min(Float(height), ((damage.y + damage.h) * scale).rounded(.up))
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
