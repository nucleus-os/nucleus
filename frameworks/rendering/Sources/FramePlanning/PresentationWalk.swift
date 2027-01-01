// A single target walk resolves inherited properties and emits visible operations.
// Standalone consumers can supply a tree directly for a one-shot evaluation.
package import RenderModel

internal import struct NucleusGeometry.Rect
internal import struct NucleusGraphics.Color

extension CompiledView {
    package func buildFramePlan(
        damage: [UInt64: DamageState]? = nil,
        target: RenderTarget, frame: FrameInfo,
        rootContexts: [ContextID] = [compositorContextId],
        rootLayerIDs: [UInt64]? = nil,
        lockContexts: Set<ContextID>? = nil, sampleTime: (() -> UInt64)? = nil
    ) -> FramePlan {
        PresentationWalk.emit(
            tree: tree, compiled: self, damage: damage, target: target, frame: frame,
            rootContexts: rootContexts, rootLayerIDs: rootLayerIDs, lockContexts: lockContexts,
            sampleTime: sampleTime)
    }
}

package enum PresentationWalk {
    /// Walk `tree` from its roots and produce a complete FramePlan onto `target`.
    ///
    /// `lockContexts` is the session-lock security boundary at the single scanout
    /// choke point: when non-nil, the compositor is locked and only content whose
    /// owning context is in the set — the mapped ext-session-lock surfaces on this
    /// output — may reach the plan. An empty set blanks the output entirely. This is
    /// authority-independent: the overlay, wallpaper, cursor-layer, and every other
    /// window are suppressed regardless of which authority authored them, because
    /// they live outside the allowed lock contexts. The opaque ground is the frame's
    /// black clear (`FrameDriver`). `nil` is the normal, unlocked composition.
    package static func buildFramePlan(
        tree: LayerTree, damage: [UInt64: DamageState]? = nil,
        target: RenderTarget, frame: FrameInfo,
        rootContexts: [ContextID] = [compositorContextId],
        rootLayerIDs: [UInt64]? = nil,
        lockContexts: Set<ContextID>? = nil, sampleTime: (() -> UInt64)? = nil
    ) -> FramePlan {
        emit(
            tree: tree, compiled: nil, damage: damage, target: target, frame: frame,
            rootContexts: rootContexts, rootLayerIDs: rootLayerIDs, lockContexts: lockContexts,
            sampleTime: sampleTime)
    }

    fileprivate static func emit(
        tree: LayerTree, compiled: CompiledView?, damage: [UInt64: DamageState]? = nil,
        target: RenderTarget, frame: FrameInfo,
        rootContexts: [ContextID] = [compositorContextId],
        rootLayerIDs: [UInt64]? = nil,
        lockContexts: Set<ContextID>? = nil, sampleTime: (() -> UInt64)? = nil
    ) -> FramePlan {
        var plan = lower(
            tree: tree, compiled: compiled, damage: damage, target: target, frame: frame,
            rootContexts: rootContexts, rootLayerIDs: rootLayerIDs, lockContexts: lockContexts)
        plan.cullOccludedOps(sampleTime: sampleTime)
        return plan
    }

    /// Every operation the layers of `tree` draw on `target`, in order and
    /// before any is left out for lying outside it or under another.
    static func lower(
        tree: LayerTree, compiled: CompiledView? = nil, damage: [UInt64: DamageState]? = nil,
        target: RenderTarget, frame: FrameInfo,
        rootContexts: [ContextID] = [compositorContextId],
        rootLayerIDs: [UInt64]? = nil, lockContexts: Set<ContextID>? = nil
    ) -> FramePlan {
        var frame = frame
        frame.width = target.pixelSize.width
        frame.height = target.pixelSize.height
        var plan = FramePlan(frame)
        var contextStack: [ContextID] = []
        for rootContext in rootContexts {
            guard !contextStack.contains(rootContext) else { continue }
            contextStack.append(rootContext)
            let entryRoots =
                rootLayerIDs?.filter {
                    tree.contains($0, in: rootContext)
                } ?? tree.roots(for: rootContext)
            for rootId in entryRoots {
                walk(
                    tree, compiled, rootId, .identity, 1.0, .none, nil, [], target, &plan,
                    &contextStack, lockContexts, damage, atRest: true
                )
            }
            _ = contextStack.popLast()
        }
        return plan
    }

    /// Recompute affected branches through their actual parents. Reading
    /// ancestors again keeps resizing, scrolling, clips and alignment on the
    /// same path as a full walk. Siblings outside the paths stay untouched.
    static func lowerChanges(
        _ changed: Set<UInt64>, scene: CompiledView, target: RenderTarget,
        frame: FrameInfo, entries: Set<UInt64>?, damage: [UInt64: DamageState]?
    ) -> FramePlan? {
        var paths: [UInt64: LayerOrder] = [:]
        var roots: [UInt64] = []
        var seen: Set<UInt64> = []
        for id in changed {
            var current = id
            while seen.insert(current).inserted {
                guard case .known(let parent) = scene.tree.layers.parent(of: current) else {
                    return nil
                }
                guard entries?.contains(current) != true, let parent else {
                    if let entries, !entries.contains(current) { return nil }
                    roots.append(current)
                    break
                }
                // A changed parent walks all its children in scene order.
                // It will find its own route to the selected root.
                if changed.contains(parent) { break }
                paths[parent, default: []].insert(current, at: 0)
                current = parent
            }
        }
        var frame = frame
        frame.width = target.pixelSize.width
        frame.height = target.pixelSize.height
        var plan = FramePlan(frame)
        var contexts: [ContextID] = []
        for id in roots {
            walk(
                scene.tree, scene, id, .identity, 1, .none, nil, [], target,
                &plan, &contexts, nil, damage, atRest: true, paths: paths)
        }
        guard plan.work.visited == plan.appearances.count + plan.ancestors else { return nil }
        plan.work.lowered = plan.ops.count
        return plan
    }

    private static func walk(
        _ tree: LayerTree, _ compiled: CompiledView?,
        _ layerId: UInt64,
        _ parentMatrix: M44,
        _ parentOpacity: Float,
        _ parentClip: ClipState,
        _ parentFrame: ParentFrame?,
        _ vibrancyStack: [UInt64],
        _ target: RenderTarget,
        _ plan: inout FramePlan,
        _ contextStack: inout [ContextID],
        _ lockContexts: Set<ContextID>?,
        _ damage: [UInt64: DamageState]?,
        origin parentOrigin: AlignedOrigin? = nil,
        atRest parentAtRest: Bool, paths: [UInt64: LayerOrder]? = nil
    ) {
        plan.work.visited += 1
        guard var layer = tree.get(layerId) else { return }
        let record = compiled?.records[layerId]
        if let damage { layer.damage = damage[layerId] ?? DamageState() }
        let layerOpacity = layer.effectiveOpacity()
        // A layer is at rest while neither it nor anything containing it is
        // animating; only then does it align to the output's pixels.
        let atRest = parentAtRest && !layer.isInMotion
        let grid = PixelGrid(target)
        guard
            let input = lowerLayerInput(
                layerId: layerId, layer: layer, parentMatrix: parentMatrix,
                parentOpacity: parentOpacity, parentClip: parentClip,
                parentFrame: parentFrame, layerOpacity: layerOpacity,
                grid: grid, origin: parentOrigin, atRest: atRest, compiled: record,
                preparedClip: layer.model.properties.clip == nil ? nil : compiled?.clips[layerId]
            )
        else { return }
        let frame = ParentFrame(model: layer.model.properties.bounds, presented: input.bounds)
        let outerWindow = plan.window
        if layer.role.isWindow { plan.beginWindow(of: layerId) }
        defer { plan.endWindow(in: outerWindow) }

        if case .remoteHost(let targetContextId) = layer.kind {
            expandRemoteHost(
                tree, compiled, host: input, frame: frame, targetContextId: targetContextId,
                vibrancyStack: vibrancyStack, target: target, plan: &plan,
                contextStack: &contextStack, lockContexts: lockContexts, damage: damage,
                atRest: atRest)
            return
        }

        // Session-lock content gate: the current context is the top of the stack (the
        // directly presented root context), so any content
        // authored directly into the root or a non-lock context is suppressed while
        // locked. Content inside an allowed lock context (entered through its host in
        // `expandRemoteHost`) still emits.
        let selected = paths?[layerId]
        if selected != nil { plan.ancestors += 1 }
        let emitting =
            selected == nil
            && (lockContexts.map { $0.contains(contextStack.last ?? compositorContextId) } ?? true)

        if emitting {
            plan.beginAppearance(of: layerId, content: contentChange(layer, input, target))
        }

        var childStack = vibrancyStack
        // Client blur protocols describe regions in surface-local logical units.
        // Lower them through the same world transform and clip as the surface
        // content so window chrome offsets, fractional scale, and animation cannot
        // leave the sampled background behind the client pixels.
        if emitting && layer.presentation.backgroundEffect {
            emitSurfaceBackgroundEffect(layer, input, target, &plan)
        }
        // Backdrop attachment: emit its blur band and become the active vibrancy
        // group for descendant content.
        if let attachment = layer.backdropAttachment {
            let groupId = record?.group ?? (attachment.groupId != 0 ? attachment.groupId : layerId)
            if emitting { emitBackdrop(layer, input, attachment, groupId, target, &plan) }
            childStack.append(groupId)
        }

        if emitting {
            // The shadow decoration draws beneath the content.
            emitShadow(layer, input, target, &plan)
            // Background and borders draw above the shadow and below content.
            emitVisualStyle(layer, input, target, &plan)
            // Resolved content.
            emitContent(layer, input, vibrancyStack, target, &plan)
        }

        // Children compose against the scrolled matrix; this layer's own
        // content, drawn above, does not.
        let childMatrix = layerContentMatrix(input.worldMatrix, layer, compiled: record)
        let childOrigin = input.origin?.scrolled(
            by: record?.scroll ?? layer.effectiveScrollOffset(), on: grid)
        for childId in selected ?? layer.children {
            walk(
                tree, compiled, childId, childMatrix, input.combinedOpacity, input.clip, frame,
                childStack,
                target, &plan, &contextStack, lockContexts, damage, origin: childOrigin,
                atRest: atRest, paths: selected == nil ? nil : paths)
        }
    }

    private static func expandRemoteHost(
        _ tree: LayerTree, _ compiled: CompiledView?,
        host input: LayerInput,
        frame: ParentFrame,
        targetContextId: ContextID,
        vibrancyStack: [UInt64],
        target: RenderTarget,
        plan: inout FramePlan,
        contextStack: inout [ContextID],
        lockContexts: Set<ContextID>?,
        damage: [UInt64: DamageState]?,
        atRest: Bool
    ) {
        guard targetContextId.raw != 0, !contextStack.contains(targetContextId) else { return }
        // Session-lock host gate: while locked, only follow hosts into allowed lock
        // contexts. A non-lock window's host is never expanded, so its whole subtree
        // is unreachable — the walk cannot compose it even in principle.
        if let lockContexts, !lockContexts.contains(targetContextId) { return }
        let roots = tree.roots(for: targetContextId)
        guard !roots.isEmpty else { return }

        contextStack.append(targetContextId)
        defer { _ = contextStack.popLast() }

        for rootId in roots {
            walk(
                tree, compiled, rootId, input.worldMatrix, input.combinedOpacity,
                input.clip, frame, vibrancyStack, target, &plan, &contextStack, lockContexts,
                damage, origin: input.origin,
                atRest: atRest)
        }
    }

    /// The layer's visible footprint projected to target-physical pixels.
    static func physicalRect(_ input: LayerInput, _ target: RenderTarget) -> PlanRect? {
        guard let visible = input.visibleRect, visible.width > 0, visible.height > 0 else {
            return nil
        }
        let frac = target.fractionalScale
        return PlanRect(
            x: Float(logicalToTargetPhysicalX(target, visible.x)),
            y: Float(logicalToTargetPhysicalY(target, visible.y)),
            w: Float(visible.width * frac),
            h: Float(visible.height * frac))
    }

    /// The rounded-clip mask for a layer's content (nil when no corner is rounded).
    private static func maskRRect(
        _ layer: Layer, _ input: LayerInput, _ dst: PlanRect, _ target: RenderTarget
    )
        -> RRectMask?
    {
        let radii = layer.effectiveCornerRadii()
        if radii.0 == 0 && radii.1 == 0 && radii.2 == 0 && radii.3 == 0 { return nil }
        let s = Float(target.fractionalScale)
        return RRectMask(rect: dst, radii: (radii.0 * s, radii.1 * s, radii.2 * s, radii.3 * s))
    }

    /// Map the layer's content to a (role, texture handle); nil for `.none`.
    private static func contentTexture(_ content: LayerContent) -> (
        role: TextureQuadRole, handle: PlanTextureHandle
    )? {
        switch content {
        case .none: return nil
        case .paint(let h): return (.paint, PlanTextureHandle(raw: h.raw))
        case .external(let s): return (.content, PlanTextureHandle(raw: UInt64(s.raw)))
        case .snapshot(let h): return (.snapshot, PlanTextureHandle(raw: h.raw))
        }
    }

    /// The foreground-vibrancy reference for a content draw under `vibrancyStack`,
    /// or nil when the layer opts out or no ancestor backdrop group exists.
    private static func vibrancy(_ layer: Layer, _ vibrancyStack: [UInt64]) -> ForegroundVibrancy? {
        guard let group = vibrancyStack.last else { return nil }
        switch layer.foregroundVibrancy {
        case .none: return nil
        case .light: return ForegroundVibrancy(backdropGroupId: group, variant: .light)
        case .dark: return ForegroundVibrancy(backdropGroupId: group, variant: .dark)
        case .inherit: return ForegroundVibrancy(backdropGroupId: group, variant: .light)
        }
    }

    private static func emitContent(
        _ layer: Layer, _ input: LayerInput, _ vibrancyStack: [UInt64], _ target: RenderTarget,
        _ plan: inout FramePlan
    ) {
        guard let content = contentTexture(layer.content) else { return }
        let sample = layer.presentation.contentSample
        if sample.srcSize.0 > 0, sample.srcSize.1 > 0,
            sample.logicalSize.w > 0, sample.logicalSize.h > 0
        {
            let kind: TextureContentKind =
                content.role == .content ? .waylandExternal : .compositorExternal
            var quad = lowerTextureQuad(
                target, input,
                TextureContent(
                    texture: content.handle, kind: kind, role: content.role,
                    srcOriginX: Double(sample.srcOrigin.0), srcOriginY: Double(sample.srcOrigin.1),
                    srcWidth: Double(sample.srcSize.0), srcHeight: Double(sample.srcSize.1),
                    transform: sample.transform, logicalSize: sample.logicalSize,
                    opaqueFullSurface: sample.opaqueFullSurface))
            if content.role == .paint {
                quad?.localPaintDamage = PaintDamage(layer.damage)
            }
            quad?.foregroundVibrancy = vibrancy(layer, vibrancyStack)
            if let quad { plan.appendTextureQuad(quad) }
            return
        }

        guard var dst = physicalRect(input, target) else { return }
        // Paint without an explicit sample uses the entire backing. Keep
        // its mapping and corner mask fixed as the visible area changes.
        var full = dst
        if content.role == .paint {
            full = planRectFromLogicalRect(target, input.layerRect)
            if input.aligned {
                // Whole pixels, without the logical round trip's float error.
                let whole = PlanRect(
                    x: full.x.rounded(), y: full.y.rounded(), w: full.w.rounded(),
                    h: full.h.rounded())
                if dst == full { dst = whole }
                full = whole
            }
        }
        plan.appendTextureQuad(
            TextureQuad(
                layerId: input.layerId, role: content.role, texture: content.handle,
                dst: dst, unclippedPaintDestination: full == dst ? nil : full, src: nil,
                alpha: input.combinedOpacity,
                maskRRect: maskRRect(layer, input, full, target),
                foregroundVibrancy: vibrancy(layer, vibrancyStack),
                localPaintDamage: content.role == .paint
                    ? PaintDamage(layer.damage)
                    : nil))
    }

    /// What the layer's content changed on the target: its paint damage through
    /// the transform and clip its content draws with, or all of it where that
    /// is not known.
    ///
    /// A client's damage already has the pixels that filtering its buffer
    /// reaches. A painting's has only what was drawn, and its pixels are this
    /// target's.
    private static func contentChange(
        _ layer: Layer, _ input: LayerInput, _ target: RenderTarget
    ) -> DrawnAppearance.ContentChange {
        guard layer.damage.flags.content else { return .none }
        guard let damage = layer.damage.localContentRects else { return .all }
        let isPaint = contentTexture(layer.content)?.role == .paint
        let scale = Float(target.fractionalScale)
        // Off the pixel grid the painting is filtered, or drawn there without
        // an image. Either blends one pixel more: of the image or the target.
        let blended: Float = isPaint && !input.aligned ? 1 : 0
        func shown(_ rect: RenderRect) -> RenderRect? {
            intersectRect(rect, RenderRect(x: 0, y: 0, w: input.bounds.w, h: input.bounds.h))
        }
        var areas: [RegionRect] = []
        for rect in damage {
            guard var changed = shown(rect) else { continue }
            if isPaint, scale > 0 {
                let pixels = rect.paintedPixels(at: scale)
                changed =
                    shown(
                        RenderRect(
                            x: (pixels.x - blended) / scale, y: (pixels.y - blended) / scale,
                            w: (pixels.w + 2 * blended) / scale,
                            h: (pixels.h + 2 * blended) / scale)) ?? changed
            }
            let mapped = input.worldMatrix.mapRect(changed.x, changed.y, changed.w, changed.h)
            // Damage the layer's clip hides changes nothing on the target.
            guard
                let clipped = clipLayerRect(
                    input.clip,
                    LogicalRect(
                        x: Double(mapped.x), y: Double(mapped.y), width: Double(mapped.w),
                        height: Double(mapped.h)))
            else { continue }
            let area = planRectFromLogicalRect(target, clipped)
            guard
                let pixels = PlanRect(
                    x: area.x - blended, y: area.y - blended, w: area.w + 2 * blended,
                    h: area.h + 2 * blended
                ).outwardRect
            else { return .all }
            areas.append(pixels)
        }
        // Content that says it changed, and names nothing the layer shows, is
        // not believed.
        return areas.isEmpty ? .all : .within(areas)
    }

    private static func emitBackdrop(
        _ layer: Layer, _ input: LayerInput, _ attachment: BackdropAttachment, _ groupId: UInt64,
        _ target: RenderTarget, _ plan: inout FramePlan
    ) {
        guard let region = physicalRect(input, target) else { return }
        let radii = layer.effectiveCornerRadii()
        let s = Float(target.fractionalScale)
        let shape: EffectShape =
            (radii.0 == 0 && radii.1 == 0 && radii.2 == 0 && radii.3 == 0)
            ? .rect((region.x, region.y, region.w, region.h))
            : .rrect(
                rect: (region.x, region.y, region.w, region.h),
                radii: (radii.0 * s, radii.1 * s, radii.2 * s, radii.3 * s))
        plan.appendBackdropExecSpec(
            ExecSpec(
                clearBlurSigma: attachment.clearBlurSigma.map { $0 * s },
                layerId: input.layerId,
                groupId: groupId,
                blendingMode: attachment.blendingMode,
                region: region,
                shape: shape,
                mask: attachment.mask,
                tintRgba: tintComponents(attachment.tint, &plan),
                tintBlend: attachment.tint.a,
                alpha: layer.effectiveMaterialOpacity() * input.combinedOpacity,
                blur: target.materialBlur.scaled(by: target.fractionalScale),
                foregroundVariant: attachment.appearance == .dark ? .dark : .light))
    }

    private static func emitSurfaceBackgroundEffect(
        _ layer: Layer, _ input: LayerInput, _ target: RenderTarget, _ plan: inout FramePlan
    ) {
        let regions = layer.presentation.backgroundEffectRegions
        var localRects: [(Float, Float, Float, Float)] = []
        if regions.wholeSurface || regions.rects.isEmpty {
            localRects.append((0, 0, input.bounds.w, input.bounds.h))
        } else {
            localRects.reserveCapacity(regions.rects.count)
            for rect in regions.rects where rect.w > 0 && rect.h > 0 {
                localRects.append((rect.x, rect.y, rect.w, rect.h))
            }
        }

        let scale = target.fractionalScale
        for (index, local) in localRects.enumerated() {
            let mapped = input.worldMatrix.mapRect(local.0, local.1, local.2, local.3)
            let logical = LogicalRect(
                x: Double(mapped.x), y: Double(mapped.y),
                width: Double(mapped.w), height: Double(mapped.h))
            guard let visible = clipLayerRect(input.clip, logical),
                visible.width > 0, visible.height > 0
            else { continue }
            let physical = PlanRect(
                x: Float(logicalToTargetPhysicalX(target, visible.x)),
                y: Float(logicalToTargetPhysicalY(target, visible.y)),
                w: Float(visible.width * scale), h: Float(visible.height * scale))
            let effectLayerId = surfaceBackdropLayerId(
                input.layerId, .kdeSurface, UInt32(index))
            plan.appendBackdropExecSpec(
                ExecSpec(
                    layerId: effectLayerId,
                    groupId: effectLayerId,
                    region: physical,
                    shape: .rect((physical.x, physical.y, physical.w, physical.h)),
                    mask: .none,
                    alpha: input.combinedOpacity,
                    blur: target.materialBlur.scaled(by: scale)))
        }
    }

    private static func emitShadow(
        _ layer: Layer, _ input: LayerInput, _ target: RenderTarget, _ plan: inout FramePlan
    ) {
        guard let shadow = layer.model.visualStyle?.shadow,
            shadow.color.a > 0, let visible = input.visibleRect,
            input.bounds.w > 0, input.bounds.h > 0,
            let dst = physicalRect(input, target)
        else { return }
        let s = Float(target.fractionalScale)
        // A transform scales the entire decoration: offset, spread, corners
        // and blur. Preserve the visible fraction for an ancestor's partial
        // clip.
        let width = input.bounds.w * s * Float(visible.width / input.layerRect.width)
        let height = input.bounds.h * s * Float(visible.height / input.layerRect.height)
        guard width > 0, height > 0, dst.w > 0, dst.h > 0 else { return }
        let scale = SIMD2(dst.w / width, dst.h / height)
        let spread = max(0, shadow.spreadRadius * s)
        let sigma = max(0, shadow.blurRadius * 0.5 * s)
        let shape = PlanRect(
            x: dst.x + (shadow.offsetX * s - spread) * scale.x,
            y: dst.y + (shadow.offsetY * s - spread) * scale.y,
            w: dst.w + 2 * spread * scale.x, h: dst.h + 2 * spread * scale.y)
        let styleRadii = layer.effectiveCornerRadii()
        let radii: Float4
        if shadow.cornerRadius > 0 {
            let r = max(0, shadow.cornerRadius * s + spread)
            radii = (r, r, r, r)
        } else {
            radii = (
                max(0, styleRadii.0 * s + spread), max(0, styleRadii.1 * s + spread),
                max(0, styleRadii.2 * s + spread), max(0, styleRadii.3 * s + spread)
            )
        }
        let color = float4(shadow.color, &plan)
        guard sigma > 0 else {
            // With no blur it is a rounded rectangle, whose edges stay crisp.
            let none: Float4 = (0, 0, 0, 0)
            let across = min(scale.x, scale.y)
            plan.appendVisualStyle(
                VisualStyleQuad(
                    dst: shape, backgroundColor: color, borderWidths: none, borderTopColor: none,
                    borderRightColor: none, borderBottomColor: none, borderLeftColor: none,
                    cornerRadii: (
                        radii.0 * across, radii.1 * across, radii.2 * across, radii.3 * across
                    ),
                    alpha: input.combinedOpacity))
            return
        }
        plan.appendShadowQuad(
            ShadowQuad(
                shape: shape, cornerRadii: radii, blurSigma: sigma, scale: scale, color: color,
                alpha: input.combinedOpacity))
    }

    private static func emitVisualStyle(
        _ layer: Layer, _ input: LayerInput, _ target: RenderTarget, _ plan: inout FramePlan
    ) {
        guard let style = layer.model.visualStyle,
            let dst = physicalRect(input, target)
        else { return }
        let visible =
            style.backgroundColor.a > 0
            || (style.borderTop.width > 0 && style.borderTop.color.a > 0)
            || (style.borderRight.width > 0 && style.borderRight.color.a > 0)
            || (style.borderBottom.width > 0 && style.borderBottom.color.a > 0)
            || (style.borderLeft.width > 0 && style.borderLeft.color.a > 0)
        guard visible else { return }
        let scale = Float(target.fractionalScale)
        let radii = layer.effectiveCornerRadii()
        // Whole pixels also in motion, so a border keeps its thickness as its
        // layer comes to rest.
        func width(_ edge: BorderEdge) -> Float { PixelGrid.wholeWidth(edge.width * scale) }
        plan.appendVisualStyle(
            VisualStyleQuad(
                dst: dst,
                backgroundColor: float4(style.backgroundColor, &plan),
                borderWidths: (
                    width(style.borderTop), width(style.borderRight),
                    width(style.borderBottom), width(style.borderLeft)
                ),
                borderTopColor: float4(style.borderTop.color, &plan),
                borderRightColor: float4(style.borderRight.color, &plan),
                borderBottomColor: float4(style.borderBottom.color, &plan),
                borderLeftColor: float4(style.borderLeft.color, &plan),
                cornerRadii: (
                    max(0, radii.0 * scale), max(0, radii.1 * scale),
                    max(0, radii.2 * scale), max(0, radii.3 * scale)
                ),
                alpha: input.combinedOpacity))
    }

    private static func tintComponents(
        _ tint: Color, _ plan: inout FramePlan
    ) -> (Float, Float, Float, Float) {
        if tint.isExtended { plan.noteExtendedRange() }
        return (tint.r, tint.g, tint.b, tint.a)
    }

    /// `color` as plan components, recording in `plan` a color beyond sRGB.
    private static func float4(_ color: Color, _ plan: inout FramePlan) -> Float4 {
        if color.isExtended { plan.noteExtendedRange() }
        return (color.r, color.g, color.b, color.a)
    }
}
