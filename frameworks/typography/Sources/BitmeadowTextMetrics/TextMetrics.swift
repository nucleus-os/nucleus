public import BitmeadowGeometry

public enum TextAlignment: Sendable, Equatable {
    case leading
    case center
    case trailing
}

public enum LineBreakMode: Sendable, Equatable {
    case byClipping
    case byTruncatingHead
    case byTruncatingMiddle
    case byTruncatingTail
    case byWordWrapping
    case byCharacterWrapping
}

public enum TextAffinity: Sendable, Equatable {
    case upstream
    case downstream
}

public enum TextDirection: Sendable, Equatable {
    case leftToRight
    case rightToLeft
}

public struct TextGlyphPosition: Sendable, Equatable {
    public var utf16Offset: Int
    public var affinity: TextAffinity

    public init(utf16Offset: Int, affinity: TextAffinity = .downstream) {
        self.utf16Offset = max(0, utf16Offset)
        self.affinity = affinity
    }
}

public struct TextSelectionRect: Sendable, Equatable {
    public var rect: Rect
    public var direction: TextDirection

    public init(rect: Rect, direction: TextDirection = .leftToRight) {
        self.rect = rect
        self.direction = direction
    }
}

public struct TextLayoutLine: Sendable, Equatable {
    public var text: String
    public var sourceUTF16Range: Range<Int>
    public var endExcludingWhitespace: Int
    public var endIncludingNewline: Int
    public var lineNumber: Int
    public var frame: Rect
    public var baselineOffsetFromTop: Double
    public var typographicAscent: Double
    public var typographicDescent: Double
    public var unscaledAscent: Double
    public var isHardBreak: Bool
    public var isLastVisibleLine: Bool
    public var isTruncated: Bool

    public init(
        text: String,
        frame: Rect,
        baselineOffsetFromTop: Double,
        sourceUTF16Range: Range<Int>? = nil,
        endExcludingWhitespace: Int? = nil,
        endIncludingNewline: Int? = nil,
        lineNumber: Int = 0,
        typographicAscent: Double? = nil,
        typographicDescent: Double? = nil,
        unscaledAscent: Double? = nil,
        isHardBreak: Bool = false,
        isLastVisibleLine: Bool = true,
        isTruncated: Bool = false
    ) {
        self.text = text
        self.sourceUTF16Range = sourceUTF16Range ?? 0..<text.utf16.count
        self.endExcludingWhitespace = endExcludingWhitespace ?? self.sourceUTF16Range.upperBound
        self.endIncludingNewline = endIncludingNewline ?? self.sourceUTF16Range.upperBound
        self.lineNumber = lineNumber
        self.frame = frame
        self.baselineOffsetFromTop = baselineOffsetFromTop
        self.typographicAscent = typographicAscent ?? baselineOffsetFromTop
        self.typographicDescent =
            typographicDescent ?? max(0, frame.size.height - baselineOffsetFromTop)
        self.unscaledAscent = unscaledAscent ?? self.typographicAscent
        self.isHardBreak = isHardBreak
        self.isLastVisibleLine = isLastVisibleLine
        self.isTruncated = isTruncated
    }

    public var baselineY: Double {
        frame.origin.y + baselineOffsetFromTop
    }
}
