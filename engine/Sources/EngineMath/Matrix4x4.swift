// Column-major 4×4 matrices: right-handed view space (+X right, +Y up, +Z back), clip-space
// depth in [0, 1] (Metal), reversed-Z perspective. Float matrices are what the GPU reads;
// Double ones hold the world-space camera and are narrowed camera-relative
// (`relative(to:)`), so 10⁷ m scene coordinates never reach Float.
//
// Operation order follows glam 0.30 on aarch64; `inverse` is glam's NEON port of GLM's
// `glm_mat4_inverse`.

@frozen public struct Matrix4x4<Scalar: MathScalar>: Sendable, BitwiseCopyable, Equatable {
    public typealias Column = SIMD4<Scalar>

    public var columns: [4 of Column]

    @inlinable public init(columns: [4 of Column]) { self.columns = columns }
    @inlinable public init(_ c0: Column, _ c1: Column, _ c2: Column, _ c3: Column) {
        columns = [c0, c1, c2, c3]
    }

    @inlinable public static var identity: Self {
        Self(Column(1, 0, 0, 0), Column(0, 1, 0, 0), Column(0, 0, 1, 0), Column(0, 0, 0, 1))
    }

    @inlinable public subscript(column: Int) -> Column {
        get { columns[column] }
        set { columns[column] = newValue }
    }

    @inlinable public static func == (a: Self, b: Self) -> Bool {
        a[0] == b[0] && a[1] == b[1] && a[2] == b[2] && a[3] == b[3]
    }

    // MARK: Construction

    @inlinable public init(translation t: SIMD3<Scalar>) {
        self.init(Column(1, 0, 0, 0), Column(0, 1, 0, 0), Column(0, 0, 1, 0), Column(t, 1))
    }

    /// Scale, then rotate, then translate.
    @inlinable public init(
        scale: SIMD3<Scalar>, rotation: Quaternion<Scalar>, translation: SIMD3<Scalar>
    ) {
        let q = rotation.vector
        let (x2, y2, z2) = (q.x + q.x, q.y + q.y, q.z + q.z)
        let (xx, xy, xz) = (q.x * x2, q.x * y2, q.x * z2)
        let (yy, yz, zz) = (q.y * y2, q.y * z2, q.z * z2)
        let (wx, wy, wz) = (q.w * x2, q.w * y2, q.w * z2)
        self.init(
            Column(1 - (yy + zz), xy + wz, xz - wy, 0) * scale.x,
            Column(xy - wz, 1 - (xx + zz), yz + wx, 0) * scale.y,
            Column(xz + wy, yz - wx, 1 - (xx + yy), 0) * scale.z,
            Column(translation, 1))
    }

    /// A view matrix at `eye` looking along the unit vector `direction`.
    @inlinable public static func lookTo(
        eye: SIMD3<Scalar>, direction f: SIMD3<Scalar>, up: SIMD3<Scalar>
    ) -> Self {
        let s = f.cross(up).normalized
        let u = s.cross(f)
        return Self(
            Column(s.x, u.x, -f.x, 0),
            Column(s.y, u.y, -f.y, 0),
            Column(s.z, u.z, -f.z, 0),
            Column(-eye.dot(s), -eye.dot(u), eye.dot(f), 1))
    }

    @inlinable public static func lookAt(
        eye: SIMD3<Scalar>, target: SIMD3<Scalar>, up: SIMD3<Scalar>
    ) -> Self {
        lookTo(eye: eye, direction: (target - eye).normalized, up: up)
    }

    /// Finite perspective, depth 0 at `near` and 1 at `far` (used for the local lights' shadow
    /// faces).
    @inlinable public static func perspective(
        fovY: Scalar, aspect: Scalar, near: Scalar, far: Scalar
    ) -> Self {
        let half = Scalar(0.5) * fovY
        let h = Scalar.cos(half) / Scalar.sin(half)
        let w = h / aspect
        let r = far / (near - far)
        return Self(
            Column(w, 0, 0, 0), Column(0, h, 0, 0), Column(0, 0, r, -1), Column(0, 0, r * near, 0))
    }

    /// Infinite reversed-Z perspective: depth 1 at `near`, approaching 0 at infinity.
    @inlinable public static func perspectiveInfiniteReversed(
        fovY: Scalar, aspect: Scalar, near: Scalar
    ) -> Self {
        let f = 1 / Scalar.tan(Scalar(0.5) * fovY)
        return Self(
            Column(f / aspect, 0, 0, 0), Column(0, f, 0, 0), Column(0, 0, 0, -1),
            Column(0, 0, near, 0))
    }

    /// Orthographic, depth 0 at `near` and 1 at `far`.
    @inlinable public static func orthographic(
        left: Scalar, right: Scalar, bottom: Scalar, top: Scalar, near: Scalar, far: Scalar
    ) -> Self {
        let rcpWidth = 1 / (right - left)
        let rcpHeight = 1 / (top - bottom)
        let r = 1 / (near - far)
        return Self(
            Column(rcpWidth + rcpWidth, 0, 0, 0),
            Column(0, rcpHeight + rcpHeight, 0, 0),
            Column(0, 0, r, 0),
            Column(-(left + right) * rcpWidth, -(top + bottom) * rcpHeight, r * near, 1))
    }

