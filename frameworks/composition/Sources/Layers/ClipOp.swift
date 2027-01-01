internal import BitmeadowGeometry
package import BitmeadowComposition

/// Composition-time rounded-rect clip applied to a layer's subtree.
/// Corresponds to the rect+per-corner-radii+local-transform shape used by Skia
/// `SkRRect` clips. The 3×3 transform applies to the clip path before it
/// is intersected with the layer's content; identity is the common case.
///
/// This is the shared semantic value (`rect`/`radii` are `SIMD4<Float>`,
/// `antiAlias` is a `Bool`, and `transform` contains the row-major 3×3 matrix).
/// The named-field initializer and `GeometryRect` convenience live here with
/// the layer-authoring API.
package typealias ClipOp = BitmeadowComposition.ClipOp

extension BitmeadowComposition.ClipOp {
    package init(
        rectX: Float, rectY: Float, rectW: Float, rectH: Float,
        radiusTL: Float = 0, radiusTR: Float = 0, radiusBR: Float = 0, radiusBL: Float = 0,
        antiAlias: Bool = true,
        xform00: Float = 1, xform01: Float = 0, xform02: Float = 0,
        xform10: Float = 0, xform11: Float = 1, xform12: Float = 0,
        xform20: Float = 0, xform21: Float = 0, xform22: Float = 1
    ) {
        self.init(
            rect: SIMD4<Float>(rectX, rectY, rectW, rectH),
            radii: SIMD4<Float>(radiusTL, radiusTR, radiusBR, radiusBL),
            antiAlias: antiAlias,
            transform: [
                xform00, xform01, xform02,
                xform10, xform11, xform12,
                xform20, xform21, xform22,
            ]
        )
    }

    /// Convenience constructor for the common case: axis-aligned rounded
    /// rect with uniform corner radius and identity transform.
    package init(rect: GeometryRect, cornerRadius: Float, antiAlias: Bool = true) {
        self.init(
            rectX: Float(rect.x), rectY: Float(rect.y),
            rectW: Float(rect.width), rectH: Float(rect.height),
            radiusTL: cornerRadius, radiusTR: cornerRadius,
            radiusBR: cornerRadius, radiusBL: cornerRadius,
            antiAlias: antiAlias
        )
    }
}
