internal import NucleusGraphics
// content and blurred shadows into cache textures. Each
// rasterization is keyed by layer, authored content revision, and resolved
// resource dependency revision so unchanged content is suppressed without
// preserving a placeholder after an asynchronous image decode completes; the
// per-frame `ProducerWorkStats` count the repaints vs suppressions.
//
// The work-stats accumulation + the suppression decision are pure and tested
// hardware-independently; the rasterization into a cache surface runs
// best-effort over a real Graphite recorder.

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
        shadowRepaint += other.shadowRepaint
        drawQuad += other.drawQuad
        texturePass += other.texturePass
        invalidate += other.invalidate
    }
}

/// What kind of content a producer rasterizes (selects the work-stat counter).
enum ProducerKind: Hashable {
    case paint
    case shadow
}

struct ProducerCacheKey: Hashable {
    var layerId: UInt64
    var revision: UInt64
    var imageDependencies = PaintImageDependencies()
    var width: Int32
    var height: Int32
    var kind: ProducerKind
    var range: ContentRange = .standard

    /// Local damage describes changes to the drawing. A replacement image
    /// can change pixels anywhere the old recording sampled that handle.
    func canPreservePixels(from previous: ProducerCacheKey) -> Bool {
        layerId == previous.layerId && kind == previous.kind && revision != previous.revision
            && imageDependencies == previous.imageDependencies
            && width == previous.width && height == previous.height && range == previous.range
    }
}

/// A drop-shadow decoration to rasterize: a blurred rounded rect.
struct ShadowDecoration {
    var width: Int32
    var height: Int32
    var shapeRect: PlanRect
    var cornerRadii: Float4
    var blurSigma: Float
    var color: nucleus.skia.Color
}

/// Rasterizes paint/shadow content into cache textures held in a
/// `TextureRegistry`, suppressing re-rasterization of unchanged content.
///
/// A rasterization is recorded, and draws its texture only when the recording
/// that carries it is submitted. One whose recording is discarded leaves the
/// cache, so its content is rasterized again.
final class TextureProducer {
    let registry: TextureRegistry
    private var handlesByKey: [ProducerCacheKey: UInt64] = [:]
    private var keysByLayer: [UInt64: Set<ProducerCacheKey>] = [:]
    private var failedKeys: Set<ProducerCacheKey> = []
    /// The rasterizations no submitted recording carries yet.
    private var unsubmittedKeys: Set<ProducerCacheKey> = []
    private var stats = ProducerWorkStats()

    init(registry: TextureRegistry) {
        self.registry = registry
    }

    func handle(for key: ProducerCacheKey) -> UInt64? { handlesByKey[key] }

    var cachedTextureCount: Int { handlesByKey.count }

    static func supersededKeys(
        in keys: Set<ProducerCacheKey>, replacing key: ProducerCacheKey
    ) -> Set<ProducerCacheKey> {
        Set(
            keys.filter {
                $0.kind == key.kind
                    && ($0.revision != key.revision
                        || $0.imageDependencies != key.imageDependencies)
            })
    }

    /// Reclaim the cache texture for a single layer (its content is gone). Releases
    /// the registry entry (refcount 1 → evict) and drops the mapping. No-op if the
    /// layer has no cached texture.
    func evict(layerId: UInt64) {
        for key in keysByLayer.removeValue(forKey: layerId) ?? [] {
            if let handle = handlesByKey.removeValue(forKey: key) {
                _ = registry.release(.renderer(handle))
            }
        }
        failedKeys = Set(failedKeys.filter { $0.layerId != layerId })
    }

    /// Reclaim cache textures for every layer no longer live in the retained tree.
    /// Called once per render pass with the tree's live-layer set, so a destroyed
    /// layer's paint/decoration texture does not linger for the process lifetime.
    func retainOnly(liveLayerIds: Set<UInt64>) {
        let dead = keysByLayer.keys.filter { !liveLayerIds.contains($0) }
        for layerId in dead { evict(layerId: layerId) }
    }

    /// A submitted recording carried every rasterization made so far: their
    /// textures are drawn.
    func recordingSubmitted() {
        unsubmittedKeys.removeAll(keepingCapacity: true)
    }

