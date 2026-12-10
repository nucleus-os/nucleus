// Rotations as unit quaternions.

@frozen public struct Quaternion<Scalar: MathScalar>: Hashable, Sendable, BitwiseCopyable {
    /// `x, y, z` the vector part, `w` the scalar part.
    public var vector: SIMD4<Scalar>

    @inlinable public init(vector: SIMD4<Scalar>) { self.vector = vector }
    @inlinable public init(x: Scalar, y: Scalar, z: Scalar, w: Scalar) {
        vector = SIMD4(x, y, z, w)
    }

    public static var identity: Self { Self(x: 0, y: 0, z: 0, w: 1) }

    /// A rotation of `angle` radians about +Y.
    @inlinable public init(rotationY angle: Scalar) {
        let half = angle * Scalar(0.5)
        self.init(x: 0, y: Scalar.sin(half), z: 0, w: Scalar.cos(half))
    }

    @inlinable public var length: Scalar { vector.length }
    @inlinable public var normalized: Self { Self(vector: vector.normalized) }
}
