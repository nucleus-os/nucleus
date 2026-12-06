// Vector operations on the standard library's SIMD types. Each one evaluates in the order glam
// 0.30 does on aarch64: three-component reductions left to right, four-component ones pairwise,
// as NEON's `faddv`.

extension SIMD3 where Scalar: MathScalar {
    /// `(x·x′ + y·y′) + z·z′`.
    @inlinable public func dot(_ other: Self) -> Scalar {
        (x * other.x + y * other.y) + z * other.z
    }

    @inlinable public func cross(_ other: Self) -> Self {
        Self(
            y * other.z - other.y * z,
            z * other.x - other.z * x,
            x * other.y - other.x * y)
    }

    @inlinable public var lengthSquared: Scalar { dot(self) }
    @inlinable public var length: Scalar { dot(self).squareRoot() }
    @inlinable public func distance(to other: Self) -> Scalar { (self - other).length }

    /// `self × (1 / length)`. The zero vector gives non-finite components; see `normalized(or:)`.
    @inlinable public var normalized: Self { self * (1 / length) }

    /// The unit vector along `self`, or `fallback` when `self` is too short to normalise (its
    /// reciprocal length is not finite and positive).
    @inlinable public func normalized(or fallback: Self) -> Self {
        let reciprocal = 1 / length
        return reciprocal.isFinite && reciprocal > 0 ? self * reciprocal : fallback
    }

    /// `self × (1 − t) + other × t`.
    @inlinable public func lerp(to other: Self, _ t: Scalar) -> Self {
        self * (1 - t) + other * t
    }

    @inlinable public init(_ xyz: SIMD4<Scalar>) { self.init(xyz.x, xyz.y, xyz.z) }
}

extension SIMD4 where Scalar: MathScalar {
    /// `(x·x′ + y·y′) + (z·z′ + w·w′)`.
    @inlinable public func dot(_ other: Self) -> Scalar {
        let p = self * other
        return (p.x + p.y) + (p.z + p.w)
    }

    @inlinable public var length: Scalar { dot(self).squareRoot() }
    @inlinable public var normalized: Self { self * (1 / length) }

    @inlinable public init(_ xyz: SIMD3<Scalar>, _ w: Scalar) { self.init(xyz.x, xyz.y, xyz.z, w) }
}

extension SIMD3 where Scalar == Float {
    /// A world-space (or other double-precision) vector narrowed to `Float`, rounding each
    /// component to nearest.
    @inlinable public init(_ v: SIMD3<Double>) { self.init(Float(v.x), Float(v.y), Float(v.z)) }
}

extension SIMD4 where Scalar == Float {
    @inlinable public init(_ v: SIMD4<Double>) {
        self.init(Float(v.x), Float(v.y), Float(v.z), Float(v.w))
    }
}
