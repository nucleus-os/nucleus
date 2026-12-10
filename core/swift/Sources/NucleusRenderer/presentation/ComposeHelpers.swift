//
// The leaf math the geometry walk needs: the
// local-composition matrix (position/anchor/transform/presentation around a
// pivot) and the model→effective bounds clip/backdrop rescale.

internal import NucleusRenderModel

enum ComposeHelpers {
    /// Local composition matrix with presentation transform applied around a
    /// pivot origin (anchor in 0..1 normalized coords, scaled by bounds).
    /// Mirrors `localCompositionMatrix`.
    static func localCompositionMatrix(
        position: Point2D,
        anchorPoint: Point2D,
        transform: M44,
        presentationTransform: M44?,
        width: Float,
        height: Float
    ) -> M44 {
        let ox = anchorPoint.x * width
        let oy = anchorPoint.y * height
        let pivot = M44.translate(ox, oy, 0)
        let unpivot = M44.translate(-ox, -oy, 0)
        let presentation = presentationTransform ?? M44.identity

        return M44.translate(position.x, position.y, 0)
            .concat(pivot)
            .concat(presentation)
            .concat(transform)
            .concat(unpivot)
    }

    /// Fit a clip authored against a layer's model bounds to its presented
    /// bounds. The rect follows the bounds; the corner radii stay in points, as
    /// `CALayer.cornerRadius` does when bounds animate. Only a transform scales
    /// them.
    static func scaledClipForBounds(
        clip: RenderClip?,
        modelBounds: Bounds,
        effectiveBounds: Bounds
    ) -> RenderClip? {
        guard let c = clip else { return nil }
        let sx: Float = abs(modelBounds.w) > 1e-7 ? effectiveBounds.w / modelBounds.w : 1.0
        let sy: Float = abs(modelBounds.h) > 1e-7 ? effectiveBounds.h / modelBounds.h : 1.0
        return RenderClip(
            rect: (c.rect.0 * sx, c.rect.1 * sy, c.rect.2 * sx, c.rect.3 * sy),
            radii: c.radii,
            antiAlias: c.antiAlias,
            transform: c.transform
        )
    }
}
