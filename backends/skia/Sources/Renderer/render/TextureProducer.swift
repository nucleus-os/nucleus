internal import NucleusGraphics
internal import FramePlanning
internal import RenderModel
import SkiaGraphiteBridge
import Tracy

/// Per-frame counters of producer GPU work (a representative subset of the
/// counting fields).
struct ProducerWorkStats: Equatable {
    var paintRepaint: UInt64 = 0
    var paintPartialRepaint: UInt64 = 0
    var paintFullRepaint: UInt64 = 0
    /// Paintings whose commands were drawn where they are shown.
    var paintInPlace: UInt64 = 0
    var shadowRepaint: UInt64 = 0
    var drawQuad: UInt64 = 0
    var texturePass: UInt64 = 0
    var invalidate: UInt64 = 0

    var total: UInt64 { paintRepaint + shadowRepaint + drawQuad + texturePass }
    var hasWork: Bool { total > 0 }

    mutating func merge(_ other: ProducerWorkStats) {
        paintRepaint += other.paintRepaint
        paintPartialRepaint += other.paintPartialRepaint
        paintFullRepaint += other.paintFullRepaint
        paintInPlace += other.paintInPlace
        shadowRepaint += other.shadowRepaint
        drawQuad += other.drawQuad
        texturePass += other.texturePass
        invalidate += other.invalidate
    }
}

struct PaintCacheKey: Hashable {
    var layerId: UInt64
    var revision: UInt64
    var imageDependencies = PaintImageDependencies()
    var width: Int32
    var height: Int32
    var range: ContentRange = .standard

    /// Whether `previous` holds this painting's pixels outside `damage`.
    /// Damage describes changes to the drawing since the paintings it names.
    /// A replacement image can change pixels anywhere the old recording
    /// sampled that handle.
    func canPreservePixels(from previous: PaintCacheKey, damage: PaintDamage) -> Bool {
        layerId == previous.layerId && revision != previous.revision
            && damage.paintings.contains { $0.raw == previous.revision }
            && imageDependencies == previous.imageDependencies
            && width == previous.width && height == previous.height && range == previous.range
    }
}

/// Exact physical inputs to drawShadow. Placement and inherited opacity
/// belong to the quad. Fractional geometry matters even at equal raster sizes.
struct ShadowDecoration: Hashable {
    var width: Int32
    var height: Int32
    var shape: SIMD4<Float>
    var cornerRadii: SIMD4<Float>
    var blurSigma: Float
    var color: SIMD4<Float>

    init(
        width: Int32, height: Int32, shapeRect: PlanRect, cornerRadii: Float4,
        blurSigma: Float, color: Float4
    ) {
        self.width = width
        self.height = height
        shape = SIMD4(shapeRect.x, shapeRect.y, shapeRect.w, shapeRect.h)
        self.cornerRadii = SIMD4(cornerRadii.0, cornerRadii.1, cornerRadii.2, cornerRadii.3)
        self.blurSigma = blurSigma
        self.color = SIMD4(color.0, color.1, color.2, color.3)
    }
}

/// Rasterizes paint/shadow content into cache textures held in a
/// `TextureRegistry`, suppressing re-rasterization of unchanged content.
///
/// A rasterization is recorded, and draws its texture only when the recording
/// that carries it is submitted. One whose recording is discarded leaves the
/// cache, so its content is rasterized again.
final class TextureProducer {
    let registry: TextureRegistry
    private var handlesByKey: [PaintCacheKey: UInt64] = [:]
    private var keysByLayer: [UInt64: Set<PaintCacheKey>] = [:]
    private var failedKeys: Set<PaintCacheKey> = []
    /// The outputs that show each layer through its texture. The last of them
    /// to draw the layer's commands in place releases it.
    private var outputsByLayer: [UInt64: Set<UInt64>] = [:]
    // One registry reference per layer and output. Resizing replaces that
    // reference while another output may still need its own scale variant.
    private var shadowHandles: [ShadowDecoration: UInt64] = [:]
    private var shadowsByLayer: [UInt64: [UInt64: ShadowDecoration]] = [:]
    /// The rasterizations no submitted recording carries yet.
    private var unsubmittedKeys: Set<PaintCacheKey> = []
    private var unsubmittedShadows: Set<ShadowDecoration> = []
    private var stats = ProducerWorkStats()

