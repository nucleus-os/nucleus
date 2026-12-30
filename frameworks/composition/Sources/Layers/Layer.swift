internal import NucleusGeometry
package import NucleusAnimation
package import NucleusComposition
package import NucleusGraphics

package struct LayerID: RawRepresentable, Hashable, Sendable, Equatable {
    package var rawValue: UInt64

    package init(rawValue: UInt64) {
        self.rawValue = rawValue
    }
}

// Values that pass unchanged through authoring and commit use the shared leaf
// vocabulary. Producer-owned composites remain in Layers.
package typealias LayerKind = NucleusComposition.LayerKind
package typealias LayerRole = NucleusComposition.LayerRole
package typealias ActionPolicy = NucleusComposition.ActionPolicy
package typealias ForegroundVibrancyMode = NucleusComposition.ForegroundVibrancyMode
package typealias AutoresizingMask = NucleusComposition.AutoresizingMask
package typealias LayerResizing = NucleusComposition.LayerResizing

package struct LayerDescriptor: Sendable, Equatable {
    package var kind: LayerKind
    package var role: LayerRole
    package var frame: GeometryRect
    package var opacity: Double
    package var isHidden: Bool
    package var backdropMaterial: BackdropMaterial
    package var backdropGroupID: UInt64
    package var shadow: Shadow
    package var targetContextID: ContextID?
    package var initialContent: LayerContent

    package init(
        kind: LayerKind = .container,
        role: LayerRole = .generic,
        frame: GeometryRect = .zero,
        opacity: Double = 1,
        isHidden: Bool = false,
        backdropMaterial: BackdropMaterial = .none,
        backdropGroupID: UInt64 = 0,
        shadow: Shadow = .none,
        targetContextID: ContextID? = nil,
        initialContent: LayerContent = .none
    ) {
        self.kind = kind
        self.role = role
        self.frame = frame
        self.opacity = opacity
        self.isHidden = isHidden
        self.backdropMaterial = backdropMaterial
        self.backdropGroupID = backdropGroupID
        self.shadow = shadow
        self.targetContextID = targetContextID
        self.initialContent = initialContent
    }
}

/// Per-corner radii bundle. One mask bit gates all four. Layered on top
/// of the layer's clip / decoration shape.
package struct CornerRadii: Sendable, Equatable {
    package var tl: Float, tr: Float, br: Float, bl: Float

    package static let zero = CornerRadii(uniform: 0)

    package init(tl: Float, tr: Float, br: Float, bl: Float) {
        self.tl = tl
        self.tr = tr
        self.br = br
        self.bl = bl
    }

    package init(uniform: Float) {
        self.init(tl: uniform, tr: uniform, br: uniform, bl: uniform)
    }
}

/// The part of a buffer a layer shows, in the buffer's own pixels, and the
/// size it shows it at.
package struct ContentSample: Sendable, Equatable {
    package var sourceSurfaceID: UInt64
    package var srcX: Float
    package var srcY: Float
    package var srcWidth: Float
    package var srcHeight: Float
    package var transform: BufferTransform
    package var logicalWidth: Float
    package var logicalHeight: Float
    package var opaqueFullSurface: Bool

    package init(
        sourceSurfaceID: UInt64 = 0,
        srcX: Float = 0,
        srcY: Float = 0,
        srcWidth: Float = 0,
        srcHeight: Float = 0,
        transform: BufferTransform = .none,
        logicalWidth: Float = 0,
        logicalHeight: Float = 0,
        opaqueFullSurface: Bool = false
    ) {
        self.sourceSurfaceID = sourceSurfaceID
        self.srcX = srcX
        self.srcY = srcY
        self.srcWidth = srcWidth
        self.srcHeight = srcHeight
        self.transform = transform
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.opaqueFullSurface = opaqueFullSurface
    }
}

