public import BitmeadowGeometry
package import BitmeadowGraphics

@_exported public import BitmeadowTextMetrics

public struct TextLayout: Sendable, Equatable {
    public private(set) var text: String
    public private(set) var font: Font
    public private(set) var textRuns: [TextRun]
    public private(set) var containerWidth: Double?
    public private(set) var paragraphStyle: ParagraphStyle
    public private(set) var usedRect: Rect
    public private(set) var lines: [TextLayoutLine]
    public private(set) var didExceedMaximumLineCount: Bool
    package var storage: TextLayoutStorage?
    /// Container widths known to give these lines when the layout was
    /// made, for one made to span them. `containerWidth` is the width it
    /// was made for, which need not be among them.
    package private(set) var widths: Range<Double>?

    public var alignment: TextAlignment { paragraphStyle.alignment }
    public var lineBreakMode: LineBreakMode { paragraphStyle.lineBreakMode }
    public var numberOfLines: Int { paragraphStyle.maximumLineCount }

    @MainActor
    public init(
        text: String,
        font: Font,
        containerWidth: Double? = nil,
        alignment: TextAlignment = .leading,
        lineBreakMode: LineBreakMode = .byClipping,
        numberOfLines: Int = 1,
        textSystem: TextSystem
    ) {
        self.text = text
        self.font = font
        self.textRuns = [TextRun(text: text, font: font)]
        self.containerWidth = containerWidth
        self.paragraphStyle = ParagraphStyle(
            alignment: alignment,
            lineBreakMode: lineBreakMode,
            maximumLineCount: numberOfLines
        )

        let result = textSystem.layout(
            AttributedText(text, style: TextStyle(font: font)),
            containerWidth: containerWidth,
            paragraphStyle: paragraphStyle
        )
        self.usedRect = result.usedRect
        self.lines = result.lines
        self.didExceedMaximumLineCount = result.didExceedMaximumLineCount
        self.storage = result.storage
    }

    @MainActor
    public init(
        runs: [TextRun],
        containerWidth: Double? = nil,
        alignment: TextAlignment = .leading,
        lineBreakMode: LineBreakMode = .byClipping,
        numberOfLines: Int = 1,
        textSystem: TextSystem
    ) {
        let normalizedRuns = runs.filter { !$0.text.isEmpty }
        let fallbackFont = normalizedRuns.first?.font ?? .systemFont(ofSize: 14)
        self.textRuns = normalizedRuns
        self.text = AttributedText(runs: normalizedRuns).string
        self.font = fallbackFont
        self.containerWidth = containerWidth
        self.paragraphStyle = ParagraphStyle(
            alignment: alignment,
            lineBreakMode: lineBreakMode,
            maximumLineCount: numberOfLines
        )

        let result = textSystem.layout(
            AttributedText(runs: normalizedRuns),
            containerWidth: containerWidth,
            paragraphStyle: paragraphStyle
        )
        self.usedRect = result.usedRect
        self.lines = result.lines
        self.didExceedMaximumLineCount = result.didExceedMaximumLineCount
        self.storage = result.storage
    }

    /// Lays the runs out for a container that breaks and truncates them as
    /// one `width` wide does, which the backend chooses by those lines
    /// alone: any width that gives them gets an equal layout.
    /// `containerWidth` is the width made for, `widths` holds the widths
    /// known to give the lines and `holds(containerWidth:in:)` tells for
    /// any other. A backend that cannot tell lays out for `width` itself.
    @MainActor
    package init(
        runs: [TextRun],
        spanning width: Double,
        alignment: TextAlignment,
        lineBreakMode: LineBreakMode,
        numberOfLines: Int,
        textSystem: TextSystem
    ) {
        self.init(
            runs.filter { !$0.text.isEmpty }, spanning: width,
            paragraphStyle: ParagraphStyle(
                alignment: alignment, lineBreakMode: lineBreakMode, maximumLineCount: numberOfLines),
            textSystem: textSystem, reusing: nil)
    }

    /// Only the width changes. Neither the runs nor the style can be
    /// replaced while carrying the previous shape into a new layout.
    @MainActor
    package func spanning(_ width: Double, in system: TextSystem) -> TextLayout {
        TextLayout(
            textRuns, spanning: width, paragraphStyle: paragraphStyle,
            textSystem: system, reusing: storage)
    }

    @MainActor
    private init(
        _ normalizedRuns: [TextRun], spanning width: Double, paragraphStyle: ParagraphStyle,
        textSystem: TextSystem, reusing shape: TextLayoutStorage?
    ) {
        self.textRuns = normalizedRuns
        let source = AttributedText(runs: normalizedRuns)
        self.text = source.string
        self.font = normalizedRuns.first?.font ?? .systemFont(ofSize: 14)
        self.paragraphStyle = paragraphStyle
        let result = textSystem.layout(
            source,
            containerWidth: width,
            paragraphStyle: paragraphStyle,
            spansWidths: true, reusing: shape
        )
        self.containerWidth = result.widths == nil ? width : result.usedRect.size.width
        self.widths = result.widths
        self.usedRect = result.usedRect
        self.lines = result.lines
        self.didExceedMaximumLineCount = result.didExceedMaximumLineCount
        self.storage = result.storage
    }