    init(registry: TextureRegistry) {
        self.registry = registry
    }

    func handle(for key: PaintCacheKey) -> UInt64? { handlesByKey[key] }

    var cachedTextureCount: Int { handlesByKey.count + shadowHandles.count }

    static func supersededKeys(
        in keys: Set<PaintCacheKey>, replacing key: PaintCacheKey
    ) -> Set<PaintCacheKey> {
        Set(
            keys.filter {
                $0.revision != key.revision || $0.imageDependencies != key.imageDependencies
            })
    }

    func evict(layerId: UInt64) {
        evictPaint(layerId: layerId)
        evictShadows(layerId: layerId)
    }

    func evictShadows(layerId: UInt64) {
        if let shadows = shadowsByLayer.removeValue(forKey: layerId) {
            for shadow in shadows.values { releaseShadow(shadow) }
        }
    }

    func evictPaint(layerId: UInt64) {
        outputsByLayer[layerId] = nil
        for key in keysByLayer.removeValue(forKey: layerId) ?? [] {
            if let handle = handlesByKey.removeValue(forKey: key) {
                _ = registry.release(.renderer(handle))
            }
        }
        failedKeys = Set(failedKeys.filter { $0.layerId != layerId })
    }

    /// `outputID` draws the layer's commands where they are shown, and samples
    /// no texture of it.
    func drawsInPlace(layerId: UInt64, outputID: UInt64) {
        stats.paintInPlace += 1
        guard outputsByLayer[layerId]?.remove(outputID) != nil else { return }
        if outputsByLayer[layerId]?.isEmpty == true { evictPaint(layerId: layerId) }
    }

    /// `outputID` is gone, and samples nothing.
    func dropOutput(_ outputID: UInt64) {
        for layer in shadowsByLayer.keys {
            removeShadow(layerId: layer, outputID: outputID)
        }
        for layer in outputsByLayer.keys
        where outputsByLayer[layer]?.remove(outputID) != nil
            && outputsByLayer[layer]?.isEmpty == true
        {
            evictPaint(layerId: layer)
        }
    }

    /// Reclaim cache textures for every layer no longer live in the retained tree.
    /// Called once per render pass with the tree's live-layer set, so a destroyed
    /// layer's paint/decoration texture does not linger for the process lifetime.
    func retainOnly(liveLayerIds: Set<UInt64>) {
        let dead = Set(keysByLayer.keys).union(shadowsByLayer.keys).subtracting(liveLayerIds)
        for layerId in dead { evict(layerId: layerId) }
    }

    /// A submitted recording carried every rasterization made so far: their
    /// textures are drawn.
    func recordingSubmitted() {
        unsubmittedKeys.removeAll(keepingCapacity: true)
        unsubmittedShadows.removeAll(keepingCapacity: true)
    }

    /// The recording that carried the rasterizations made since the last
    /// submitted one was discarded, so their textures hold nothing: release
    /// them. The content they replaced was released when they were made, so
    /// each is next rasterized in full.
    func recordingDiscarded() {
        if !unsubmittedShadows.isEmpty {
            for (layer, outputs) in shadowsByLayer {
                for (output, shadow) in outputs where unsubmittedShadows.contains(shadow) {
                    removeShadow(layerId: layer, outputID: output)
                }
            }
        }
        for key in unsubmittedKeys {
            guard let handle = handlesByKey.removeValue(forKey: key) else { continue }
            _ = registry.release(.renderer(handle))
            keysByLayer[key.layerId]?.remove(key)
            if keysByLayer[key.layerId]?.isEmpty == true { keysByLayer[key.layerId] = nil }
        }
        unsubmittedKeys.removeAll(keepingCapacity: true)
    }

