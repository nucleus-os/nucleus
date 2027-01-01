import Swift

/// A color, stored in Bitmeadow's working space, ``ColorSpace/extendedSRGB``.
///
/// A color made in another space is converted into the working space once,
/// when it is made: a Display P3 color outside the sRGB gamut keeps its
/// saturation as components below zero or above one. Untagged components are
/// sRGB. Rendering, animation, and gradients interpolate these components
/// directly, which is how sRGB colors have always blended.
public struct Color: Swift.Equatable, Swift.Sendable {
    /// The red component in extended sRGB.
    public let r: Swift.Float
    /// The green component in extended sRGB.
    public let g: Swift.Float
    /// The blue component in extended sRGB.
    public let b: Swift.Float
    /// The opacity, in `0...1`.
    public let a: Swift.Float

    /// A color from components in `colorSpace`, sRGB unless stated.
    ///
    /// Components in a bounded space are clamped to `0...1` first; components
    /// in an extended space are kept. Opacity is always clamped to `0...1`, and
    /// a component that is not finite is zero.
    public init(
        r: Swift.Float = 0, g: Swift.Float = 0, b: Swift.Float = 0, a: Swift.Float = 0,
        in colorSpace: ColorSpace = .sRGB
    ) {
        func given(_ value: Swift.Float) -> Swift.Double {
            guard value.isFinite else { return 0 }
            let value = Swift.Double(value)
            return colorSpace.isBounded ? Swift.min(Swift.max(value, 0), 1) : value
        }
        let working = colorSpace.extendedSRGB(SIMD3(given(r), given(g), given(b)))
        func stored(_ value: Swift.Double) -> Swift.Float {
            let value = Swift.Float(value)
            return value.isFinite ? value : 0
        }
        self.r = stored(working.x)
        self.g = stored(working.y)
        self.b = stored(working.z)
        self.a = a.isFinite ? Swift.min(Swift.max(a, 0), 1) : 0
    }

    /// A color from components in `colorSpace`, sRGB unless stated.
    public init(
        _ r: Swift.Float, _ g: Swift.Float, _ b: Swift.Float, _ a: Swift.Float,
        in colorSpace: ColorSpace = .sRGB
    ) {
        self.init(r: r, g: g, b: b, a: a, in: colorSpace)
    }

    /// This color with its opacity replaced.
    public func opacity(_ alpha: Swift.Float) -> Color {
        Color(r, g, b, alpha, in: .extendedSRGB)
    }

    /// The color's components in `colorSpace`, unclamped: a color outside a
    /// bounded space's gamut has components below zero or above one there.
    public func components(
        in colorSpace: ColorSpace
    ) -> (r: Swift.Float, g: Swift.Float, b: Swift.Float, a: Swift.Float) {
        let converted = colorSpace.components(
            fromExtendedSRGB: SIMD3(Swift.Double(r), Swift.Double(g), Swift.Double(b)))
        return (Swift.Float(converted.x), Swift.Float(converted.y), Swift.Float(converted.z), a)
    }

    /// Whether the color needs extended range: a component below zero or
    /// above one, outside the sRGB gamut or brighter than standard white.
    public var isExtended: Swift.Bool {
        !(0...1).contains(r) || !(0...1).contains(g) || !(0...1).contains(b)
    }
}
