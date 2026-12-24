// Retained-layer geometry and per-node model/presentation state.

package import NucleusGraphics

// MARK: - Geometry

/// 4×4 transform, column-major as Skia's `SkM44`: column `c3` carries the
/// translation. The columns are stored inline, so composing transforms
/// allocates nothing.
package struct M44: Equatable, Sendable {
    package var c0: SIMD4<Float>
    package var c1: SIMD4<Float>
    package var c2: SIMD4<Float>
    package var c3: SIMD4<Float>

    package init(
        _ c0: SIMD4<Float>, _ c1: SIMD4<Float>, _ c2: SIMD4<Float>, _ c3: SIMD4<Float>
    ) {
        self.c0 = c0
        self.c1 = c1
        self.c2 = c2
        self.c3 = c3
    }

    package static let identity = M44(
        SIMD4(1, 0, 0, 0),
        SIMD4(0, 1, 0, 0),
        SIMD4(0, 0, 1, 0),
        SIMD4(0, 0, 0, 1))
}

/// Layer logical size. Mirrors `Bounds`.
package struct Bounds: Equatable, Sendable {
    package var w: Float = 0
    package var h: Float = 0

    package init(w: Float = 0, h: Float = 0) {
        self.w = w
        self.h = h
    }
}

/// 2D point. Mirrors `Point2D`. Default anchor is (0.5, 0.5).
package struct Point2D: Equatable, Sendable {
    package var x: Float = 0
    package var y: Float = 0

    package init(x: Float = 0, y: Float = 0) {
        self.x = x
        self.y = y
    }
}