package struct BackgroundEffectRect: Sendable, Equatable {
    package var x: Float
    package var y: Float
    package var width: Float
    package var height: Float

    package init(x: Float = 0, y: Float = 0, width: Float = 0, height: Float = 0) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

package struct BackgroundEffectRegions: Sendable, Equatable {
    package var rects: [BackgroundEffectRect]
    package var wholeSurface: Bool

    package init(rects: [BackgroundEffectRect] = [], wholeSurface: Bool = false) {
        self.rects = rects
        self.wholeSurface = wholeSurface
    }
}

/// An authored clip mutation. Absence from `LayerPropertyUpdate` means no
/// change; clearing is explicit rather than represented by a degenerate rectangle.
package enum ClipMutation: Sendable, Equatable {
    case set(ClipOp)
    case clear
}

/// Sparse property mutation. A non-`nil` field replaces that property.
/// Compound frame writes expand to synchronized `position` + `bounds`
/// mutations before commit.
package struct LayerPropertyUpdate: Sendable, Equatable {
    package var opacity: Double?
    package var isHidden: Bool?
    package var actionPolicy: ActionPolicy
    package var foregroundVibrancy: ForegroundVibrancyMode?
    package var backdropMaterial: BackdropMaterial?
    package var backdropGroupID: UInt64?
    package var shadow: Shadow?
    package var position: GeometryPoint?
    package var bounds: GeometrySize?
    package var anchorPoint: GeometryPoint?
    package var scrollOffset: GeometryPoint?
    /// How the layer follows its superlayer's presented bounds. A layer
    /// starts with `.none`.
    package var resizing: LayerResizing?
    /// Whether the layer is a window around a client's buffer, which has the
    /// whole pixels nearest its size wherever it lies. Any other layer's edges
    /// each move to the nearest pixel. A layer starts without it.
    package var framesClient: Bool?
    package var transform: GeometryTransform?
    package var clip: ClipMutation?
    package var cornerRadii: CornerRadii?
    package var borderTop: BorderEdge?
    package var borderRight: BorderEdge?
    package var borderBottom: BorderEdge?
    package var borderLeft: BorderEdge?
    package var content: LayerContent?
    /// Layer-local logical region whose pixels changed with `content`.
    ///
    /// `nil` means the complete content bounds. The field is meaningful only
    /// when `content` is present; keeping it on the content update makes damage
    /// a per-layer publication fact rather than metadata baked into a reusable
    /// paint registration.
    package var contentDamage: [GeometryRect]?
    package var contentSample: ContentSample?
    package var backgroundEffect: Bool?
    package var backgroundEffectRegions: BackgroundEffectRegions?

    package init(
        isHidden: Bool? = nil,
        opacity: Double? = nil,
        backdropMaterial: BackdropMaterial? = nil,
        backdropGroupID: UInt64? = nil,
        shadow: Shadow? = nil,
        actionPolicy: ActionPolicy = .none,
        foregroundVibrancy: ForegroundVibrancyMode? = nil,
        position: GeometryPoint? = nil,
        bounds: GeometrySize? = nil,
        anchorPoint: GeometryPoint? = nil,
        scrollOffset: GeometryPoint? = nil,
        resizing: LayerResizing? = nil,
        framesClient: Bool? = nil,
        transform: GeometryTransform? = nil,
        clip: ClipMutation? = nil,
        cornerRadii: CornerRadii? = nil,
        borderTop: BorderEdge? = nil,
        borderRight: BorderEdge? = nil,
        borderBottom: BorderEdge? = nil,
        borderLeft: BorderEdge? = nil,
        content: LayerContent? = nil,
        contentDamage: [GeometryRect]? = nil,
        contentSample: ContentSample? = nil,
        backgroundEffect: Bool? = nil,
        backgroundEffectRegions: BackgroundEffectRegions? = nil
    ) {
        self.opacity = opacity
        self.isHidden = isHidden
        self.actionPolicy = actionPolicy
        self.foregroundVibrancy = foregroundVibrancy
        self.backdropMaterial = backdropMaterial
        self.backdropGroupID = backdropGroupID
        self.shadow = shadow
        self.position = position
        self.bounds = bounds
        self.anchorPoint = anchorPoint
        self.scrollOffset = scrollOffset
        self.resizing = resizing
        self.framesClient = framesClient
        self.transform = transform
        self.clip = clip
        self.cornerRadii = cornerRadii
        self.borderTop = borderTop
        self.borderRight = borderRight
        self.borderBottom = borderBottom
        self.borderLeft = borderLeft
        self.content = content
        self.contentDamage = contentDamage
        self.contentSample = contentSample
        self.backgroundEffect = backgroundEffect
        self.backgroundEffectRegions = backgroundEffectRegions
    }

    /// Producer-side convenience that decomposes a frame rect into a
    /// position + bounds pair.
    package static func decomposedFrame(_ rect: GeometryRect, actionPolicy: ActionPolicy = .none)
        -> LayerPropertyUpdate
    {
        LayerPropertyUpdate(
            actionPolicy: actionPolicy,
            position: GeometryPoint(x: rect.x, y: rect.y),
            bounds: GeometrySize(width: rect.width, height: rect.height)
        )
    }
}

package enum LayerMutation: Sendable, Equatable {
    case created(LayerID, LayerDescriptor)
    case inserted(layer: LayerID, parent: LayerID?, index: UInt32)
    case removed(LayerID)
    case detached(LayerID)
    case properties(layer: LayerID, LayerPropertyUpdate)
    case animationAdded(layer: LayerID, Animation)
    case animationRemoved(layer: LayerID, LayerAnimationKeyPath)
    /// What a property follows from now on; nil means nothing.
    case linkChanged(layer: LayerID, LinkedProperty, PropertyLink?)
}

extension LayerMutation {
    package func retainResourceHandles() {
        switch self {
        case .created(_, let descriptor):
            descriptor.initialContent.retainHandle()
        case .properties(_, let update):
            update.content?.retainHandle()
        case .inserted, .removed, .detached, .animationAdded, .animationRemoved,
            .linkChanged:
            break
        }
    }

    package func releaseResourceHandles() {
        switch self {
        case .created(_, let descriptor):
            descriptor.initialContent.releaseHandle()
        case .properties(_, let update):
            update.content?.releaseHandle()
        case .inserted, .removed, .detached, .animationAdded, .animationRemoved,
            .linkChanged:
            break
        }
    }

    package static func releaseResourceHandles(in mutations: [LayerMutation]) {
        for mutation in mutations {
            mutation.releaseResourceHandles()
        }
    }
}

@MainActor
package class Layer: ~Sendable {
    /// Borrowed owning context.
    ///
    /// The context retains every live layer. A layer must not be used after its
    /// context is released; keeping only a layer reference does not extend the
    /// native commit sink or context lifetime.
    package unowned let context: Context
    package let id: LayerID
    package private(set) var descriptor: LayerDescriptor
    package private(set) weak var parent: Layer?
    package private(set) var sublayers: [Layer]
    private var sublayerIndices: [LayerID: Int]

    package init(context: Context, id: LayerID, descriptor: LayerDescriptor) {
        self.context = context
        self.id = id
        self.descriptor = descriptor
        self.descriptor.initialContent.retainHandle()
        self.sublayers = []
        self.sublayerIndices = [:]
    }

    deinit {
        descriptor.initialContent.releaseHandle()
    }

    package var frame: GeometryRect { descriptor.frame }
    package var opacity: Double { descriptor.opacity }
    package var isHidden: Bool { descriptor.isHidden }

    /// CALayer-style split shadow accessors. Each setter writes the
    /// matching component of the layer's `Shadow` composite and commits a
    /// property update. To set multiple shadow properties atomically, use
    /// `setProperties(.init(shadow: ...))` or batch in a `LayerTransaction`.
    package var shadowColor: Color { descriptor.shadow.color }
    package var shadowOpacity: Double { descriptor.shadow.opacity }
    package var shadowOffset: GeometrySize {
        GeometrySize(
            width: descriptor.shadow.offsetX,
            height: descriptor.shadow.offsetY
        )
    }
    package var shadowRadius: Double { descriptor.shadow.blurRadius }

    package func setShadowColor(_ color: Color) throws(LayerError) {
        try setShadow(descriptor.shadow.withColor(color))
    }

    package func setShadowOpacity(_ opacity: Double) throws(LayerError) {
        try setShadow(descriptor.shadow.withOpacity(opacity))
    }

    package func setShadowOffset(_ offset: GeometrySize) throws(LayerError) {
        try setShadow(descriptor.shadow.withOffset(x: offset.width, y: offset.height))
    }

    package func setShadowRadius(_ radius: Double) throws(LayerError) {
        try setShadow(descriptor.shadow.withBlurRadius(radius))
    }

    private func setShadow(_ next: Shadow) throws(LayerError) {
        guard next != descriptor.shadow else { return }
        try setProperties(LayerPropertyUpdate(shadow: next))
    }

    package func setProperties(_ properties: LayerPropertyUpdate) throws(LayerError) {
        var transaction = LayerTransaction(context: context)
        try transaction.setProperties(properties, for: self)
        try transaction.commit()
    }

    /// Producer-side convenience: writes `position` + `bounds` in one
    /// transaction. This follows `CALayer`'s frame behavior by expanding into
    /// `position` + `bounds` writes underneath.
    package func setFrame(_ rect: GeometryRect) throws(LayerError) {
        try setProperties(.decomposedFrame(rect))
    }

    package func apply(_ properties: LayerPropertyUpdate) {
        // Decomposed position+bounds writes mirror back into the
        // descriptor's `frame` so `Layer.frame` reads still report the
        // producer-authored geometry.
        if let position = properties.position {
            descriptor.frame.x = position.x
            descriptor.frame.y = position.y
        }
        if let bounds = properties.bounds {
            descriptor.frame.width = bounds.width
            descriptor.frame.height = bounds.height
        }
        if let isHidden = properties.isHidden {
            descriptor.isHidden = isHidden
        }
        if let opacity = properties.opacity {
            descriptor.opacity = opacity
        }
        if let backdropMaterial = properties.backdropMaterial {
            descriptor.backdropMaterial = backdropMaterial
        }
        if let backdropGroupID = properties.backdropGroupID {
            descriptor.backdropGroupID = backdropGroupID
        }
        if let shadow = properties.shadow {
            descriptor.shadow = shadow
        }
        if let content = properties.content { applyContent(content) }
    }

    package func applyContent(_ content: LayerContent) {
        content.retainHandle()
        descriptor.initialContent.releaseHandle()
        descriptor.initialContent = content
    }

    package func attach(to parent: Layer?, at index: UInt32) {
        detach()
        self.parent = parent
        guard let parent else {
            return
        }
        let clamped = min(Int(index), parent.sublayers.count)
        if clamped == parent.sublayers.endIndex {
            parent.sublayers.append(self)
        } else {
            parent.sublayers.insert(self, at: clamped)
        }
        parent.reindexSublayers(startingAt: clamped)
    }

    package func detach() {
        if let parent {
            guard let index = parent.sublayerIndices[id] else {
                preconditionFailure("attached layer is absent from its parent index")
            }
            parent.sublayers.remove(at: index)
            parent.sublayerIndices[id] = nil
            parent.reindexSublayers(startingAt: index)
        }
        parent = nil
    }

    private func reindexSublayers(startingAt start: Int) {
        guard start < sublayers.endIndex else { return }
        sublayerIndices.reserveCapacity(sublayers.count)
        for index in start..<sublayers.endIndex {
            sublayerIndices[sublayers[index].id] = index
        }
    }
}