    /// Drain and reset the accumulated per-frame work stats.
    func drainStats() -> ProducerWorkStats {
        let s = stats
        stats = ProducerWorkStats()
        return s
    }

    func noteInvalidate() { stats.invalidate += 1 }

    /// Keep scale variants of one paint revision and its resolved dependencies.
    private func produce(
        recorder: nucleus.skia.Recorder, layerId: UInt64, revision: UInt64,
        imageDependencies: PaintImageDependencies = PaintImageDependencies(),
        width: Int32, height: Int32, range: ContentRange,
        damage: (raster: PlanRect, since: PaintDamage)?,
        draw: (nucleus.skia.Canvas, PlanRect?) -> Void
    ) -> UInt64? {
        let start = Trace.enabled ? ContinuousClock.now : nil
        var hit = false
        defer {
            if let start {
                let ns = elapsedNanoseconds(start, .now)
                if hit {
                    Trace.plot("swift.producer.paint.hit_ns", ns)
                } else {
                    Trace.plot("swift.producer.paint.miss_ns", ns)
                }
            }
        }
        let key = PaintCacheKey(
            layerId: layerId, revision: revision,
            imageDependencies: imageDependencies,
            width: width, height: height, range: range)
        if let existing = handlesByKey[key] {
            hit = true
            return existing
        }
        guard !failedKeys.contains(key) else { return nil }

        let surface = unsafe recorder.makeOffscreenSurface(width, height, range.surfaceRange)
        guard unsafe surface.isValid() else {
            failedKeys.insert(key)
            return nil
        }
        let canvas = unsafe surface.getCanvas()
        let previousImage: nucleus.skia.Image? = {
            guard let damage else { return nil }
            let oldKey = keysByLayer[layerId]?.first {
                key.canPreservePixels(from: $0, damage: damage.since)
            }
            guard let oldKey,
                let oldHandle = handlesByKey[oldKey]
            else {
                return nil
            }
            return unsafe registry.resolve(.renderer(oldHandle))
        }()
        let localized = unsafe Self.repaint(
            canvas: canvas,
            previousImage: previousImage,
            damage: damage?.raster,
            width: width,
            height: height,
            draw: draw)
        if localized {
            stats.paintPartialRepaint += 1
        } else {
            stats.paintFullRepaint += 1
        }

        let image = unsafe surface.snapshotImage()
        guard unsafe image.isValid() else {
            failedKeys.insert(key)
            return nil
        }

        // A revision replaces the layer's content, so every raster-size variant
        // of an older revision is unreachable. Keep scale variants for the current
        // revision, but release historical revisions before registering the new
        // image. Without this, an animated/repainted shell retained one dedicated
        // GPU image per commit until device-memory allocation failed.
        let superseded = Self.supersededKeys(
            in: keysByLayer[layerId, default: []], replacing: key)
        for oldKey in superseded {
            if let oldHandle = handlesByKey.removeValue(forKey: oldKey) {
                _ = registry.release(.renderer(oldHandle))
            }
            keysByLayer[layerId]?.remove(oldKey)
            failedKeys.remove(oldKey)
        }
        failedKeys = Set(
            failedKeys.filter {
                !($0.layerId == layerId
                    && ($0.revision != revision
                        || $0.imageDependencies != imageDependencies))
            })

        let handle = registry.allocRendererHandle()
        unsafe registry.register(
            key: .renderer(handle), image: image,
            width: width, height: height, contentRevision: revision)
        handlesByKey[key] = handle
        keysByLayer[layerId, default: []].insert(key)
        unsubmittedKeys.insert(key)
        failedKeys.remove(key)

        stats.paintRepaint += 1
        return handle
    }