/// Axis-aligned rectangle in the renderer's `Float` coordinate domain.
package struct RenderRect: Equatable, Sendable {
    package var x: Float = 0
    package var y: Float = 0
    package var w: Float = 0
    package var h: Float = 0

    package init(x: Float = 0, y: Float = 0, w: Float = 0, h: Float = 0) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

/// Composition-time clip in the renderer's tuple-based Float domain.
package struct RenderClip: Equatable, Sendable {
    package var rect: Float4
    package var radii: Float4
    package var antiAlias: Bool
    package var transform: M44

    package init(rect: Float4, radii: Float4, antiAlias: Bool, transform: M44) {
        self.rect = rect
        self.radii = radii
        self.antiAlias = antiAlias
        self.transform = transform
    }

    package static func == (lhs: RenderClip, rhs: RenderClip) -> Bool {
        float4Equal(lhs.rect, rhs.rect) && float4Equal(lhs.radii, rhs.radii)
            && lhs.antiAlias == rhs.antiAlias && lhs.transform == rhs.transform
    }
}

// MARK: - Model state (producer side)

/// Producer-authored layer geometry/opacity/clip. Mirrors `ModelProperties`.
package struct ModelProperties: Equatable, Sendable {
    package var position = Point2D()
    package var anchorPoint = Point2D(x: 0.5, y: 0.5)
    package var transform = M44.identity
    package var opacity: Float = 1.0
    package var clip: RenderClip?
    package var bounds = Bounds()
    package var scrollOffset = Point2D()
    /// How the layer follows its parent's presented bounds; the presentation
    /// walk resolves it at every frame.
    package var resizing: LayerResizing = .none
    /// Whether the layer is a window around a client's buffer, whose pixels
    /// follow its size alone.
    package var framesClient = false

    package init(
        position: Point2D = Point2D(),
        anchorPoint: Point2D = Point2D(x: 0.5, y: 0.5),
        transform: M44 = M44.identity,
        opacity: Float = 1.0,
        clip: RenderClip? = nil,
        bounds: Bounds = Bounds(),
        scrollOffset: Point2D = Point2D(),
        resizing: LayerResizing = .none
    ) {
        self.position = position
        self.anchorPoint = anchorPoint
        self.transform = transform
        self.opacity = opacity
        self.clip = clip
        self.bounds = bounds
        self.scrollOffset = scrollOffset
        self.resizing = resizing
    }
}

/// Producer-authored retained model state for a node. Mirrors `ModelState`.
package struct ModelState: Equatable, Sendable {
    package var properties = ModelProperties()
    package var visualStyle: VisualStyle?
    /// `none` for pure structural layers; otherwise paint/external/snapshot.
    package var content: LayerContent = .none

    package init(
        properties: ModelProperties = ModelProperties(),
        visualStyle: VisualStyle? = nil,
        content: LayerContent = .none
    ) {
        self.properties = properties
        self.visualStyle = visualStyle
        self.content = content
    }

    /// Releases content back to `none`. Mirrors `ModelState.deinit` (value-type
    /// here, so this is an explicit reset rather than a destructor).
    package mutating func reset() {
        content = .none
    }
}

// MARK: - Presentation state (renderer side)

/// Animation-driven overrides applied over `ModelProperties` at composition
/// time. Each `nil` field falls through to the model. Mirrors
/// `PresentationOverride`.
package struct PresentationOverride: Equatable, Sendable {
    /// The presented value of the layer's `transform` property while a
    /// `.transform` animation runs. It replaces the model's transform.
    package var transform: M44?
    /// The compositor-effect transform the component animations
    /// (`.transformScaleX` and the other translation, rotation, and scale
    /// components) compose, applied on top of the presented `transform`. An
    /// effect scales whatever transform the layer presents, so it never
    /// replaces it.
    package var componentTransform: M44?
    package var opacity: Float?
    package var position: Point2D?
    package var bounds: Bounds?
    package var anchorPoint: Point2D?
    package var scrollOffset: Point2D?
    /// Uniform corner-radius override applied to all four corners while the
    /// rasterized fill stays based on the model's per-corner radii.
    package var cornerRadiusUniform: Float?

    package init(
        transform: M44? = nil,
        componentTransform: M44? = nil,
        opacity: Float? = nil,
        position: Point2D? = nil,
        bounds: Bounds? = nil,
        anchorPoint: Point2D? = nil,
        scrollOffset: Point2D? = nil,
        cornerRadiusUniform: Float? = nil
    ) {
        self.transform = transform
        self.componentTransform = componentTransform
        self.opacity = opacity
        self.position = position
        self.bounds = bounds
        self.anchorPoint = anchorPoint
        self.scrollOffset = scrollOffset
        self.cornerRadiusUniform = cornerRadiusUniform
    }

    /// Whether every field falls through to the model.
    package var isEmpty: Bool { self == PresentationOverride() }
}

/// Whether this layer has a renderable backing yet. Mirrors
/// `PresentationReadiness`.
package enum PresentationReadiness: Sendable {
    case noBacking
    case backingReady
}

/// Pixel source rect + logical size used to sample one side of a presentation
/// transition. Mirrors `ContentSample`.
package struct ContentSample: Equatable, Sendable {
    package var sourceSurfaceId: UInt64 = 0
    package var srcOrigin: (Float, Float) = (0, 0)
    package var srcSize: (Float, Float) = (0, 0)
    package var transform = BufferTransform.none
    package var logicalSize = Bounds()
    package var opaqueFullSurface: Bool = false

    package init(
        sourceSurfaceId: UInt64 = 0,
        srcOrigin: (Float, Float) = (0, 0),
        srcSize: (Float, Float) = (0, 0),
        transform: BufferTransform = .none,
        logicalSize: Bounds = Bounds(),
        opaqueFullSurface: Bool = false
    ) {
        self.sourceSurfaceId = sourceSurfaceId
        self.srcOrigin = srcOrigin
        self.srcSize = srcSize
        self.transform = transform
        self.logicalSize = logicalSize
        self.opaqueFullSurface = opaqueFullSurface
    }

    package static func == (lhs: ContentSample, rhs: ContentSample) -> Bool {
        lhs.sourceSurfaceId == rhs.sourceSurfaceId && lhs.srcOrigin == rhs.srcOrigin
            && lhs.srcSize == rhs.srcSize && lhs.transform == rhs.transform
            && lhs.logicalSize == rhs.logicalSize
            && lhs.opaqueFullSurface == rhs.opaqueFullSurface
    }
}

/// One background-effect region rect. Mirrors `BackgroundEffectRect`.
package struct BackgroundEffectRect: Equatable, Sendable {
    package var x: Float = 0
    package var y: Float = 0
    package var w: Float = 0
    package var h: Float = 0

    package init(x: Float = 0, y: Float = 0, w: Float = 0, h: Float = 0) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

/// The background-effect regions of a layer: up to `maxRects`, or the whole
/// surface when `wholeSurface` is set or there are none.
package struct BackgroundEffectRegions: Equatable, Sendable {
    package static let maxRects = 8

    package var rects: [BackgroundEffectRect]
    package var wholeSurface: Bool

    package init(rects: [BackgroundEffectRect] = [], wholeSurface: Bool = false) {
        self.rects = rects
        self.wholeSurface = wholeSurface
    }
}

/// Renderer-authoritative per-node presentation state. Mirrors
/// `PresentationState`.
package struct PresentationState: Equatable, Sendable {
    package var override_: PresentationOverride?
    /// What the layer's links give it, above the override and the model.
    package var linked = LinkedValues()
    package var readiness: PresentationReadiness = .noBacking
    /// Renderer-authoritative content mirrored from `model.content`.
    package var content: LayerContent = .none
    package var contentSample = ContentSample()
    package var backgroundEffect: Bool = false
    package var backgroundEffectRegions = BackgroundEffectRegions()

    package init(
        override_: PresentationOverride? = nil,
        readiness: PresentationReadiness = .noBacking,
        content: LayerContent = .none,
        contentSample: ContentSample = ContentSample(),
        backgroundEffect: Bool = false,
        backgroundEffectRegions: BackgroundEffectRegions = BackgroundEffectRegions()
    ) {
        self.override_ = override_
        self.readiness = readiness
        self.content = content
        self.contentSample = contentSample
        self.backgroundEffect = backgroundEffect
        self.backgroundEffectRegions = backgroundEffectRegions
    }
}

// MARK: - Effective accessors (presentation override → model fallback)

/// The `effective*` precedence: each reads what a link gives the property,
/// then the presentation override (set by an in-flight animation), then the
/// model.
package enum EffectiveLayer: Sendable {
    /// The presented value of the `transform` property, without the effect
    /// components composed on top of it.
    package static func transform(model: ModelProperties, presentation: PresentationState) -> M44 {
        if let ov = presentation.override_, let t = ov.transform { return t }
        return model.transform
    }

    /// The transform the layer draws with: the linked and then the effect
    /// components composed on the presented `transform`.
    package static func composedTransform(
        model: ModelProperties, presentation: PresentationState
    ) -> M44 {
        let base = transform(model: model, presentation: presentation)
        let components = presentation.override_?.componentTransform
        let effect = components.map { $0.concat(base) } ?? base
        guard let linked = presentation.linked.transform else { return effect }
        return linked.concat(effect)
    }

    package static func bounds(model: ModelProperties, presentation: PresentationState) -> Bounds {
        let base = presentation.override_?.bounds ?? model.bounds
        guard !presentation.linked.isEmpty else { return base }
        return Bounds(
            w: presentation.linked[.width] ?? base.w, h: presentation.linked[.height] ?? base.h)
    }

    package static func position(model: ModelProperties, presentation: PresentationState) -> Point2D
    {
        let base = presentation.override_?.position ?? model.position
        guard !presentation.linked.isEmpty else { return base }
        return Point2D(
            x: presentation.linked[.positionX] ?? base.x,
            y: presentation.linked[.positionY] ?? base.y)
    }

    package static func anchorPoint(model: ModelProperties, presentation: PresentationState)
        -> Point2D
    {
        if let ov = presentation.override_, let a = ov.anchorPoint { return a }
        return model.anchorPoint
    }

    package static func opacity(model: ModelProperties, presentation: PresentationState) -> Float {
        presentation.linked[.opacity] ?? presentation.override_?.opacity ?? model.opacity
    }

    package static func scrollOffset(model: ModelProperties, presentation: PresentationState)
        -> Point2D
    {
        let base = presentation.override_?.scrollOffset ?? model.scrollOffset
        guard !presentation.linked.isEmpty else { return base }
        return Point2D(
            x: presentation.linked[.scrollOffsetX] ?? base.x,
            y: presentation.linked[.scrollOffsetY] ?? base.y)
    }

    /// Per-corner radii at composition time. The override is uniform-only (one
    /// scalar applied to all four corners); per-corner asymmetry comes from the
    /// model's visual style.
    package static func cornerRadii(model: ModelState, presentation: PresentationState) -> Float4 {
        if let r = presentation.linked[.cornerRadius]
            ?? presentation.override_?.cornerRadiusUniform
        {
            return (r, r, r, r)
        }
        if let vs = model.visualStyle { return vs.cornerRadii }
        return (0, 0, 0, 0)
    }
}

// MARK: - Content-sample resolution

/// Resolved sampling geometry for a content texture. Mirrors
/// `ResolvedContentSample`.
package struct ResolvedContentSample: Equatable, Sendable {
    package var srcOrigin: (Float, Float)
    package var srcSize: (Float, Float)
    package var logicalW: Double
    package var logicalH: Double

    package init(
        srcOrigin: (Float, Float), srcSize: (Float, Float), logicalW: Double, logicalH: Double
    ) {
        self.srcOrigin = srcOrigin
        self.srcSize = srcSize
        self.logicalW = logicalW
        self.logicalH = logicalH
    }

    package static func == (lhs: ResolvedContentSample, rhs: ResolvedContentSample) -> Bool {
        lhs.srcOrigin == rhs.srcOrigin && lhs.srcSize == rhs.srcSize && lhs.logicalW == rhs.logicalW
            && lhs.logicalH == rhs.logicalH
    }
}

/// Resolve a `ContentSample` against a texture's pixel dimensions and logical
/// fallbacks: a non-positive source size falls back to the whole texture, and a
/// non-positive logical size falls back to the supplied logical size, then to
/// the source size (min 1). Pure. Mirrors `resolveContentSample`.
package func resolveContentSample(
    _ sample: ContentSample,
    textureWidth: UInt32,
    textureHeight: UInt32,
    fallbackLogicalW: Double,
    fallbackLogicalH: Double
) -> ResolvedContentSample {
    var srcOrigin = sample.srcOrigin
    var srcSize = sample.srcSize
    if srcSize.0 <= 0 || srcSize.1 <= 0 {
        srcOrigin = (0, 0)
        srcSize = (Float(textureWidth), Float(textureHeight))
    }
    var logicalW = Double(sample.logicalSize.w)
    var logicalH = Double(sample.logicalSize.h)
    if logicalW <= 0 { logicalW = fallbackLogicalW }
    if logicalH <= 0 { logicalH = fallbackLogicalH }
    if logicalW <= 0 { logicalW = max(1.0, Double(srcSize.0)) }
    if logicalH <= 0 { logicalH = max(1.0, Double(srcSize.1)) }
    return ResolvedContentSample(
        srcOrigin: srcOrigin, srcSize: srcSize, logicalW: logicalW, logicalH: logicalH)
}
