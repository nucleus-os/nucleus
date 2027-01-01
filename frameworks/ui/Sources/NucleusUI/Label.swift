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
        // Text laid out for a proposed width reports that width, as the
        // text backend stores it. So does the layout that stands in for
        // it: the natural line, or one made for another width that gives
        // the same lines.
        if let proposed = constraints.proposedWidth, proposed > 0,
            layout.containerWidth == nil || layout.widths != nil
        {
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
        let anchor = anchor(of: drawing.layout)
        func record(at x: Double) -> PaintRecording {
            if x == 0, let existing = drawing.recording(color: textColor) { return existing }
            let context = GraphicsContext(textSystem: uiContext.services.textSystem)
            drawing.draw(in: context, color: textColor, at: x)
            return context.recording
        }
        // Text keeps its ink while the view moves and resizes around it,
        // at every width that breaks and truncates it alike: the drawing
        // starts at its own origin and states where a view places it. Only
        // a short text may hide ink past the view, since the registered
        // drawing covers all of it.
        if let anchor, let storage = drawing.layout.storage,
            storage.inkExtent.width > 1, storage.inkExtent.height > 1,
            storage.inkExtent.width.isFinite, storage.inkExtent.height.isFinite
        {
            let short = text.utf8.count <= 64
            let widths: Range<Double>?
            if drawing.layout.containerWidth == nil {
                let whole = lineBreakMode == .byClipping ? 0 : drawing.lineWidth
                widths = max(whole, short ? 0 : storage.inkExtent.width)..<Double.infinity
            } else if short || Double(frame.size.height) >= drawing.layout.usedRect.size.height {
                // The layout tells which widths break and cut the text
                // alike. A single line gives way to its natural layout
                // at the first width that holds all of it.
                widths = 0..<(numberOfLines == 1 ? laidOut(in: nil).lineWidth : .infinity)
            } else {
                widths = nil
            }
            if let widths, widths.contains(width) {
                var recording = record(at: 0)
                if recording.commands.count == 1, recording.textLayouts.count == 1 {
                    recording.anchoring = .init(anchor: anchor, widths: widths)
                    anchoredParagraph = drawing
                    return recording
                }
            }
        }
        anchoredParagraph = nil
        return record(at: anchor?.origin(in: width) ?? 0)
    }

    override func anchoredDrawingHolds(atWidth width: Double) -> Bool {
        guard let drawn = anchoredParagraph,
            drawn.layout.storage === cachedRecording.anchoredLayout
        else { return false }
        return drawn.layout.containerWidth == nil
            || drawn.holds(width, in: uiContext.services.textSystem)
    }

    public override func draw(in context: GraphicsContext) {
        let width = Double(frame.size.width)
        let drawing = paragraph(containerWidth: width)
        drawing.draw(
            in: context, color: textColor,
            at: anchor(of: drawing.layout)?.origin(in: width) ?? 0)
    }

    /// Foreground belongs to the draw command. Metrics and drawing share the paragraph.
    /// Retain the natural advance and only the latest proposed width.
    private var naturalLayout: LabelParagraph?
    private var boundedLayout: LabelParagraph?
    /// The paragraph the cached recording draws, while that is anchored.
    /// Measuring at another width replaces `boundedLayout` and not this.
    private var anchoredParagraph: LabelParagraph?

    private func textLayout(containerWidth: Double?) -> TextLayout {
        paragraph(containerWidth: containerWidth).layout
    }

    /// Where a view of any width places the text: alignment and the
    /// paragraph's direction give the share of the width before it. A
    /// single line is laid out from its leading edge, so it starts that
    /// share of its own advance earlier. Several lines hold their alignment
    /// within the width their layout was made for, and move as one block
    /// by that share of the whole points the view is wider.
    private func anchor(of layout: TextLayout) -> PaintAnchor? {
        let rightToLeft = layout.storage?.isRightToLeft == true
        let unit: Double =
            switch alignment {
            case .leading: rightToLeft ? 1 : 0
            case .center: 0.5
            case .trailing: rightToLeft ? 0 : 1
            }
        let offset: Double
        if numberOfLines == 1 {
            guard let line = layout.lines.first else { return nil }
            offset = -unit * line.frame.size.width - line.frame.origin.x
        } else {
            guard let made = layout.containerWidth else { return nil }
            offset = -unit * made.rounded(.down)
        }
        return PaintAnchor(unit: Float(unit), offset: Float(offset == 0 ? 0 : offset))
    }

    /// The text of a single line never depends on a width that holds all
    /// of it, and a clipped line on no width at all. Keep its natural
    /// layout there, and let the view place and cut it. A width that
    /// truncates or wraps takes the layout that spans it: every width that
    /// gives the same lines shares one.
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
            held.layout.hasBackendResource(in: system),
            containerWidth.map({ held.holds($0, in: system) }) ?? true
        {
            return held
        }
        if let width = containerWidth, numberOfLines == 1, let line = naturalLayout {
            if let cut = uiContext.labelLayouts.cut(of: line, at: width) {
                boundedLayout = cut
                return cut
            }
            let cut = LabelParagraph((boundedLayout ?? line).layout.spanning(width, in: system))
            if cut.layout.hasBackendResource(in: system) {
                uiContext.labelLayouts.remember(cut, of: line)
            }
            boundedLayout = cut
            return cut
        }
        // The label places a single line itself. Lay it out from the
        // leading edge, so that labels of any alignment share it.
        let placed = numberOfLines == 1 ? .leading : alignment
        let key = LabelLayouts.Key(
            text: text, font: font.scaled(by: uiContext.environment.textScale),
            mode: lineBreakMode)
        let paragraph: LabelParagraph
        if numberOfLines == 1, key.isSmall,
            let cached = uiContext.labelLayouts.find(key, in: system)
        {
            paragraph = cached
        } else {
            func runs() -> [TextRun] {
                [TextRun(text: text, font: key.font, color: Color(1, 1, 1, 1))]
            }
            let layout =
                if let containerWidth, let prior = boundedLayout ?? naturalLayout {
                    prior.layout.spanning(containerWidth, in: system)
                } else if let containerWidth {
                    TextLayout(
                        runs: runs(), spanning: containerWidth, alignment: placed.textAlignment,
                        lineBreakMode: lineBreakMode, numberOfLines: numberOfLines,
                        textSystem: system)
                } else {
                    TextLayout(
                        runs: runs(), alignment: placed.textAlignment, lineBreakMode: lineBreakMode,
                        numberOfLines: numberOfLines, textSystem: system)
                }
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
        anchoredParagraph = nil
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
