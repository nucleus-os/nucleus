internal import Layers
public import NucleusGeometry
public import NucleusGraphics

@MainActor
public final class Label: View, LayoutBaselineProviding, ~Sendable {
    isolated deinit {}

    public enum Alignment: Sendable, Equatable {
        case leading
        case center
        case trailing
    }

    public var text: String {
        didSet {
            if accessibilityLabel == oldValue {
                accessibilityLabel = text
            }
            invalidateLayoutCache()
            invalidateIntrinsicContentSize()
            setNeedsDisplay()
        }
    }
    /// Where each line lies across the label's width. Leading and trailing
    /// follow the text's own direction. A single line wider than the label
    /// keeps this alignment and runs past both edges when centered.
    public var alignment: Alignment {
        didSet {
            invalidateLayoutCache()
            setNeedsDisplay()
        }
    }
    public var fontSize: Float {
        get { font.pointSize }
        set { font = .systemFont(ofSize: newValue) }
    }
    public var font: Font {
        didSet {
            invalidateLayoutCache()
            invalidateIntrinsicContentSize()
            setNeedsDisplay()
        }
    }
    /// What happens to text that the label's width cannot hold. Clipping,
    /// the default, keeps a single line whole and lets the label's bounds
    /// cut it, through a glyph where the edge falls. The truncating modes
    /// replace what does not fit with an ellipsis, and the wrapping modes
    /// continue on the next line, up to `numberOfLines`.
    public var lineBreakMode: LineBreakMode {
        didSet {
            invalidateLayoutCache()
            invalidateIntrinsicContentSize()
            setNeedsDisplay()
        }
    }
    public var numberOfLines: Int {
        didSet {
            numberOfLines = max(1, numberOfLines)
            invalidateLayoutCache()
            invalidateIntrinsicContentSize()
            setNeedsDisplay()
        }
    }
    public var textColor: Color {
        didSet {
            if textColor != oldValue { setNeedsDisplay() }
        }
    }

    public init(_ text: String = "") {
        self.text = text
        self.alignment = .leading
        self.font = .systemFont(ofSize: 14)
        self.lineBreakMode = .byClipping
        self.numberOfLines = 1
        self.textColor = Color(1, 1, 1, 1)
        super.init()
        isAccessibilityElement = true
        accessibilityRole = .staticText
        accessibilityLabel = text
    }

    // A leaf draws at its assigned width. Measurement reads the new
    // paragraph on demand even when no placement pass is necessary.
    override var needsLocalLayoutForIntrinsicSize: Bool {
        !childViews.isEmpty || usesLayoutSolver
    }

    public override var intrinsicContentSize: Size {
        return textLayout(containerWidth: nil).intrinsicSize
    }

    public override var environmentDependencies: UIEnvironmentChanges {
        super.environmentDependencies.union(.textScale)
    }

    public override func environmentDidChange(
        _ changes: UIEnvironmentChanges
    ) {
        if changes.contains(.textScale) {
            invalidateLayoutCache()
            invalidateIntrinsicContentSize()
            setNeedsDisplay()
        }
        super.environmentDidChange(changes)
    }

    /// The reason two-phase layout exists. A label's height is a function of the
    /// width it is given, so it measures its text against the proposed width
    /// rather than reporting the single-line intrinsic size and overflowing.
    public override func measure(_ constraints: LayoutConstraints) -> Size {
        let layout = textLayout(containerWidth: constraints.proposedWidth)
        // A layout made for the proposed width reports that width, as the
        // text backend stores it. A natural line standing in for one reports
        // the same.
        if let proposed = constraints.proposedWidth, proposed > 0, layout.containerWidth == nil {
            return constraints.constrain(
                Size(width: Double(Float(proposed)), height: layout.usedRect.size.height))
        }
        return constraints.constrain(layout.intrinsicSize)
    }

    public var firstBaselineOffsetFromTop: Double {
        textLayout(containerWidth: Double(frame.size.width)).firstBaselineOffsetFromTop
    }

    public var lastBaselineOffsetFromBottom: Double {
        textLayout(containerWidth: Double(frame.size.width)).lastBaselineOffsetFromBottom
    }

    public func layoutBaselines(for size: Size) -> LayoutBaselineMetrics {
        let layout = textLayout(containerWidth: size.width)
        return LayoutBaselineMetrics(
            firstFromTop: layout.firstBaselineOffsetFromTop,
            lastFromBottom: layout.lastBaselineOffsetFromBottom)
    }

    public func placeBaseline(at baseline: Double, x: Double, width: Double) {
        let layout = textLayout(containerWidth: width)
        frame = Rect(
            x: x,
            y: baseline - layout.firstBaselineOffsetFromTop,
            width: width,
            height: layout.usedRect.size.height
        )
    }

    public func centerVertically(in rect: Rect) {
        let layout = textLayout(containerWidth: rect.size.width)
        frame = Rect(
            x: rect.origin.x,
            y: rect.origin.y + (rect.size.height - layout.usedRect.size.height) * 0.5,
            width: rect.size.width,
            height: layout.usedRect.size.height
        )
    }

