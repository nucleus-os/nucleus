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
        // Keep the recorded destination paired with the original paragraph.
        // Substituting the wider frame there would stretch the glyphs.
        let width = frame.size.width
        let drawing: LabelParagraph
        if let held = boundedLayout, let storage = held.layout.storage,
            let minimum = storage.minimumDrawingWidth, width >= minimum,
            storage.isCurrent(in: uiContext.services.textSystem)
        {
            drawing = held
        } else {
            drawing = paragraph(containerWidth: width)
        }
        var recording: PaintRecording
        if let existing = drawing.glyphs?.plainLabel(color: textColor) {
            recording = existing
        } else {
            let context = GraphicsContext(textSystem: uiContext.services.textSystem)
            drawing.draw(in: context, color: textColor)
            recording = context.recording
        }
        if let storage = drawing.layout.storage, storage.minimumDrawingWidth != nil,
            storage.inkExtent.width > 1, storage.inkExtent.height > 1,
            storage.inkExtent.width.isFinite, storage.inkExtent.height.isFinite,
            recording.commands.count == 1, recording.textLayouts.count == 1
        {
            recording.anchorsText = true
        }
        return recording
    }

    public override func draw(in context: GraphicsContext) {
        paragraph(containerWidth: Double(frame.size.width)).draw(in: context, color: textColor)
    }

    /// Foreground belongs to the draw command. Metrics and drawing share the paragraph.
    /// Retain the natural advance and only the latest proposed width.
    private var naturalLayout: LabelParagraph?
    private var boundedLayout: LabelParagraph?

    private func textLayout(containerWidth: Double?) -> TextLayout {
        paragraph(containerWidth: containerWidth).layout
    }

    private func paragraph(containerWidth: Double?) -> LabelParagraph {
        let system = uiContext.services.textSystem
        if let held = containerWidth == nil ? naturalLayout : boundedLayout,
            held.layout.containerWidth == containerWidth, held.layout.hasBackendResource(in: system)
        {
            return held
        }
        let key = LabelLayouts.Key(
            text: text, font: font.scaled(by: uiContext.environment.textScale),
            width: containerWidth, alignment: alignment, mode: lineBreakMode)
        let paragraph: LabelParagraph
        if numberOfLines == 1, key.isSmall,
            let cached = uiContext.labelLayouts.find(key, in: system)
        {
            paragraph = cached
        } else {
            let layout = TextLayout(
                runs: [TextRun(text: text, font: key.font, color: Color(1, 1, 1, 1))],
                containerWidth: containerWidth, alignment: alignment.textAlignment,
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