    /// Whether a container `width` wide breaks and truncates the runs as
    /// this layout does, so that spanning `width` would give an equal
    /// layout. A width outside `widths` asks the backend, which breaks the
    /// shaped text again and shapes nothing.
    @MainActor
    package func holds(containerWidth width: Double, in textSystem: TextSystem) -> Bool {
        guard let widths else { return false }
        if widths.contains(width) { return true }
        guard let storage, storage.isCurrent(in: textSystem) else { return false }
        return storage.holds(containerWidth: width)
    }

    @MainActor
    public init(
        attributedText: AttributedText,
        containerWidth: Double? = nil,
        paragraphStyle: ParagraphStyle,
        textSystem: TextSystem
    ) {
        let normalized = AttributedText(runs: attributedText.runs)
        self.textRuns = normalized.runs
        self.text = normalized.string
        self.font = normalized.runs.first?.font ?? .systemFont(ofSize: 14)
        self.containerWidth = containerWidth
        self.paragraphStyle = paragraphStyle

        let result = textSystem.layout(
            normalized,
            containerWidth: containerWidth,
            paragraphStyle: paragraphStyle
        )
        self.usedRect = result.usedRect
        self.lines = result.lines
        self.didExceedMaximumLineCount = result.didExceedMaximumLineCount
        self.storage = result.storage
    }

    public static func == (lhs: TextLayout, rhs: TextLayout) -> Bool {
        lhs.text == rhs.text && lhs.font == rhs.font && lhs.textRuns == rhs.textRuns
            && lhs.containerWidth == rhs.containerWidth && lhs.paragraphStyle == rhs.paragraphStyle
            && lhs.usedRect == rhs.usedRect && lhs.lines == rhs.lines
            && lhs.didExceedMaximumLineCount == rhs.didExceedMaximumLineCount
    }

    public var intrinsicSize: Size {
        Size(width: usedRect.size.width, height: usedRect.size.height)
    }

    public var firstBaselineOffsetFromTop: Double {
        lines.first?.baselineOffsetFromTop ?? 0
    }

    public var lastBaselineOffsetFromBottom: Double {
        guard let lastLine = lines.last else {
            return 0
        }
        return max(0, usedRect.size.height - lastLine.baselineY)
    }

    /// Whether this layout has any text to paint.
    public var isEmpty: Bool { textRuns.isEmpty }

    @MainActor
    package func hasBackendResource(
        in textSystem: TextSystem
    ) -> Bool {
        storage?.isCurrent(in: textSystem) == true
    }

    @MainActor
    package func applyingDefaultColor(_ color: Color) -> TextLayout {
        guard textRuns.contains(where: { $0.color == nil }) else { return self }
        var copy = self
        let coloredRuns = textRuns.map { run in
            var colored = run
            colored.color = run.color ?? color
            return colored
        }
        if coloredRuns != textRuns {
            copy.storage = nil
        }
        copy.textRuns = coloredRuns
        return copy
    }

    @MainActor
    public static func measureWidth(
        _ text: String,
        font: Font,
        in textSystem: TextSystem
    ) -> Double {
        textSystem.measureWidth(text, font: font)
    }

    @MainActor
    public func glyphPosition(
        at point: Point,
        in textSystem: TextSystem
    ) -> TextGlyphPosition? {
        if let storage,
            storage.isCurrent(in: textSystem),
            let position = storage.glyphPosition(at: point)
        {
            return position
        }
        return textSystem.fallbackGlyphPosition(at: point, in: self)
    }

    @MainActor
    public func caretGeometry(
        atUTF16Offset offset: Int,
        affinity: TextAffinity = .downstream,
        in textSystem: TextSystem
    ) -> TextCaretGeometry? {
        if let storage,
            storage.isCurrent(in: textSystem),
            let geometry = storage.caretGeometry(
                atUTF16Offset: max(0, min(offset, text.utf16.count)),
                affinity: affinity
            )
        {
            return geometry
        }
        let clamped = max(0, min(offset, text.utf16.count))
        if clamped == 0, let first = lines.first {
            return TextCaretGeometry(
                rect: Rect(
                    x: first.frame.origin.x,
                    y: first.frame.origin.y,
                    width: 1,
                    height: first.frame.size.height
                ))
        }
        let rects = textSystem.fallbackSelectionRects(
            forUTF16Range: 0..<clamped,
            in: self
        )
        guard let last = rects.last else { return nil }
        return TextCaretGeometry(
            rect: Rect(
                x: last.rect.origin.x + last.rect.size.width,
                y: last.rect.origin.y,
                width: 1,
                height: last.rect.size.height
            ),
            direction: last.direction
        )
    }

    @MainActor
    public func selectionRects(
        forUTF16Range range: Range<Int>,
        in textSystem: TextSystem
    ) -> [TextSelectionRect] {
        let lower = max(0, min(range.lowerBound, text.utf16.count))
        let upper = max(lower, min(range.upperBound, text.utf16.count))
        let clamped = lower..<upper
        if let storage,
            storage.isCurrent(in: textSystem),
            let rects = storage.selectionRects(forUTF16Range: clamped)
        {
            return rects
        }
        return textSystem.fallbackSelectionRects(
            forUTF16Range: clamped,
            in: self
        )
    }

}
