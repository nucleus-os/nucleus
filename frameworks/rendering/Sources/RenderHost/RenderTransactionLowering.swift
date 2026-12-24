// The layers→render producer feed (Swift-direct).
//
// `RenderTransactionLowering` lowers a `Layers.LayerTransactionBatch` into a
// `RenderModel.Transaction` ready to fold into a `RetainedTreeStore`.
//
// Scope mirrors the retained-model `Transaction` boundary (see
// `RenderTransactionApply.swift`): only created/inserted/removed/detached/
// property updates and compositor-side animation records are lowered.
//
// The field mappings, the default-action compound-frame decomposition, the
// backdrop-attachment derivation, and the content/shadow/visual-style deltas
// cover create/insert/property-update. Double-domain authoring values must be
// finite and representable in the renderer's Float domain.

package import Layers
package import RenderModel
import NucleusComposition
import NucleusGraphics

package enum RenderTransactionLowering {
    /// Lower one committed layers transaction into a render-model transaction
    /// (minus the commit-sink push, which the `RenderCommitSink` performs).
    package static func lower(
        _ batch: Layers.LayerTransactionBatch
    ) -> RenderModel.Transaction {
        let contextId = RenderModel.ContextID(raw: batch.contextID.rawValue)
        var txn = RenderModel.Transaction(contextId: contextId)
        txn.revision = UInt64(batch.revision)
        txn.groupId = batch.groupID
        txn.groupSeq = batch.groupSequence
        txn.completionToken = batch.completionToken

        for (id, descriptor) in batch.created {
            txn.created.append(lowerCreated(id, descriptor, contextId: contextId))
        }
        for entry in batch.inserted {
            txn.inserted.append(
                RenderModel.LayerInserted(
                    nodeId: entry.layer.rawValue,
                    parentId: entry.parent?.rawValue ?? 0,
                    index: entry.index
                ))
        }
        for id in batch.removed {
            txn.removed.append(RenderModel.LayerRemoved(nodeId: id.rawValue))
        }
        for id in batch.detached {
            txn.detached.append(RenderModel.LayerDetached(nodeId: id.rawValue))
        }
        for (layer, properties) in batch.propertyUpdates {
            txn.propertyUpdates.append(lowerPropertyUpdate(layer, properties, contextId: contextId))
        }
        for (layer, animation) in batch.animationsAdded {
            guard
                let lowered = lowerAnimation(
                    animation,
                    layerID: layer.rawValue,
                    transactionID: batch.transactionID,
                    inheritedCompletionToken: batch.completionToken
                )
            else {
                continue
            }
            txn.animationsAdded.append(lowered)
        }
        for removal in batch.animationsRemoved {
            guard let keyPath = lowerAnimationKeyPath(removal.keyPath) else { continue }
            txn.animationsRemoved.append(
                RenderModel.AnimationRemoval(
                    layerId: removal.layer.rawValue,
                    keyPath: keyPath
                ))
        }
        for change in batch.linkChanges {
            txn.linkChanges.append(
                RenderModel.PropertyLinkChange(
                    layer: change.layer.rawValue, property: change.property, link: change.link))
        }
        return txn
    }

    private static func lowerAnimation(
        _ animation: Layers.Animation,
        layerID: UInt64,
        transactionID: UInt64,
        inheritedCompletionToken: UInt64
    ) -> RenderModel.AnimationRecord? {
        guard let keyPath = lowerAnimationKeyPath(animation.keyPath) else {
            return nil
        }
        var loweredAnimation: RenderModel.Animation
        if keyPath == .transform {
            guard case .transform(let authoredFrom) = animation.fromEndpoint,
                case .transform(let authoredTo) = animation.toEndpoint
            else { return nil }
            let from = makeRenderTransform(authoredFrom)
            let to = makeRenderTransform(authoredTo)
            switch animation.curve {
            case .spring(let stiffness, let damping, let mass, _):
                loweredAnimation = .springTransform(
                    RenderModel.SpringTransformAnimation(
                        fromValue: from,
                        toValue: to,
                        mass: mass,
                        stiffness: stiffness,
                        damping: damping
                    ))
            case .linear:
                loweredAnimation = .basicTransform(
                    RenderModel.BasicTransformAnimation(
                        fromValue: from,
                        toValue: to,
                        duration: animation.duration,
                        timingFunction: .linear
                    ))
            case .bezier(let p1x, let p1y, let p2x, let p2y):
                loweredAnimation = .basicTransform(
                    RenderModel.BasicTransformAnimation(
                        fromValue: from,
                        toValue: to,
                        duration: animation.duration,
                        timingFunction: makeRenderTimingFunction(
                            p1x: p1x, p1y: p1y, p2x: p2x, p2y: p2y)
                    ))
            }
        } else {
            guard case .scalar(let authoredFrom) = animation.fromEndpoint,
                case .scalar(let authoredTo) = animation.toEndpoint
            else { return nil }
            let from = renderFloat(authoredFrom)
            let to = renderFloat(authoredTo)
            if let track = animation.scroll {
                loweredAnimation = .scroll(
                    RenderModel.ScrollAnimation(keyPath: keyPath, track: track))
            } else {
                switch animation.curve {
                case .spring(let stiffness, let damping, let mass, let initialVelocity):
                    loweredAnimation = .spring(
                        RenderModel.SpringAnimation(
                            keyPath: keyPath,
                            fromValue: from,
                            toValue: to,
                            mass: mass,
                            stiffness: stiffness,
                            damping: damping,
                            initialVelocity: initialVelocity
                        ))
                case .linear:
                    loweredAnimation = .basic(
                        RenderModel.BasicAnimation(
                            keyPath: keyPath,
                            fromValue: from,
                            toValue: to,
                            duration: animation.duration,
                            timingFunction: .linear
                        ))
                case .bezier(let p1x, let p1y, let p2x, let p2y):
                    loweredAnimation = .basic(
                        RenderModel.BasicAnimation(
                            keyPath: keyPath,
                            fromValue: from,
                            toValue: to,
                            duration: animation.duration,
                            timingFunction: makeRenderTimingFunction(
                                p1x: p1x, p1y: p1y, p2x: p2x, p2y: p2y)
                        ))
                }
            }
        }
        if let begin = animation.beginNanoseconds {
            loweredAnimation.setBeginTime(Double(begin) / 1_000_000_000)
        }
        return RenderModel.AnimationRecord(
            id: RenderModel.AnimationID(raw: animation.id),
            layerId: layerID,
            animation: loweredAnimation,
            completionToken: RenderModel.CompletionToken(
                raw: animation.completionToken != 0
                    ? animation.completionToken
                    : inheritedCompletionToken
            ),
            transactionId: transactionID,
            // An animation without a time of its own begins at the first
            // presentation that evaluates it: the target of the frame that
            // commits it, or the next one.
            beginTimePending: animation.beginNanoseconds == nil
        )
    }

    private static func makeRenderTimingFunction(
        p1x: Float, p1y: Float, p2x: Float, p2y: Float
    ) -> RenderModel.TimingFunction {
        RenderModel.TimingFunction(
            c1x: p1x,
            c1y: p1y,
            c2x: p2x,
            c2y: p2y
        )
    }

    private static func lowerAnimationKeyPath(
        _ keyPath: NucleusComposition.LayerAnimationKeyPath
    ) -> RenderModel.RenderAnimationKeyPath? {
        switch keyPath {
        case .none: nil
        case .opacity: .opacity
        case .cornerRadius: .cornerRadius
        case .positionX: .positionX
        case .positionY: .positionY
        case .boundsW: .boundsWidth
        case .boundsH: .boundsHeight
        case .anchorPointX: .anchorPointX
        case .anchorPointY: .anchorPointY
        case .scrollOffsetX: .scrollOffsetX
        case .scrollOffsetY: .scrollOffsetY
        case .transform: .transform
        case .borderTopWidth, .borderRightWidth,
            .borderBottomWidth, .borderLeftWidth:
            nil
        }
    }

    // MARK: - Created

    /// Decomposes the authored frame into renderer `position` + `bounds`;
    /// `anchorPoint` is fixed to (0, 0) on creation.
    private static func lowerCreated(
        _ id: Layers.LayerID,
        _ descriptor: Layers.LayerDescriptor,
        contextId: RenderModel.ContextID
    ) -> RenderModel.LayerCreated {
        let frame = descriptor.frame
        let frameW = renderFloat(frame.width)
        let frameH = renderFloat(frame.height)
        return RenderModel.LayerCreated(
            nodeId: id.rawValue,
            kind: lowerLayerKind(descriptor, frameW: frameW, frameH: frameH, contextId: contextId),
            role: descriptor.role,
            backdropAttachment: lowerBackdropAttachment(
                contextId: contextId,
                effect: descriptor.backdropMaterial,
                groupId: descriptor.backdropGroupID,
                frameWidth: frameW,
                frameHeight: frameH
            ),
            position: RenderModel.Point2D(x: renderFloat(frame.x), y: renderFloat(frame.y)),
            anchorPoint: RenderModel.Point2D(x: 0, y: 0),
            opacity: descriptor.isHidden ? 0 : renderFloat(descriptor.opacity),
            bounds: RenderModel.Bounds(w: frameW, h: frameH),
            visualStyle: initialVisualStyle(descriptor),
            initialContent: lowerInitialContent(descriptor.initialContent)
        )
    }

    /// `.backdrop` carries the material role plus a rounded shape from the frame;
    /// `.host` carries the target context; everything else is a plain container.
    private static func lowerLayerKind(
        _ descriptor: Layers.LayerDescriptor,
        frameW: Float,
        frameH: Float,
        contextId: RenderModel.ContextID
    ) -> RenderModel.LayerKind {
        switch descriptor.kind {
        case .backdrop:
            let effect = descriptor.backdropMaterial
            let params = RenderModel.BackdropKindParams(
                materialRole: lowerBackdropMaterialRole(
                    contextId: contextId, material: effect.material),
                shape: .rrect(
                    rect: (0, 0, frameW, frameH),
                    radii: uniformRadii(renderFloat(effect.cornerRadius))
                )
            )
            return .backdrop(params)
        case .host:
            let target = descriptor.targetContextID?.rawValue ?? 0
            return .remoteHost(RenderModel.ContextID(raw: target))
        case .none, .container:
            return .container
        }
    }

    // MARK: - Property update

    /// Lowers every producer-side sparse property into its retained renderer
    /// counterpart, including default-action frame decomposition and resource
    /// content changes.
    private static func lowerPropertyUpdate(
        _ layer: Layers.LayerID,
        _ p: Layers.LayerPropertyUpdate,
        contextId: RenderModel.ContextID
    ) -> RenderModel.LayerPropertyUpdate {
        var update = RenderModel.LayerPropertyUpdate(nodeId: layer.rawValue)

        if let opacity = p.opacity {
            update.opacity = renderFloat(opacity)
        } else if let hidden = p.isHidden, hidden {
            update.opacity = 0
        }

        if let effect = p.backdropMaterial {
            let style = makeRenderVisualStyle(effect)
            update.backgroundColor = style.backgroundColor
            update.cornerRadii = style.cornerRadii
            update.backdropAttachment = .some(
                lowerBackdropAttachment(
                    contextId: contextId,
                    effect: effect,
                    groupId: p.backdropGroupID ?? 0,
                    frameWidth: renderFloat(p.bounds?.width ?? 0),
                    frameHeight: renderFloat(p.bounds?.height ?? 0)
                ))
        }
        update.backdropGroupID = p.backdropGroupID

        if let shadow = p.shadow {
            update.shadow = lowerShadowDelta(shadow)
        }

        let isDefaultAction = p.actionPolicy == .default
        update.usesDefaultOpacityAction =
            isDefaultAction && (p.opacity != nil || p.isHidden != nil)
        if let position = p.position, let bounds = p.bounds, isDefaultAction {
            let x = renderFloat(position.x)
            let y = renderFloat(position.y)
            let w = renderFloat(bounds.width)
            let h = renderFloat(bounds.height)
            update.frame = RenderModel.Frame(left: x, top: y, right: x + w, bottom: y + h)
            update.usesDefaultFrameAction = true
        } else {
            if let position = p.position {
                update.position = RenderModel.Point2D(
                    x: renderFloat(position.x), y: renderFloat(position.y))
            }
            if let bounds = p.bounds {
                update.bounds = RenderModel.Bounds(
                    w: renderFloat(bounds.width), h: renderFloat(bounds.height))
            }
        }

        if let anchor = p.anchorPoint {
            update.anchorPoint = RenderModel.Point2D(
                x: renderFloat(anchor.x), y: renderFloat(anchor.y))
        }
        if let transform = p.transform {
            update.transform = makeRenderTransform(transform)
        }
        if let scroll = p.scrollOffset {
            update.scrollOffset = RenderModel.Point2D(
                x: renderFloat(scroll.x), y: renderFloat(scroll.y))
        }
        update.resizing = p.resizing
        update.framesClient = p.framesClient
        update.foregroundVibrancy = p.foregroundVibrancy
        if let radii = p.cornerRadii {
            update.cornerRadii = (radii.tl, radii.tr, radii.br, radii.bl)
        }
        update.borderTop = p.borderTop
        update.borderRight = p.borderRight
        update.borderBottom = p.borderBottom
        update.borderLeft = p.borderLeft
        if let clipMutation = p.clip {
            switch clipMutation {
            case .set(let authoredClip):
                update.clip = .some(lowerClip(authoredClip))
            case .clear:
                update.clip = .some(nil)
            }
        }
        if let content = p.content {
            update.content = lowerContentDelta(content)
            update.contentDamage = p.contentDamage?.map {
                RenderModel.RenderRect(
                    x: renderFloat($0.x),
                    y: renderFloat($0.y),
                    w: renderFloat($0.width),
                    h: renderFloat($0.height))
            }
        }
        if let sample = p.contentSample {
            update.contentSample = lowerContentSample(sample)
        }
        if let backgroundEffect = p.backgroundEffect {
            update.backgroundEffect = backgroundEffect
        }
        if let regions = p.backgroundEffectRegions {
            update.backgroundEffectRegions = lowerBackgroundEffectRegions(regions)
        }
        return update
    }

    // MARK: - Content

    /// A zero resource handle lowers to `.none`.
    private static func lowerInitialContent(_ content: Layers.LayerContent)
        -> RenderModel.InitialContent
    {
        switch content {
        case .paint(let content):
            return content.handle == 0
                ? .none : .paint(RenderModel.PaintContentHandle(raw: content.handle))
        case .external(let content):
            return content.handle == 0
                ? .none
                : .external(
                    RenderModel.ClientSurfaceID(
                        raw: UInt32(truncatingIfNeeded: content.handle)))
        case .snapshot(let content):
            return content.handle == 0
                ? .none : .snapshot(RenderModel.SnapshotHandle(raw: content.handle))
        case .none:
            return .none
        }
    }

    /// A zero resource handle lowers to `.none`.
    private static func lowerContentDelta(_ content: Layers.LayerContent)
        -> RenderModel.ContentDelta
    {
        switch content {
        case .none:
            return .none
        case .paint(let content):
            return content.handle == 0
                ? .none : .paint(RenderModel.PaintContentHandle(raw: content.handle))
        case .external(let content):
            return content.handle == 0
                ? .none
                : .external(
                    RenderModel.ClientSurfaceID(
                        raw: UInt32(truncatingIfNeeded: content.handle)))
        case .snapshot(let content):
            return content.handle == 0
                ? .none : .snapshot(RenderModel.SnapshotHandle(raw: content.handle))
        }
    }

    private static func lowerContentSample(_ s: Layers.ContentSample)
        -> RenderModel.ContentSample
    {
        RenderModel.ContentSample(
            sourceSurfaceId: s.sourceSurfaceID,
            srcOrigin: (s.srcX, s.srcY),
            srcSize: (s.srcWidth, s.srcHeight),
            transform: s.transform,
            logicalSize: RenderModel.Bounds(w: s.logicalWidth, h: s.logicalHeight),
            opaqueFullSurface: s.opaqueFullSurface
        )
    }

    private static func lowerBackgroundEffectRegions(
        _ regions: Layers.BackgroundEffectRegions
    )
        -> RenderModel.BackgroundEffectRegions
    {
        RenderModel.BackgroundEffectRegions(
            rects: regions.rects.prefix(RenderModel.BackgroundEffectRegions.maxRects).map {
                RenderModel.BackgroundEffectRect(
                    x: $0.x, y: $0.y, w: $0.width, h: $0.height)
            },
            wholeSurface: regions.wholeSurface)
    }

    // MARK: - Shadow / visual style

    private static func initialVisualStyle(
        _ descriptor: Layers.LayerDescriptor
    ) -> RenderModel.VisualStyle? {
        var style: RenderModel.VisualStyle?
        if descriptor.backdropMaterial.material != .none {
            style = makeRenderVisualStyle(descriptor.backdropMaterial)
        }
        if case .set(let shadow) = lowerShadowDelta(descriptor.shadow) {
            var resolved = style ?? RenderModel.VisualStyle()
            resolved.shadow = shadow
            style = resolved
        }
        return style
    }

    /// CALayer-style effective alpha is opacity × color.a; a nonpositive result
    /// clears the renderer shadow so the decoration cache frees its texture.
    private static func lowerShadowDelta(_ shadow: Layers.Shadow)
        -> RenderModel.ShadowDelta
    {
        let effectiveAlpha = renderFloat(shadow.opacity * Double(shadow.color.a))
        if effectiveAlpha <= 0 { return .clear }
        return .set(
            RenderModel.LayerShadow(
                offsetX: renderFloat(shadow.offsetX),
                offsetY: renderFloat(shadow.offsetY),
                blurRadius: renderFloat(shadow.blurRadius),
                spreadRadius: 0,
                cornerRadius: renderFloat(shadow.cornerRadius),
                color: NucleusGraphics.Color(
                    r: shadow.color.r,
                    g: shadow.color.g,
                    b: shadow.color.b,
                    a: effectiveAlpha, in: .extendedSRGB)
            ))
    }

    /// The fill rounds to the same per-corner shape as the backdrop: explicit
    /// shape radii win over the uniform `cornerRadius`. Background fill is
    /// normalized black at the material opacity.
    private static func makeRenderVisualStyle(_ effect: Layers.BackdropMaterial)
        -> RenderModel.VisualStyle
    {
        let shapeRadii = lowerEffectShapeRadii(effect)
        let hasShapeRadii =
            shapeRadii.0 > 0 || shapeRadii.1 > 0 || shapeRadii.2 > 0 || shapeRadii.3 > 0
        let cornerRadii =
            hasShapeRadii ? shapeRadii : uniformRadii(renderFloat(effect.cornerRadius))
        return RenderModel.VisualStyle(
            backgroundColor: NucleusGraphics.Color(
                0, 0, 0,
                effect.clearBlurSigma == nil && effect.material != .none
                    ? renderFloat(effect.opacity) : 0),
            cornerRadii: cornerRadii,
            shadow: nil
        )
    }

    // MARK: - Backdrop attachment

    /// Returns `nil` only when the authored material is `.none`. `.default` is
    /// a real catalog role and retains a backdrop attachment.
    private static func lowerBackdropAttachment(
        contextId: RenderModel.ContextID,
        effect: Layers.BackdropMaterial,
        groupId: UInt64,
        frameWidth: Float,
        frameHeight: Float
    ) -> RenderModel.BackdropAttachment? {
        if effect.material == .none { return nil }
        let role = lowerBackdropMaterialRole(contextId: contextId, material: effect.material)
        return RenderModel.BackdropAttachment(
            materialRole: role,
            clearBlurSigma: effect.clearBlurSigma,
            blendingMode: effect.blendingMode,
            state: effect.state,
            appearance: effect.appearance,
            emphasized: effect.emphasized,
            mask: lowerBackdropMask(effect),
            shape: lowerEffectShape(effect, frameWidth: frameWidth, frameHeight: frameHeight),
            tint: effect.tint,
            opacity: renderFloat(effect.opacity),
            groupId: groupId
        )
    }

    /// `.default` derives from context: the shell-overlay slot maps to
    /// `.shellOverlay`; every other context maps to `.default`. `.none` has no
    /// renderer material role because it is lowered as an absent attachment.
    private static func lowerBackdropMaterialRole(
        contextId: RenderModel.ContextID,
        material: Layers.BackdropMaterialKind
    ) -> RenderModel.BackdropMaterialRole {
        switch material {
        case .sidebar: return .sidebar
        case .hudWindow: return .hudWindow
        case .menu: return .menu
        case .popover: return .popover
        case .titlebar: return .titlebar
        case .sheet: return .sheet
        case .headerView: return .headerView
        case .selection: return .selection
        case .underWindowBackground: return .underWindowBackground
        case .underPageBackground: return .underPageBackground
        case .fullScreenUi: return .fullScreenUI
        case .toolTip: return .toolTip
        case .windowBackground: return .windowBackground
        case .contentBackground: return .contentBackground
        case .shellOverlay: return .shellOverlay
        case .default:
            return contextId == RenderModel.shellOverlayContextId ? .shellOverlay : .default
        case .none:
            preconditionFailure("an absent backdrop material has no renderer role")
        }
    }

    private static func lowerBackdropMask(_ effect: Layers.BackdropMaterial)
        -> RenderModel.BackdropMask
    {
        switch effect.maskKind {
        case .roundedRect: return .roundedRect(renderFloat(effect.cornerRadius))
        case .image:
            return effect.maskImageHandle == 0
                ? .none : .image(RenderModel.SnapshotHandle(raw: effect.maskImageHandle))
        case .none: return .none
        }
    }

    /// A zero shape rect falls back to the frame
    /// rect; `.none` shape kind picks rrect when any radius is set, else rect.
    private static func lowerEffectShape(
        _ effect: Layers.BackdropMaterial,
        frameWidth: Float,
        frameHeight: Float
    ) -> RenderModel.EffectShape {
        let shapeRect = effect.shapeRect
        let rect: RenderModel.Float4 =
            (shapeRect.z > 0 && shapeRect.w > 0)
            ? (shapeRect.x, shapeRect.y, shapeRect.z, shapeRect.w)
            : (0, 0, frameWidth, frameHeight)
        let radii = lowerEffectShapeRadii(effect)
        switch effect.shapeKind {
        case .rect:
            return .rect(rect)
        case .rrect:
            return .rrect(rect: rect, radii: radii)
        case .none:
            if radii.0 > 0 || radii.1 > 0 || radii.2 > 0 || radii.3 > 0 {
                return .rrect(rect: rect, radii: radii)
            }
            return .rect(rect)
        }
    }

    /// The explicit per-corner shape radius
    /// run wins if any lane is positive; otherwise the uniform scalar `cornerRadius`
    /// (clamped to `>= 0`).
    private static func lowerEffectShapeRadii(_ effect: Layers.BackdropMaterial)
        -> RenderModel.Float4
    {
        let r = effect.shapeRadius
        if r.x > 0 || r.y > 0 || r.z > 0 || r.w > 0 {
            return (r.x, r.y, r.z, r.w)
        }
        return uniformRadii(max(0, renderFloat(effect.cornerRadius)))
    }

    // MARK: - Geometry

    private static func renderFloat(_ value: Double) -> Float {
        let narrowed = Float(value)
        precondition(
            value.isFinite && narrowed.isFinite,
            "render scalar must be finite and representable as Float"
        )
        return narrowed
    }

    private static func makeRenderTransform(
        _ t: Layers.GeometryTransform
    ) -> RenderModel.M44 {
        RenderModel.M44(
            SIMD4(renderFloat(t.m00), renderFloat(t.m01), renderFloat(t.m02), renderFloat(t.m03)),
            SIMD4(renderFloat(t.m10), renderFloat(t.m11), renderFloat(t.m12), renderFloat(t.m13)),
            SIMD4(renderFloat(t.m20), renderFloat(t.m21), renderFloat(t.m22), renderFloat(t.m23)),
            SIMD4(renderFloat(t.m30), renderFloat(t.m31), renderFloat(t.m32), renderFloat(t.m33)))
    }

    /// Only an explicit clear removes a clip. Collapse an empty clip to a
    /// point so even a rotated bounding box stays empty.
    private static func lowerClip(
        _ value: Layers.ClipOp
    ) -> RenderModel.RenderClip {
        let empty = value.rect.z <= 0 || value.rect.w <= 0
        return RenderModel.RenderClip(
            rect: (value.rect.x, value.rect.y, empty ? 0 : value.rect.z, empty ? 0 : value.rect.w),
            radii: (value.radii.x, value.radii.y, value.radii.z, value.radii.w),
            antiAlias: value.antiAlias,
            transform: .from3x3(value.transform)
        )
    }

    private static func uniformRadii(_ r: Float) -> RenderModel.Float4 {
        (r, r, r, r)
    }
}
