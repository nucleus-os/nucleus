internal import Layers

internal import enum BitmeadowComposition.LayerKind
internal import struct BitmeadowGeometry.Point
internal import struct BitmeadowGeometry.Rect
internal import struct BitmeadowGeometry.Size

extension ViewLayerPublisher {
    func geometryUpdate(
        frame: GeometryRect,
        clipped: Bool,
        policy: ActionPolicy
    ) -> LayerPropertyUpdate {
        var update = LayerPropertyUpdate(actionPolicy: policy)
        update.position = GeometryPoint(x: frame.x, y: frame.y)
        update.bounds = GeometrySize(width: frame.width, height: frame.height)
        if clipped {
            update.clip = .set(
                ClipOp(rectX: 0, rectY: 0, rectW: Float(frame.width), rectH: Float(frame.height)))
        }
        return update
    }

    struct AuthoredPropertyUpdate {
        var generation: UInt64
        var update: LayerPropertyUpdate
    }

    func publishProperties(
        for snapshot: ViewLayerSnapshot,
        state: inout VisualLayerCache,
        emit: (LayerPropertyUpdate) -> Void
    ) {
        // A single changed domain requires neither an array nor a sort.
        var first: AuthoredPropertyUpdate?
        var mixed: [AuthoredPropertyUpdate] = []

        func append(
            _ update: LayerPropertyUpdate,
            domain: ViewDirtyDomain
        ) {
            let entry = AuthoredPropertyUpdate(
                generation: snapshot.dirtyGenerations[domain], update: update)
            if let first {
                if mixed.isEmpty { mixed.append(first) }
                mixed.append(entry)
            } else {
                first = entry
            }
        }

        let frame = snapshot.frame
        if state.frame != frame {
            let update = geometryUpdate(
                frame: frame, clipped: snapshot.clipsToBounds,
                policy: policy(for: .geometry, snapshot: snapshot))
            state.frame = frame
            append(update, domain: .geometry)
        }

        let opacityChanged = state.opacity != snapshot.opacity
        let hiddenChanged = state.isHidden != snapshot.isHidden
        if opacityChanged || hiddenChanged {
            var update = LayerPropertyUpdate(
                actionPolicy: policy(for: .visibility, snapshot: snapshot)
            )
            if hiddenChanged {
                update.opacity = snapshot.isHidden ? 0 : snapshot.opacity
            } else if !snapshot.isHidden {
                update.opacity = snapshot.opacity
            }
            state.opacity = snapshot.opacity
            state.isHidden = snapshot.isHidden
            if update.opacity != nil {
                append(update, domain: .visibility)
            }
        }

        if state.boundsOrigin != snapshot.boundsOrigin {
            var update = LayerPropertyUpdate(
                actionPolicy: policy(for: .scrolling, snapshot: snapshot)
            )
            update.scrollOffset = GeometryPoint(
                x: snapshot.boundsOrigin.x,
                y: snapshot.boundsOrigin.y
            )
            state.boundsOrigin = snapshot.boundsOrigin
            append(update, domain: .scrolling)
        }

        if state.transform != snapshot.transform {
            var update = LayerPropertyUpdate(
                actionPolicy: policy(for: .transform, snapshot: snapshot)
            )
            update.transform = snapshot.transform
            state.transform = snapshot.transform
            append(update, domain: .transform)
        }

        lazy var styleUpdate = LayerPropertyUpdate(
            actionPolicy: policy(for: .style, snapshot: snapshot)
        )
        var styleChanged = false
        if state.clipsToBounds != snapshot.clipsToBounds {
            if snapshot.clipsToBounds {
                styleUpdate.clip = .set(
                    ClipOp(
                        rectX: 0,
                        rectY: 0,
                        rectW: Float(snapshot.frame.width),
                        rectH: Float(snapshot.frame.height)
                    ))
            } else {
                styleUpdate.clip = .clear
            }
            state.clipsToBounds = snapshot.clipsToBounds
            styleChanged = true
        }
        if state.cornerRadius != snapshot.cornerRadius {
            let radii = snapshot.cornerRadius
            styleUpdate.cornerRadii = CornerRadii(
                tl: Float(radii.topLeft),
                tr: Float(radii.topRight),
                br: Float(radii.bottomRight),
                bl: Float(radii.bottomLeft)
            )
            state.cornerRadius = snapshot.cornerRadius
            styleChanged = true
        }
        if state.shadow != snapshot.shadow {
            styleUpdate.shadow = snapshot.shadow ?? Shadow.none
            state.shadow = snapshot.shadow
            styleChanged = true
        }
        if state.backdropGroup != snapshot.backdropGroup {
            styleUpdate.backdropGroupID = snapshot.backdropGroup.rawValue
            state.backdropGroup = snapshot.backdropGroup
            styleChanged = true
        }
        if snapshot.layerKind == .backdrop,
            state.backdropMaterial != snapshot.backdropMaterial
        {
            styleUpdate.backdropMaterial = snapshot.backdropMaterial
            state.backdropMaterial = snapshot.backdropMaterial
            styleChanged = true
        }
        if styleChanged {
            append(styleUpdate, domain: .style)
        }

        guard let first else { return }
        if mixed.isEmpty { return emit(first.update) }
        // Stable sorting preserves authoring order within a generation.
        mixed.sort { $0.generation < $1.generation }
        for entry in mixed { emit(entry.update) }
    }

    func policy(
        for domain: ViewDirtyDomain,
        snapshot: ViewLayerSnapshot
    ) -> Layers.ActionPolicy {
        snapshot.actionPolicies[domain] ?? .none
    }
}
