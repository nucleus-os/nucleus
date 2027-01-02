public import BitmeadowGeometry

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#elseif arch(wasm32)
import WasmLibc
#elseif os(Windows)
import CRT
#endif

/// A position in a view's coordinate space.
public typealias Point = BitmeadowGeometry.Point
/// A width and height in logical units.
public typealias Size = BitmeadowGeometry.Size
/// An axis-aligned rectangle in logical units.
public typealias Rect = BitmeadowGeometry.Rect

public struct EdgeInsets: Equatable, Sendable {
    public var top: Double
    public var left: Double
    public var bottom: Double
    public var right: Double

    public static let zero = EdgeInsets()

    public init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }
}

/// A 2D affine transform, row-major `[a c tx; b d ty; 0 0 1]`, using the same
/// six scalar vocabulary as `CGAffineTransform`.
///
/// `GraphicsContext` records geometry in local coordinates and carries this
/// complete transform on each paint operation. The renderer applies it once,
/// after the backing-pixel scale.
public struct AffineTransform: Equatable, Sendable {
    public var a: Double
    public var b: Double
    public var c: Double
    public var d: Double
    public var tx: Double
    public var ty: Double

    public init(
        a: Double = 1, b: Double = 0, c: Double = 0,
        d: Double = 1, tx: Double = 0, ty: Double = 0
    ) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public static let identity = AffineTransform()

    public var isIdentity: Bool { self == .identity }
    public var isFinite: Bool {
        a.isFinite && b.isFinite && c.isFinite && d.isFinite && tx.isFinite && ty.isFinite
    }

    public static func translation(x: Double, y: Double) -> AffineTransform {
        AffineTransform(tx: x, ty: y)
    }

    public static func scale(x: Double, y: Double) -> AffineTransform {
        AffineTransform(a: x, d: y)
    }

    public static func rotation(degrees: Double) -> AffineTransform {
        let radians = degrees * .pi / 180
        let s = sin(radians)
        let c = cos(radians)
        return AffineTransform(a: c, b: s, c: -s, d: c)
    }

    public func apply(_ point: Point) -> Point {
        Point(x: a * point.x + c * point.y + tx, y: b * point.x + d * point.y + ty)
    }

    /// This transform followed by `other`: a point passes through `self`
    /// first and `other` second, as `CGAffineTransform.concatenating` does.
    public func concatenating(_ other: AffineTransform) -> AffineTransform {
        AffineTransform(
            a: a * other.a + b * other.c,
            b: a * other.b + b * other.d,
            c: c * other.a + d * other.c,
            d: c * other.b + d * other.d,
            tx: tx * other.a + ty * other.c + other.tx,
            ty: tx * other.b + ty * other.d + other.ty)
    }

    /// A translation followed by this transform. The offset is measured in
    /// the coordinate space this transform maps from, so it is scaled and
    /// rotated with everything else, as `CGAffineTransform.translatedBy` does.
    public func translatedBy(x: Double, y: Double) -> AffineTransform {
        AffineTransform.translation(x: x, y: y).concatenating(self)
    }

    /// A scale about the origin followed by this transform.
    public func scaledBy(x: Double, y: Double) -> AffineTransform {
        AffineTransform.scale(x: x, y: y).concatenating(self)
    }

    /// A rotation about the origin followed by this transform.
    public func rotatedBy(degrees: Double) -> AffineTransform {
        AffineTransform.rotation(degrees: degrees).concatenating(self)
    }

}
