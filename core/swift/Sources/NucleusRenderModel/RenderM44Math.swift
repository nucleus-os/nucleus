// Pure 4×4 transform math over the `M44` value lives in the render model.
//
// Earlier code treated transform concatenation as renderer-side (it lived in `valence/presentation/swift/
// M44Math.swift`). The model-side animation tick (`RetainedTreeStore.tick`)
// rebuilds a layer's transform override from its animated components, so the
// math now belongs with the model. The presentation geometry walk keeps using
// it through `import NucleusRenderModel`. The Skia-bridge `invert`/
// `decompose2D` stay deferred — they cross into SkM44 and no CPU caller uses them.

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import CRT
#elseif canImport(WASILibc)
import WASILibc
#endif

/// Result of mapping a 2D rect: bounding box of the projected corners.
package struct MappedRect: Equatable, Sendable {
    package var x: Float
    package var y: Float
    package var w: Float
    package var h: Float

    package init(x: Float, y: Float, w: Float, h: Float) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

extension M44 {
    package static func translate(_ tx: Float, _ ty: Float, _ tz: Float) -> M44 {
        M44(
            SIMD4(1, 0, 0, 0),
            SIMD4(0, 1, 0, 0),
            SIMD4(0, 0, 1, 0),
            SIMD4(tx, ty, tz, 1))
    }

    package static func scale(_ sx: Float, _ sy: Float, _ sz: Float) -> M44 {
        M44(
            SIMD4(sx, 0, 0, 0),
            SIMD4(0, sy, 0, 0),
            SIMD4(0, 0, sz, 0),
            SIMD4(0, 0, 0, 1))
    }

    /// Rotation about the X axis by `theta` radians. Mirrors `M44.rotateX`.
    package static func rotateX(_ theta: Float) -> M44 {
        let c = cosf(theta)
        let s = sinf(theta)
        return M44(
            SIMD4(1, 0, 0, 0),
            SIMD4(0, c, s, 0),
            SIMD4(0, -s, c, 0),
            SIMD4(0, 0, 0, 1))
    }

    /// Rotation about the Y axis by `theta` radians. Mirrors `M44.rotateY`.
    package static func rotateY(_ theta: Float) -> M44 {
        let c = cosf(theta)
        let s = sinf(theta)
        return M44(
            SIMD4(c, 0, -s, 0),
            SIMD4(0, 1, 0, 0),
            SIMD4(s, 0, c, 0),
            SIMD4(0, 0, 0, 1))
    }

    /// Rotation about the Z axis by `theta` radians. Mirrors `M44.rotateZ`.
    package static func rotateZ(_ theta: Float) -> M44 {
        let c = cosf(theta)
        let s = sinf(theta)
        return M44(
            SIMD4(c, s, 0, 0),
            SIMD4(-s, c, 0, 0),
            SIMD4(0, 0, 1, 0),
            SIMD4(0, 0, 0, 1))
    }

    /// Concatenate: self × other (apply `other` first, then `self`).
    package func concat(_ other: M44) -> M44 {
        M44(
            applied(to: other.c0), applied(to: other.c1), applied(to: other.c2),
            applied(to: other.c3))
    }

    private func applied(to v: SIMD4<Float>) -> SIMD4<Float> {
        // One product per statement: the type checker is slow on the sum.
        let x = c0 * v.x
        let y = c1 * v.y
        let z = c2 * v.z
        let w = c3 * v.w
        return x + y + z + w
    }

    /// Map a 2D point (z=0, w=1) through the matrix; returns projected (x, y).
    package func mapPoint(_ x: Float, _ y: Float) -> (x: Float, y: Float) {
        let p = c0 * x + c1 * y + c3
        if p.w == 0 { return (0, 0) }
        if p.w != 1 {
            let invW = 1.0 / p.w
            return (p.x * invW, p.y * invW)
        }
        return (p.x, p.y)
    }

    /// Map a 2D rect; return the bounding box of the projected corners.
    package func mapRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> MappedRect {
        let tl = mapPoint(x, y)
        let tr = mapPoint(x + w, y)
        let bl = mapPoint(x, y + h)
        let br = mapPoint(x + w, y + h)
        let minX = min(min(tl.x, tr.x), min(bl.x, br.x))
        let minY = min(min(tl.y, tr.y), min(bl.y, br.y))
        let maxX = max(max(tl.x, tr.x), max(bl.x, br.x))
        let maxY = max(max(tl.y, tr.y), max(bl.y, br.y))
        return MappedRect(x: minX, y: minY, w: maxX - minX, h: maxY - minY)
    }

    /// True when the matrix is a pure 2D affine (Z/W rows/cols identity except
    /// X/Y translation, no perspective). Mirrors `is2DAffine`.
    package var is2DAffine: Bool {
        approxEqual(
            M44(
                SIMD4(c0.x, c0.y, 0, 0),
                SIMD4(c1.x, c1.y, 0, 0),
                SIMD4(0, 0, 1, 0),
                SIMD4(c3.x, c3.y, 0, 1)),
            eps: 1e-6)
    }

    /// Whether the matrix only translates: no scale, rotation, skew, or
    /// perspective.
    package var isTranslation: Bool {
        approxEqual(.translate(c3.x, c3.y, c3.z), eps: 1e-5)
    }

    /// Lift a row-major 3×3 (`[9]` SkMatrix layout) into a 4×4. Mirrors
    /// `from3x3`: `[sx kx tx; ky sy ty; p0 p1 p2]`.
    package static func from3x3(_ m3: [Float]) -> M44 {
        M44(
            SIMD4(m3[0], m3[3], 0, m3[6]),
            SIMD4(m3[1], m3[4], 0, m3[7]),
            SIMD4(0, 0, 1, 0),
            SIMD4(m3[2], m3[5], 0, m3[8]))
    }

    /// Whether every entry is within `eps` of `other`'s.
    package func approxEqual(_ other: M44, eps: Float) -> Bool {
        func near(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Bool {
            let difference = a - b
            return all(difference .<= eps) && all(difference .>= -eps)
        }
        return near(c0, other.c0) && near(c1, other.c1) && near(c2, other.c2)
            && near(c3, other.c3)
    }
}
