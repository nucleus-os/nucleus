public struct FontDescriptor: Sendable, Equatable {
    public var familyName: String?
    public var pointSize: Float
    public var weight: Font.Weight
    public var width: Font.Width
    public var slant: Font.Slant
    /// Give every digit the same advance (the OpenType `tnum` feature), so
    /// changing numbers — counters, clocks, tables — do not shift their
    /// neighbours. A font without tabular figures ignores it.
    public var tabularDigits: Bool

    public init(
        familyName: String? = nil,
        pointSize: Float,
        weight: Font.Weight = .regular,
        width: Font.Width = .standard,
        slant: Font.Slant = .upright,
        tabularDigits: Bool = false
    ) {
        self.familyName = familyName
        self.pointSize = max(1, pointSize)
        self.weight = weight
        self.width = width
        self.slant = slant
        self.tabularDigits = tabularDigits
    }

    @MainActor
    public func resolved(
        in textSystem: TextSystem
    ) -> ResolvedFontDescriptor {
        textSystem.resolve(self)
    }
}

public struct ResolvedFontDescriptor: Sendable, Equatable {
    public var familyName: String
    public var postScriptName: String
    public var pointSize: Float
    public var weight: Font.Weight
    public var width: Font.Width
    public var slant: Font.Slant

    public init(
        familyName: String,
        postScriptName: String,
        pointSize: Float,
        weight: Font.Weight,
        width: Font.Width = .standard,
        slant: Font.Slant = .upright
    ) {
        self.familyName = familyName
        self.postScriptName = postScriptName
        self.pointSize = max(1, pointSize)
        self.weight = weight
        self.width = width
        self.slant = slant
    }
}

public struct Font: Sendable, Equatable {
    /// A font weight on the CSS scale, from 1 to 1000, where 400 is regular
    /// and 700 is bold. A font family without the exact weight draws the
    /// nearest one it has.
    public struct Weight: RawRepresentable, Sendable, Hashable, Comparable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = min(max(rawValue, 1), 1000)
        }

        public static let ultraLight = Weight(rawValue: 100)
        public static let thin = Weight(rawValue: 200)
        public static let light = Weight(rawValue: 300)
        public static let regular = Weight(rawValue: 400)
        public static let medium = Weight(rawValue: 500)
        public static let semibold = Weight(rawValue: 600)
        public static let bold = Weight(rawValue: 700)
        public static let heavy = Weight(rawValue: 800)
        public static let black = Weight(rawValue: 900)

        public static func < (lhs: Weight, rhs: Weight) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    public enum Width: Sendable, Equatable {
        case compressed
        case condensed
        case standard
        case expanded
    }

    public enum Slant: Sendable, Equatable {
        case upright
        case italic
        case oblique
    }

    public var descriptor: FontDescriptor

    public var pointSize: Float {
        get { descriptor.pointSize }
        set { descriptor.pointSize = max(1, newValue) }
    }

    public var weight: Weight {
        get { descriptor.weight }
        set { descriptor.weight = newValue }
    }

    public var width: Width {
        get { descriptor.width }
        set { descriptor.width = newValue }
    }

    public var slant: Slant {
        get { descriptor.slant }
        set { descriptor.slant = newValue }
    }

    public var tabularDigits: Bool {
        get { descriptor.tabularDigits }
        set { descriptor.tabularDigits = newValue }
    }

    public init(
        pointSize: Float,
        weight: Weight = .regular,
        width: Width = .standard,
        slant: Slant = .upright,
        tabularDigits: Bool = false
    ) {
        self.descriptor = FontDescriptor(
            pointSize: pointSize, weight: weight, width: width, slant: slant,
            tabularDigits: tabularDigits)
    }

    public init(descriptor: FontDescriptor) {
        self.descriptor = descriptor
    }

    public static func systemFont(
        ofSize pointSize: Float,
        weight: Weight = .regular,
        width: Width = .standard,
        slant: Slant = .upright
    ) -> Font {
        Font(pointSize: pointSize, weight: weight, width: width, slant: slant)
    }

    @MainActor
    public func metrics(in textSystem: TextSystem) -> FontMetrics {
        textSystem.metrics(for: descriptor)
    }

    @MainActor
    public func resolvedDescriptor(
        in textSystem: TextSystem
    ) -> ResolvedFontDescriptor {
        descriptor.resolved(in: textSystem)
    }
}

extension Font {
    package func scaled(by factor: Double) -> Font {
        var result = self
        let scale = factor.isFinite && factor > 0 ? factor : 1
        result.pointSize = Float(Double(pointSize) * scale)
        return result
    }
}

public struct FontMetrics: Sendable, Equatable {
    public var ascender: Float
    public var descender: Float
    public var leading: Float
    public var capHeight: Float
    public var xHeight: Float

    public init(
        ascender: Float,
        descender: Float,
        leading: Float,
        capHeight: Float,
        xHeight: Float
    ) {
        self.ascender = ascender
        self.descender = descender
        self.leading = leading
        self.capHeight = capHeight
        self.xHeight = xHeight
    }

    public var lineHeight: Float {
        (ascender + descender + leading).rounded(.up)
    }

    public var firstBaselineOffsetFromTop: Float {
        leading * 0.5 + ascender
    }

    public var lastBaselineOffsetFromBottom: Float {
        max(0, lineHeight - firstBaselineOffsetFromTop)
    }
}