    override func unstyledRecording() -> PaintRecording? {
        guard !drawsFocusRing else { return nil }
        let width = Double(frame.size.width)
        let drawing = paragraph(containerWidth: width)
        let anchor = lineAnchor(of: drawing.layout)
        func record(at x: Double) -> PaintRecording {
            if x == 0, let existing = drawing.glyphs?.plainLabel(color: textColor) {
                return existing
            }
            let context = GraphicsContext(textSystem: uiContext.services.textSystem)
            drawing.draw(in: context, color: textColor, at: x)
            return context.recording
        }
        // A natural line keeps its ink while the view moves and resizes
        // around it: the drawing starts at its own origin and states where
        // a view places it. Only a short text may hide ink past the view,
        // since the registered drawing covers all of it.
        if let anchor, let storage = drawing.layout.storage,
            storage.inkExtent.width > 1, storage.inkExtent.height > 1,
            storage.inkExtent.width.isFinite, storage.inkExtent.height.isFinite
        {
            let whole = lineBreakMode == .byClipping ? 0 : drawing.lineWidth
            let minimum = max(whole, text.utf8.count <= 64 ? 0 : storage.inkExtent.width)
            var recording = record(at: 0)
            if width >= minimum, recording.commands.count == 1, recording.textLayouts.count == 1 {
                recording.anchoring = .init(anchor: anchor, above: minimum)
                return recording
            }
        }
        return record(at: anchor?.origin(in: width) ?? 0)
    }

    public override func draw(in context: GraphicsContext) {
        let width = Double(frame.size.width)
        let drawing = paragraph(containerWidth: width)
        drawing.draw(
            in: context, color: textColor,
            at: lineAnchor(of: drawing.layout)?.origin(in: width) ?? 0)
    }

    /// Foreground belongs to the draw command. Metrics and drawing share the paragraph.
    /// Retain the natural advance and only the latest proposed width.
    private var naturalLayout: LabelParagraph?
    private var boundedLayout: LabelParagraph?

    private func textLayout(containerWidth: Double?) -> TextLayout {
        paragraph(containerWidth: containerWidth).layout
    }

    /// Where a view of any width places a natural line: alignment and the
    /// paragraph's direction give the share of the width before the line,
    /// less that share of the line's own advance. Nil for a layout made for
    /// a width, which already holds its alignment.
    private func lineAnchor(of layout: TextLayout) -> PaintAnchor? {
        guard layout.containerWidth == nil, numberOfLines == 1, let line = layout.lines.first
        else { return nil }
        let rightToLeft = layout.storage?.isRightToLeft == true
        let unit: Double =
            switch alignment {
            case .leading: rightToLeft ? 1 : 0
            case .center: 0.5
            case .trailing: rightToLeft ? 0 : 1
            }
        let offset = -unit * line.frame.size.width - line.frame.origin.x
        return PaintAnchor(unit: Float(unit), offset: Float(offset == 0 ? 0 : offset))
    }

    /// The text of a single line never depends on a width that holds all
    /// of it, and a clipped line on no width at all. Keep its natural
    /// layout there, and let the view place and cut it. Only a width that
    /// truncates or wraps needs a layout of its own.
    private func paragraph(containerWidth: Double?) -> LabelParagraph {
        guard let containerWidth else { return laidOut(in: nil) }
        if numberOfLines == 1 {
            let natural = laidOut(in: nil)
            if lineBreakMode == .byClipping || natural.lineWidth <= containerWidth {
                return natural
            }
        }
        return laidOut(in: containerWidth)
    }

    private func laidOut(in containerWidth: Double?) -> LabelParagraph {
        let system = uiContext.services.textSystem
        if let held = containerWidth == nil ? naturalLayout : boundedLayout,
            held.layout.containerWidth == containerWidth, held.layout.hasBackendResource(in: system)
        {
            return held
        }
        // The label places a natural line itself. Lay it out from the
        // leading edge, so that labels of any alignment share it.
        let placed = containerWidth == nil && numberOfLines == 1 ? .leading : alignment
        let key = LabelLayouts.Key(
            text: text, font: font.scaled(by: uiContext.environment.textScale),
            width: containerWidth, alignment: placed, mode: lineBreakMode)
        let paragraph: LabelParagraph
        if numberOfLines == 1, key.isSmall,
            let cached = uiContext.labelLayouts.find(key, in: system)
        {
            paragraph = cached
        } else {
            let layout = TextLayout(
                runs: [TextRun(text: text, font: key.font, color: Color(1, 1, 1, 1))],
                containerWidth: containerWidth, alignment: placed.textAlignment,
                lineBreakMode: lineBreakMode, numberOfLines: numberOfLines, textSystem: system)
            paragraph = LabelParagraph(layout)
            if numberOfLines == 1, key.isSmall, layout.hasBackendResource(in: system) {
                uiContext.labelLayouts.insert(paragraph, for: key)
            }
        }
        if containerWidth != nil {
            boundedLayout = paragraph
        } else {
            naturalLayout = paragraph
        }
        return paragraph
    }

    private func invalidateLayoutCache() {
        naturalLayout = nil
        boundedLayout = nil
    }
}

extension Label.Alignment {
    fileprivate var textAlignment: TextAlignment {
        switch self {
        case .leading:
            .leading
        case .center:
            .center
        case .trailing:
            .trailing
        }
    }
}
