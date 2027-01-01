public import BitmeadowGraphics
import Swift

public enum ActionPolicy: Swift.Sendable {
    case none
    case `default`
    case explicit
}

package enum ForegroundVibrancyMode: Swift.Sendable {
    case inherit
    case none
    case light
    case dark
}

package enum LayerKind: Swift.Sendable {
    case none
    case container
    case backdrop
    case host
}

/// The parts of a layer's frame that stretch along each axis when its
/// superlayer's presented bounds differ from the bounds the layer was laid out
/// against, as `NSView.AutoresizingMask` describes. A change in the
/// superlayer's width is shared among the flexible parts of the horizontal axis
/// in proportion to their current lengths, or equally when they are all zero,
/// and likewise for its height. An axis with no flexible part keeps the
/// layer's frame.
package struct AutoresizingMask: Swift.OptionSet, Swift.Sendable {
    package let rawValue: Swift.UInt8

    package init(rawValue: Swift.UInt8) { self.rawValue = rawValue }

    /// The distance from the superlayer's left edge stretches.
    package static let flexibleLeftMargin = AutoresizingMask(rawValue: 1 << 0)
    /// The layer's width stretches.
    package static let flexibleWidth = AutoresizingMask(rawValue: 1 << 1)
    /// The distance from the superlayer's right edge stretches.
    package static let flexibleRightMargin = AutoresizingMask(rawValue: 1 << 2)
    /// The distance from the superlayer's top edge stretches.
    package static let flexibleTopMargin = AutoresizingMask(rawValue: 1 << 3)
    /// The layer's height stretches.
    package static let flexibleHeight = AutoresizingMask(rawValue: 1 << 4)
    /// The distance from the superlayer's bottom edge stretches.
    package static let flexibleBottomMargin = AutoresizingMask(rawValue: 1 << 5)
}

/// How a layer's geometry follows its superlayer while the superlayer's
/// presented bounds differ from its model bounds, as they do while its frame
/// animates. The renderer resolves it at every frame from the superlayer's
/// presented bounds, so the layer cannot drift from its superlayer. Resizing
/// is presentation: it never changes the layer's model values and is never
/// itself animated.
package enum LayerResizing: Swift.Equatable, Swift.Sendable {
    /// The layer keeps its own geometry.
    case none
    /// The layer's frame, authored against its superlayer's model bounds, is
    /// resolved against the superlayer's presented bounds with the mask's
    /// flexible parts.
    case autoresizing(BitmeadowComposition.AutoresizingMask)
    /// The layer and its sublayers scale from the superlayer's top-left corner
    /// so that the layer's bounds cover the superlayer's presented bounds. The
    /// layer's position, anchor point, and transform do not apply. A layer
    /// whose bounds match the superlayer's presented bounds draws unscaled.
    case scalesToFill
}

/// Raw values are the dense indices used by `RenderImplicitActionTable`.
public enum LayerRole: Swift.UInt8, Swift.Sendable {
    case generic = 0
    /// The root of a window. A material inside it that blends behind the
    /// window samples what lies below this layer, and nothing of the window.
    case windowRoot = 1
    case windowContentViewport = 2
    case notification = 3
    case hotkeyOverlay = 4
    case wallpaper = 5
    case dock = 6
    /// The root of the popups over a window. They are a window of their own to
    /// a material, which samples the window below them.
    case popups = 7

    /// Whether a material that blends behind its window samples what lies
    /// below this layer.
    package var isWindow: Bool { self == .windowRoot || self == .popups }
}

public struct BorderEdge: Swift.Equatable, Swift.Sendable {
    public var width: Swift.Float
    public var color: BitmeadowGraphics.Color
    public init(width: Swift.Float = 0, color: BitmeadowGraphics.Color = BitmeadowGraphics.Color())
    {
        self.width = width
        self.color = color
    }
}

package struct ClipOp: Swift.Equatable, Swift.Sendable {
    package let rect: SIMD4<Float>
    package let radii: SIMD4<Float>
    package let antiAlias: Swift.Bool
    /// Row-major 3×3 transform applied to the clip path.
    package let transform: [Swift.Float]

    package init(
        rect: SIMD4<Float> = SIMD4<Float>(repeating: 0),
        radii: SIMD4<Float> = SIMD4<Float>(repeating: 0),
        antiAlias: Swift.Bool = false,
        transform: [Swift.Float] = [
            1, 0, 0,
            0, 1, 0,
            0, 0, 1,
        ]
    ) {
        precondition(transform.count == 9, "clip transform must contain nine elements")
        self.rect = rect
        self.radii = radii
        self.antiAlias = antiAlias
        self.transform = transform
    }
}

public struct Shadow: Swift.Equatable, Swift.Sendable {
    public let offsetX: Swift.Double
    public let offsetY: Swift.Double
    public let blurRadius: Swift.Double
    public let cornerRadius: Swift.Double
    public let opacity: Swift.Double
    public let color: BitmeadowGraphics.Color
    public init(
        offsetX: Swift.Double = 0, offsetY: Swift.Double = 3, blurRadius: Swift.Double = 3,
        cornerRadius: Swift.Double = 0, opacity: Swift.Double = 0,
        color: BitmeadowGraphics.Color = BitmeadowGraphics.Color(0, 0, 0, 1)
    ) {
        self.offsetX = offsetX.isFinite ? offsetX : 0
        self.offsetY = offsetY.isFinite ? offsetY : 0
        self.blurRadius = blurRadius.isFinite ? Swift.max(0, blurRadius) : 0
        self.cornerRadius = cornerRadius.isFinite ? Swift.max(0, cornerRadius) : 0
        self.opacity = opacity.isFinite ? Swift.min(Swift.max(opacity, 0), 1) : 0
        self.color = color
    }

    public static let none = Shadow()

    public func withColor(_ color: BitmeadowGraphics.Color) -> Shadow {
        Shadow(
            offsetX: offsetX, offsetY: offsetY, blurRadius: blurRadius,
            cornerRadius: cornerRadius, opacity: opacity, color: color)
    }

    public func withOpacity(_ opacity: Swift.Double) -> Shadow {
        Shadow(
            offsetX: offsetX, offsetY: offsetY, blurRadius: blurRadius,
            cornerRadius: cornerRadius, opacity: opacity, color: color)
    }

    public func withOffset(x: Swift.Double, y: Swift.Double) -> Shadow {
        Shadow(
            offsetX: x, offsetY: y, blurRadius: blurRadius,
            cornerRadius: cornerRadius, opacity: opacity, color: color)
    }

    public func withBlurRadius(_ blurRadius: Swift.Double) -> Shadow {
        Shadow(
            offsetX: offsetX, offsetY: offsetY, blurRadius: blurRadius,
            cornerRadius: cornerRadius, opacity: opacity, color: color)
    }
}
