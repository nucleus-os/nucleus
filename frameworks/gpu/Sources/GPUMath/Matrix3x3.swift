// Column-major 3×3 matrices: normal matrices and the asset compiler's covariance sums.

@frozen public struct Matrix3x3<Scalar: MathScalar>: Sendable, BitwiseCopyable, Equatable {
    public typealias Column = SIMD3<Scalar>

    public var columns: [3 of Column]

    @inlinable public init(columns: [3 of Column]) { self.columns = columns }
    @inlinable public init(_ c0: Column, _ c1: Column, _ c2: Column) { columns = [c0, c1, c2] }

    @inlinable public static var zero: Self { Self(.zero, .zero, .zero) }

    /// The upper-left 3×3 block: the linear part of an affine transform.
    @inlinable public init(_ m: Matrix4x4<Scalar>) {
        self.init(Column(m[0]), Column(m[1]), Column(m[2]))
    }

    @inlinable public subscript(column: Int) -> Column {
        get { columns[column] }
        set { columns[column] = newValue }
    }

    @inlinable public static func == (a: Self, b: Self) -> Bool {
        a[0] == b[0] && a[1] == b[1] && a[2] == b[2]
    }

    @inlinable public var transpose: Self {
        let (x, y, z) = (self[0], self[1], self[2])
        return Self(Column(x.x, y.x, z.x), Column(x.y, y.y, z.y), Column(x.z, y.z, z.z))
    }

    /// The inverse, from the columns' cross products. A singular matrix gives non-finite entries.
    @inlinable public var inverse: Self {
        let (x, y, z) = (self[0], self[1], self[2])
        let (t0, t1, t2) = (y.cross(z), z.cross(x), x.cross(y))
        let reciprocal = 1 / z.dot(t2)
        return Self(t0 * reciprocal, t1 * reciprocal, t2 * reciprocal).transpose
    }

    /// The matrix that transforms normals by the linear part of `m`: its inverse transpose.
    @inlinable public static func normalMatrix(_ m: Matrix4x4<Scalar>) -> Self {
        Self(m).inverse.transpose
    }

    /// `(c₀·x + c₁·y) + c₂·z`.
    @inlinable public static func * (m: Self, v: Column) -> Column {
        (m[0] * v.x + m[1] * v.y) + m[2] * v.z
    }

    @inlinable public static func * (a: Self, b: Self) -> Self {
        Self(a * b[0], a * b[1], a * b[2])
    }
    @inlinable public static func * (m: Self, s: Scalar) -> Self {
        Self(m[0] * s, m[1] * s, m[2] * s)
    }
    @inlinable public static func + (a: Self, b: Self) -> Self {
        Self(a[0] + b[0], a[1] + b[1], a[2] + b[2])
    }
    @inlinable public static func - (a: Self, b: Self) -> Self {
        Self(a[0] - b[0], a[1] - b[1], a[2] - b[2])
    }
}