    /// Repaint a cache surface while preserving pixels outside `damage`.
    ///
    /// The outer clip is established before the complete command list is
    /// replayed, so nested save/restore and clip commands cannot escape it.
    /// Returns whether preservation was possible; a missing prior image is the
    /// required full-repaint fallback.
    @discardableResult
    static func repaint(
        canvas: nucleus.skia.Canvas,
        previousImage: nucleus.skia.Image?,
        damage: PlanRect?,
        width: Int32,
        height: Int32,
        draw: (nucleus.skia.Canvas, PlanRect?) -> Void
    ) -> Bool {
        var clear = nucleus.skia.Color()
        clear.a = 0
        guard let damage, let previousImage = unsafe previousImage else {
            unsafe canvas.clear(clear)
            unsafe draw(canvas, nil)
            return false
        }

        let full = nucleus.skia.RectF(
            x: 0,
            y: 0,
            width: Float(width),
            height: Float(height))
        unsafe canvas.drawImage(previousImage, full, 1)
        unsafe canvas.save()
        let damageRect = nucleus.skia.RectF(
            x: damage.x,
            y: damage.y,
            width: damage.w,
            height: damage.h)
        unsafe canvas.clipRect(damageRect, false)
        var clearPaint = nucleus.skia.Paint()
        clearPaint.color = clear
        clearPaint.alpha = 1
        clearPaint.blend = .src
        unsafe canvas.drawRect(damageRect, clearPaint)
        unsafe draw(canvas, damage)
        unsafe canvas.restore()
        return true
    }

    /// Encode a planned local visual on the current Graphite recorder.
    func producePaintCommands(
        recorder: nucleus.skia.Recorder, outputID: UInt64,
        production: PaintProduction,
        imageDependencies: PaintImageDependencies = PaintImageDependencies(),
        range: ContentRange,
        resolveImage: (UInt64) -> nucleus.skia.Image?,
        resolveEffect: (UInt64) -> nucleus.skia.RuntimeEffect?
    ) -> UInt64? {
        outputsByLayer[production.layerID, default: []].insert(outputID)
        let content = production.content
        let width = production.width
        let height = production.height
        let sx = content.width > 0 ? Float(width) / content.width : 1
        let sy = content.height > 0 ? Float(height) / content.height : 1
        let damage = production.localDamage.flatMap { since in
            Self.rasterDamage(
                since.rect,
                scaleX: sx,
                scaleY: sy,
                width: width,
                height: height
            ).map { (raster: $0, since: since) }
        }

        return unsafe produce(
            recorder: recorder, layerId: production.layerID, revision: production.revision,
            imageDependencies: imageDependencies,
            width: width, height: height, range: range,
            damage: damage
        ) { canvas, preservedDamage in
            let commands =
                preservedDamage.map { rect in
                    content.commands(
                        intersecting: RenderModel.RenderRect(
                            x: (rect.x - 1) / sx, y: (rect.y - 1) / sy,
                            w: (rect.w + 2) / sx, h: (rect.h + 2) / sy))
                } ?? content.commands
            if let headroom = imageDependencies.headroom { unsafe canvas.setHeadroom(headroom) }
            unsafe PaintRasterizer.draw(
                commands: commands, payload: content.payload, onto: canvas,
                scaleX: sx, scaleY: sy,
                resolveImage: resolveImage, resolveEffect: resolveEffect)
        }
    }

    static func rasterDamage(
        _ damage: RenderModel.RenderRect,
        scaleX: Float,
        scaleY: Float,
        width: Int32,
        height: Int32
    ) -> PlanRect? {
        guard damage.x.isFinite,
            damage.y.isFinite,
            damage.w.isFinite,
            damage.h.isFinite,
            damage.w > 0,
            damage.h > 0,
            scaleX.isFinite,
            scaleY.isFinite,
            scaleX > 0,
            scaleY > 0
        else {
            return nil
        }
        let left = max(0, (damage.x * scaleX).rounded(.down))
        let top = max(0, (damage.y * scaleY).rounded(.down))
        let right = min(
            Float(width),
            ((damage.x + damage.w) * scaleX).rounded(.up))
        let bottom = min(
            Float(height),
            ((damage.y + damage.h) * scaleY).rounded(.up))
        guard right > left, bottom > top else { return nil }
        if left == 0,
            top == 0,
            right == Float(width),
            bottom == Float(height)
        {
            return nil
        }
        return PlanRect(
            x: left,
            y: top,
            w: right - left,
            h: bottom - top)
    }