    /// The recording that carried the rasterizations made since the last
    /// submitted one was discarded, so their textures hold nothing: release
    /// them. The content they replaced was released when they were made, so
    /// each is next rasterized in full.
    func recordingDiscarded() {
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

    /// Rasterize-or-reuse `layerId`'s content at `revision`. On a cache hit the
    /// work is suppressed and the existing handle returned; otherwise `draw`
    /// paints onto a fresh cache surface, the snapshot is registered, and the
    /// matching repaint counter is bumped. Returns nil only if a needed
    /// rasterization could not allocate a surface (no GPU).
    func produce(
        recorder: nucleus.skia.Recorder, layerId: UInt64, revision: UInt64,
        imageDependencies: PaintImageDependencies = PaintImageDependencies(),
        width: Int32, height: Int32, kind: ProducerKind, range: ContentRange,
        damage: PlanRect? = nil,
        draw: (nucleus.skia.Canvas, PlanRect?) -> Void
    ) -> UInt64? {
        let start = Trace.enabled ? ContinuousClock.now : nil
        var hit = false
        defer {
            if let start {
                let ns = elapsedNanoseconds(start, .now)
                switch (kind, hit) {
                case (.paint, true): Trace.plot("swift.producer.paint.hit_ns", ns)
                case (.paint, false): Trace.plot("swift.producer.paint.miss_ns", ns)
                case (.shadow, true): Trace.plot("swift.producer.shadow.hit_ns", ns)
                case (.shadow, false): Trace.plot("swift.producer.shadow.miss_ns", ns)
                }
            }
        }
        let key = ProducerCacheKey(
            layerId: layerId, revision: revision,
            imageDependencies: imageDependencies,
            width: width, height: height, kind: kind, range: range)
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
            guard damage != nil else { return nil }
            let oldKey = keysByLayer[layerId]?.first(where: key.canPreservePixels)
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
            damage: damage,
            width: width,
            height: height,
            draw: draw)
        if kind == .paint {
            if localized {
                stats.paintPartialRepaint += 1
            } else {
                stats.paintFullRepaint += 1
            }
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
                    && $0.kind == kind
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

        switch kind {
        case .paint: stats.paintRepaint += 1
        case .shadow: stats.shadowRepaint += 1
        }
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
        recorder: nucleus.skia.Recorder,
        production: PaintProduction,
        imageDependencies: PaintImageDependencies = PaintImageDependencies(),
        range: ContentRange,
        resolveImage: (UInt64) -> nucleus.skia.Image?,
        resolveEffect: (UInt64) -> nucleus.skia.RuntimeEffect?
    ) -> UInt64? {
        let content = production.content
        let width = production.width
        let height = production.height
        let sx = content.width > 0 ? Float(width) / content.width : 1
        let sy = content.height > 0 ? Float(height) / content.height : 1
        let rasterDamage = production.localDamage.flatMap {
            Self.rasterDamage(
                $0,
                scaleX: sx,
                scaleY: sy,
                width: width,
                height: height)
        }

        return unsafe produce(
            recorder: recorder, layerId: production.layerID, revision: production.revision,
            imageDependencies: imageDependencies,
            width: width, height: height, kind: .paint, range: range,
            damage: rasterDamage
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

    /// Rasterize a drop-shadow decoration (blurred rounded rect filling the cache).
    func produceShadow(
        recorder: nucleus.skia.Recorder, layerId: UInt64, revision: UInt64, shadow: ShadowDecoration
    ) -> UInt64? {
        let extended = [shadow.color.r, shadow.color.g, shadow.color.b].contains {
            $0 < 0 || $0 > 1
        }
        return unsafe produce(
            recorder: recorder, layerId: layerId, revision: revision,
            width: shadow.width, height: shadow.height, kind: .shadow,
            range: extended ? .extended : .standard
        ) { canvas, _ in
            unsafe Self.drawShadow(shadow, on: canvas)
        }
    }

    /// Draw `shadow`'s blurred rounded rect onto its cleared cache canvas.
    static func drawShadow(_ shadow: ShadowDecoration, on canvas: nucleus.skia.Canvas) {
        var rect = nucleus.skia.RectF()
        rect.x = shadow.shapeRect.x
        rect.y = shadow.shapeRect.y
        rect.width = shadow.shapeRect.w
        rect.height = shadow.shapeRect.h
        var paint = nucleus.skia.Paint()
        paint.color = shadow.color
        paint.blurSigma = shadow.blurSigma
        let radii = nucleus.skia.RRectRadii(
            topLeft: shadow.cornerRadii.0, topRight: shadow.cornerRadii.1,
            bottomRight: shadow.cornerRadii.2, bottomLeft: shadow.cornerRadii.3)
        unsafe canvas.drawRRect(rect, radii, paint)
    }

}
