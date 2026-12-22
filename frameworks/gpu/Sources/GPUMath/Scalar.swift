// The scalar types the math is generic over: Float for everything the GPU sees, Double for
// world positions and the world-space camera matrices that are narrowed camera-relative.

#if canImport(Darwin)
internal import Darwin
#elseif canImport(Android)
internal import Android
#elseif canImport(Glibc)
internal import Glibc
#elseif os(Windows)
internal import CRT
#elseif arch(wasm32)
internal import WasmLibc
#endif

/// A floating-point scalar with the transcendental functions the math needs (the platform's
/// libm, which is what glam calls through Rust's std as well).
public protocol MathScalar: BinaryFloatingPoint, SIMDScalar, Codable, Sendable, BitwiseCopyable
where
    SIMD2Storage: Sendable & BitwiseCopyable,
    SIMD4Storage: Sendable & BitwiseCopyable
{
    static func sin(_ x: Self) -> Self
    static func cos(_ x: Self) -> Self
    static func tan(_ x: Self) -> Self
}

extension Float: MathScalar {
    @inlinable public static func sin(_ x: Float) -> Float { _hiSin(x) }
    @inlinable public static func cos(_ x: Float) -> Float { _hiCos(x) }
    @inlinable public static func tan(_ x: Float) -> Float { _hiTan(x) }
}

extension Double: MathScalar {
    @inlinable public static func sin(_ x: Double) -> Double { _hiSin(x) }
    @inlinable public static func cos(_ x: Double) -> Double { _hiCos(x) }
    @inlinable public static func tan(_ x: Double) -> Double { _hiTan(x) }
}

// The libm calls, kept non-inlinable so clients need not import the C library.
@usableFromInline func _hiSin(_ x: Float) -> Float { sinf(x) }
@usableFromInline func _hiCos(_ x: Float) -> Float { cosf(x) }
@usableFromInline func _hiTan(_ x: Float) -> Float { tanf(x) }
@usableFromInline func _hiSin(_ x: Double) -> Double { sin(x) }
@usableFromInline func _hiCos(_ x: Double) -> Double { cos(x) }
@usableFromInline func _hiTan(_ x: Double) -> Double { tan(x) }

/// World positions: metres, double precision (scene origins reach 10⁷ m).
public typealias DVec3 = SIMD3<Double>