    private func releaseShadow(_ shadow: ShadowDecoration) {
        guard let handle = shadowHandles[shadow] else { return }
        if registry.release(.renderer(handle)) {
            shadowHandles[shadow] = nil
            unsubmittedShadows.remove(shadow)
        }
    }

    private func removeShadow(layerId: UInt64, outputID: UInt64) {
        guard let old = shadowsByLayer[layerId]?.removeValue(forKey: outputID) else { return }
        if shadowsByLayer[layerId]?.isEmpty == true { shadowsByLayer[layerId] = nil }
        releaseShadow(old)
    }

    func produceShadow(
        recorder: nucleus.skia.Recorder, layerId: UInt64, outputID: UInt64,
        shadow: ShadowDecoration
    ) -> UInt64? {
        let start = Trace.enabled ? ContinuousClock.now : nil
        let existing = shadowHandles[shadow]
        defer {
            if let start {
                let ns = elapsedNanoseconds(start, .now)
                if existing != nil {
                    Trace.plot("swift.producer.shadow.hit_ns", ns)
                } else {
                    Trace.plot("swift.producer.shadow.miss_ns", ns)
                }
            }
        }
        let handle: UInt64
        if let existing {
            if shadowsByLayer[layerId]?[outputID] == shadow { return existing }
            registry.retain(.renderer(existing))
            handle = existing
        } else {
            guard let fresh = unsafe rasterizeShadow(shadow, recorder: recorder) else { return nil }
            shadowHandles[shadow] = fresh
            unsubmittedShadows.insert(shadow)
            stats.shadowRepaint += 1
            handle = fresh
        }
        if let old = shadowsByLayer[layerId, default: [:]].updateValue(shadow, forKey: outputID) {
            releaseShadow(old)
        }
        return handle
    }

    private func rasterizeShadow(
        _ shadow: ShadowDecoration, recorder: nucleus.skia.Recorder
    ) -> UInt64? {
        let extended = [shadow.color.x, shadow.color.y, shadow.color.z].contains {
            $0 < 0 || $0 > 1
        }
        let surface = unsafe recorder.makeOffscreenSurface(
            shadow.width, shadow.height, extended ? .extended : .standard)
        guard unsafe surface.isValid() else { return nil }
        let canvas = unsafe surface.getCanvas()
        unsafe canvas.clear(nucleus.skia.Color(r: 0, g: 0, b: 0, a: 0))
        unsafe Self.drawShadow(shadow, on: canvas)
        let image = unsafe surface.snapshotImage()
        guard unsafe image.isValid() else { return nil }
        let handle = registry.allocRendererHandle()
        unsafe registry.register(
            key: .renderer(handle), image: image,
            width: shadow.width, height: shadow.height, contentRevision: handle)
        return handle
    }

    /// Draw `shadow`'s blurred rounded rect onto its cleared cache canvas.
    static func drawShadow(_ shadow: ShadowDecoration, on canvas: nucleus.skia.Canvas) {
        var rect = nucleus.skia.RectF()
        rect.x = shadow.shape.x
        rect.y = shadow.shape.y
        rect.width = shadow.shape.z
        rect.height = shadow.shape.w
        var paint = nucleus.skia.Paint()
        paint.color = nucleus.skia.Color(
            r: shadow.color.x, g: shadow.color.y, b: shadow.color.z, a: shadow.color.w)
        paint.blurSigma = shadow.blurSigma
        let radii = nucleus.skia.RRectRadii(
            topLeft: shadow.cornerRadii.x, topRight: shadow.cornerRadii.y,
            bottomRight: shadow.cornerRadii.z, bottomLeft: shadow.cornerRadii.w)
        unsafe canvas.drawRRect(rect, radii, paint)
    }

}