    // MARK: Products

    /// `((c₀·x + c₁·y) + c₂·z) + c₃·w`.
    @inlinable public static func * (m: Self, v: Column) -> Column {
        ((m[0] * v.x + m[1] * v.y) + m[2] * v.z) + m[3] * v.w
    }

    @inlinable public static func * (a: Self, b: Self) -> Self {
        Self(a * b[0], a * b[1], a * b[2], a * b[3])
    }

    /// The point `p` (w = 1) transformed, without a perspective divide.
    @inlinable public func transformPoint(_ p: SIMD3<Scalar>) -> SIMD3<Scalar> {
        SIMD3(((self[0] * p.x + self[1] * p.y) + self[2] * p.z) + self[3])
    }

    /// The direction `d` (w = 0) transformed.
    @inlinable public func transformVector(_ d: SIMD3<Scalar>) -> SIMD3<Scalar> {
        SIMD3((self[0] * d.x + self[1] * d.y) + self[2] * d.z)
    }

    // MARK: Inverse

    /// The inverse, by cofactors (GLM's `glm_mat4_inverse`, as glam vectorises it). A singular
    /// matrix gives non-finite entries.
    @inlinable public var inverse: Self {
        let (x, y, z, w) = (self[0], self[1], self[2], self[3])

        // Lanes from the concatenation a₀…a₃ b₀…b₃, named as GLM and glam name them.
        func s3377(_ a: Column, _ b: Column) -> Column { Column(a[3], a[3], b[3], b[3]) }
        func s2266(_ a: Column, _ b: Column) -> Column { Column(a[2], a[2], b[2], b[2]) }
        func s1155(_ a: Column, _ b: Column) -> Column { Column(a[1], a[1], b[1], b[1]) }
        func s0044(_ a: Column, _ b: Column) -> Column { Column(a[0], a[0], b[0], b[0]) }
        func s0046(_ a: Column, _ b: Column) -> Column { Column(a[0], a[0], b[0], b[2]) }
        func s0266(_ a: Column, _ b: Column) -> Column { Column(a[0], a[2], b[2], b[2]) }
        func s0246(_ a: Column, _ b: Column) -> Column { Column(a[0], a[2], b[0], b[2]) }

        // fac = swp00 × swp01 − swp02 × swp03 for the six 2×2 minor pairs of the lower rows.
        func factor(
            _ first: (Column, Column) -> Column, _ second: (Column, Column) -> Column
        ) -> Column {
            let swp0a = first(w, z)
            let swp0b = second(w, z)
            let swp00 = second(z, y)
            let swp01 = s0046(swp0a, swp0a)
            let swp02 = s0046(swp0b, swp0b)
            let swp03 = first(z, y)
            return swp00 * swp01 - swp02 * swp03
        }
        let fac0 = factor(s3377, s2266)
        let fac1 = factor(s3377, s1155)
        let fac2 = factor(s2266, s1155)
        let fac3 = factor(s3377, s0044)
        let fac4 = factor(s2266, s0044)
        let fac5 = factor(s1155, s0044)

        let signA = Column(-1, 1, -1, 1)
        let signB = Column(1, -1, 1, -1)

        let temp0 = s0044(y, x)
        let vec0 = s0266(temp0, temp0)
        let temp1 = s1155(y, x)
        let vec1 = s0266(temp1, temp1)
        let temp2 = s2266(y, x)
        let vec2 = s0266(temp2, temp2)
        let temp3 = s3377(y, x)
        let vec3 = s0266(temp3, temp3)

        let inv0 = signB * ((vec1 * fac0 - vec2 * fac1) + vec3 * fac2)
        let inv1 = signA * ((vec0 * fac0 - vec2 * fac3) + vec3 * fac4)
        let inv2 = signB * ((vec0 * fac1 - vec1 * fac3) + vec3 * fac5)
        let inv3 = signA * ((vec0 * fac2 - vec1 * fac4) + vec2 * fac5)

        let row = Column(inv0.x, inv1.x, inv2.x, inv3.x)
        let reciprocal = 1 / x.dot(row)
        return Self(inv0 * reciprocal, inv1 * reciprocal, inv2 * reciprocal, inv3 * reciprocal)
    }
}

extension Matrix4x4 where Scalar == Float {
    /// Each entry rounded to nearest.
    @inlinable public init(_ m: Matrix4x4<Double>) {
        self.init(Column(m[0]), Column(m[1]), Column(m[2]), Column(m[3]))
    }
}

extension Matrix4x4 where Scalar == Double {
    /// This world-space transform re-expressed relative to `camera` and narrowed to Float:
    /// `Float(self × translation(camera))`. Its input is then a camera-relative position, small
    /// enough for Float wherever the world is.
    @inlinable public func relative(to camera: DVec3) -> Matrix4x4<Float> {
        Matrix4x4<Float>(self * Self(translation: camera))
    }
}
