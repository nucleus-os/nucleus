internal import TextBackendNative
internal import TextRenderingBridge
package import NucleusGeometry
internal import NucleusGraphics
package import NucleusTypography
import Tracy

/// Skia/SkParagraph implementation of NucleusTypography's pure Swift text boundary.
///
/// Hosts install this once at bring-up; merely importing NucleusTypography no longer
/// loads a C++ module or silently chooses a native backend.
@MainActor
@safe
package final class SkiaTextLayoutBackend: TextLayoutBackend {
    package private(set) var generation: UInt64 = 1

    package init() {}

    @discardableResult
    package static func install(in system: TextSystem) -> Bool {
        let bridgeStatus =
            nucleus.text.installTextRenderingBridge()
        guard
            bridgeStatus
                != nucleus.text.TextRenderingBridgeInstallStatus
                .conflictingProvider
        else {
            return false
        }
        system.installBackend(SkiaTextLayoutBackend()) { requests, creations, hits in
            Trace.plot("swift.nucleus.text.layout_requests", requests)
            Trace.plot("swift.nucleus.text.layout_creations", creations)
            Trace.plot("swift.nucleus.text.retained_layout_hits", hits)
        }
        return true
    }

    @discardableResult
    package static func installIfNeeded(
        in system: TextSystem
    ) -> Bool {
        guard !system.hasInstalledBackend else { return true }
        return install(in: system)
    }

    package func invalidateFontCollection() {
        nucleus.text.TextLayoutService().invalidateFontCollection()
        generation &+= 1
    }

    package func resolveFont(_ descriptor: FontDescriptor) -> ResolvedFontDescriptor? {
        let service = nucleus.text.TextLayoutService()
        let familyName = Array((descriptor.familyName ?? "").utf8)
        var resolved = nucleus.text.ResolvedFontDescriptor()
        guard
            service.resolveFont(
                familyName.span,
                descriptor.pointSize,
                descriptor.weight.cValue,
                descriptor.width.cValue,
                descriptor.slant.cValue,
                &resolved
            )
        else {
            return nil
        }
        return ResolvedFontDescriptor(
            familyName: stringFromFixedBuffer(
                resolved.familyName, count: resolved.familyNameLength),
            postScriptName: stringFromFixedBuffer(
                resolved.postScriptName,
                count: resolved.postScriptNameLength
            ),
            pointSize: resolved.pointSize,
            weight: Font.Weight(cValue: resolved.weight),
            width: Font.Width(cValue: resolved.width),
            slant: Font.Slant(cValue: resolved.slant)
        )
    }

    package func fontMetrics(for descriptor: FontDescriptor) -> FontMetrics? {
        let service = nucleus.text.TextLayoutService()
        let familyName = Array((descriptor.familyName ?? "").utf8)
        var metrics = nucleus.text.FontMetrics()
        guard
            service.queryFontMetrics(
                familyName.span,
                descriptor.pointSize,
                descriptor.weight.cValue,
                descriptor.width.cValue,
                descriptor.slant.cValue,
                &metrics
            )
        else {
            return nil
        }
        return FontMetrics(
            ascender: metrics.ascender,
            descender: metrics.descender,
            leading: metrics.leading,
            capHeight: metrics.capHeight,
            xHeight: metrics.xHeight
        )
    }

    package func createLayout(
        _ attributedText: AttributedText,
        containerWidth: Double?,
        paragraphStyle: ParagraphStyle,
        scale: Float
    ) -> TextBackendLayout? {
        Self.layOut(
            attributedText, containerWidth: containerWidth, paragraphStyle: paragraphStyle,
            scale: scale)
    }

    /// A paragraph lays out within the whole points of its width. Lay the
    /// text out for the longest line's own width where that gives the
    /// same lines, and otherwise for the narrowest neighboring width that
    /// does.
    package func createLayout(
        _ attributedText: AttributedText,
        spanning containerWidth: Double,
        paragraphStyle: ParagraphStyle,
        reusing shape: TextLayoutStorage?
    ) -> TextBackendLayout? {
        // Head and middle truncation replace the actual text before
        // shaping. Every other width can break the original runs again.
        var created = nucleus.text.CreatedLayout()
        if let shape, paragraphStyle.lineBreakMode != .byTruncatingHead,
            paragraphStyle.lineBreakMode != .byTruncatingMiddle,
            nucleus.text.TextLayoutService().reflow(
                shape.handle.rawValue, Float(containerWidth), &created)
        {
            return Self.readLayout(
                created, attributedText, paragraphStyle, scale: 1, rightToLeft: shape.isRightToLeft)
        }
        return Self.layOut(
            attributedText, containerWidth: containerWidth, paragraphStyle: paragraphStyle,
            scale: 1, spansWidths: true)
    }

    /// Breaks the retained paragraph again for `width`, and for the width
    /// it was made for once more.
    package func layout(_ handle: TextLayoutHandle, holdsContainerWidth width: Double) -> Bool {
        nucleus.text.TextLayoutService().holdsWidth(handle.rawValue, Float(width))
    }

    /// Measurement never creates a registry entry or render resources.
    package nonisolated var measurer: TextMeasurer {
        TextMeasurer { text, width, style in
            guard
                let inputs = Self.prepare(
                    text, containerWidth: width, paragraphStyle: style, scale: 1)
            else { return nil }
            var metrics = nucleus.text.ParagraphMetrics()
            // Most measurements fit in a small buffer. If it fills, retry
            // with the exact count, independent of any untrusted line limit.
            var buffer = Array(repeating: nucleus.text.TextLineMetrics(), count: 8)
            while true {
                var span = buffer.mutableSpan
                guard inputs.runs.measure(inputs.style, &span, &metrics) else { return nil }
                let count = Int(metrics.lineCount)
                if count <= buffer.count {
                    buffer.removeLast(buffer.count - count)
                    return Self.measurement(metrics, buffer, text, style, scale: 1)
                }
                buffer = Array(repeating: nucleus.text.TextLineMetrics(), count: count)
            }
        }
    }

    private struct Inputs: ~Copyable {
        let runs: nucleus.text.TextRunList
        let style: nucleus.text.ParagraphStyle
    }

    private nonisolated static func prepare(
        _ attributedText: AttributedText,
        containerWidth: Double?,
        paragraphStyle: ParagraphStyle,
        scale: Float
    ) -> Inputs? {
        Trace.plot("swift.nucleus.text.layout.runs", UInt64(attributedText.runs.count))
        guard !attributedText.runs.isEmpty, scale.isFinite, scale > 0 else {
            return nil
        }
        let scaledRuns = attributedText.runs.map { run in
            var copy = run
            copy.font.pointSize *= scale
            copy.style.baselineOffset *= Double(scale)
            copy.style.letterSpacing *= Double(scale)
            copy.style.lineHeight = copy.style.lineHeight.map {
                $0 * Double(scale)
            }
            switch copy.style.emphasis {
            case .none:
                break
            case .emphasized:
                if copy.font.weight == .regular {
                    copy.font.weight = .semibold
                }
            case .stronglyEmphasized:
                copy.font.weight = .bold
            case .code:
                if copy.font.descriptor.familyName == nil {
                    copy.font.descriptor.familyName = "monospace"
                }
            }
            return copy
        }
        var scaledParagraph = paragraphStyle
        scaledParagraph.lineSpacing *= Double(scale)
        scaledParagraph.minimumLineHeight = scaledParagraph.minimumLineHeight.map {
            $0 * Double(scale)
        }
        scaledParagraph.maximumLineHeight = scaledParagraph.maximumLineHeight.map {
            $0 * Double(scale)
        }
        let resolvedRuns = scaledRuns.map { run in
            var copy = run
            var lineHeight =
                copy.style.lineHeight
                ?? Double(copy.font.pointSize)
                + scaledParagraph.lineSpacing
            lineHeight = max(
                lineHeight,
                scaledParagraph.minimumLineHeight ?? 0
            )
            if let maximum = scaledParagraph.maximumLineHeight,
                maximum > 0
            {
                lineHeight = min(lineHeight, maximum)
            }
            copy.style.lineHeight = lineHeight
            return copy
        }
        let cParagraphStyle = scaledParagraph.cValue(
            containerWidth: containerWidth.map { $0 * Double(scale) }
        )

        guard
            let cRuns = makeCTextRuns(
                resolvedRuns,
                localeIdentifier: paragraphStyle.localeIdentifier
            )
        else {
            return nil
        }
        return Inputs(runs: cRuns, style: cParagraphStyle)
    }

    private nonisolated static func layOut(
        _ attributedText: AttributedText,
        containerWidth: Double?,
        paragraphStyle: ParagraphStyle,
        scale: Float,
        spansWidths: Bool = false
    ) -> TextBackendLayout? {
        Trace.zone("nucleus.text.layout", color: Trace.Color.green) { () -> TextBackendLayout? in
            var created = nucleus.text.CreatedLayout()
            guard
                let inputs = prepare(
                    attributedText, containerWidth: containerWidth, paragraphStyle: paragraphStyle,
                    scale: scale),
                nucleus.text.TextLayoutService().createRuns(
                    inputs.runs, inputs.style, spansWidths, &created)
            else { return nil }
            return readLayout(
                created, attributedText, paragraphStyle, scale: scale,
                rightToLeft: created.metrics.rightToLeft)
        }
    }

    private nonisolated static func measurement(
        _ metrics: nucleus.text.ParagraphMetrics, _ lineMetrics: [nucleus.text.TextLineMetrics],
        _ attributedText: AttributedText, _ paragraphStyle: ParagraphStyle, scale: Float
    ) -> TextMeasurement {
        let didExceed = metrics.didExceedMaximumLines
        let sourceText = attributedText.string
        let inverseScale = 1 / Double(scale)
        let lines = lineMetrics.enumerated().map { index, line in
            TextLayoutLine(
                line,
                sourceText: sourceText,
                didExceedMaximumLineCount: didExceed,
                lineBreakMode: paragraphStyle.lineBreakMode,
                lineIndex: index,
                lineCount: lineMetrics.count,
                coordinateScale: inverseScale
            )
        }
        Trace.plot("swift.nucleus.text.layout.lines", UInt64(lines.count))
        return TextMeasurement(
            usedRect: Rect(
                x: 0, y: 0, width: Double(metrics.width) * inverseScale,
                height: Double(metrics.height) * inverseScale),
            lines: lines, didExceedMaximumLineCount: didExceed)
    }

    private nonisolated static func readLayout(
        _ created: nucleus.text.CreatedLayout, _ attributedText: AttributedText,
        _ paragraphStyle: ParagraphStyle, scale: Float, rightToLeft: Bool
    ) -> TextBackendLayout? {
        let handle = created.handle
        var metrics = created.metrics
        let service = nucleus.text.TextLayoutService()
        let lineCount = Int(metrics.lineCount)
        var lineMetrics = Array(
            repeating: nucleus.text.TextLineMetrics(),
            count: lineCount
        )
        if lineCount > 0 {
            metrics = nucleus.text.ParagraphMetrics()
            var lineSpan = lineMetrics.mutableSpan
            let metricsStatus = service.metrics(
                handle,
                &lineSpan,
                &metrics
            )
            guard metricsStatus else {
                service.release(handle)
                return nil
            }
        }
        let measured = measurement(
            metrics, lineMetrics, attributedText, paragraphStyle, scale: scale)
        var result = TextBackendLayout(
            handle: TextLayoutHandle(rawValue: handle),
            usedRect: measured.usedRect, lines: measured.lines,
            didExceedMaximumLineCount: measured.didExceedMaximumLineCount)
        result.isRightToLeft = rightToLeft
        result.inkIdentity = metrics.inkIdentity
        if created.widthsBelow > created.widthsFrom {
            result.widths = Double(created.widthsFrom)..<Double(created.widthsBelow)
        }
        result.asksWidths = created.asksWidths
        // Ink includes overhang beyond the advance.
        // A view clips negative bearings. Include the far antialias
        // fringe even if the first cell clips it.
        if !measured.lines.isEmpty {
            let inverseScale = 1 / Double(scale)
            result.inkExtent = Size(
                width: (Double(metrics.inkRight) * inverseScale).rounded(.up) + 1,
                height: (Double(metrics.inkBottom) * inverseScale).rounded(.up) + 1)
        }
        return result
    }

    package func retainLayout(_ handle: TextLayoutHandle) {
        guard handle.rawValue != 0 else { return }
        nucleus.text.TextLayoutService().retain(handle.rawValue)
    }

    package func releaseLayout(_ handle: TextLayoutHandle) {
        guard handle.rawValue != 0 else { return }
        nucleus.text.TextLayoutService().release(handle.rawValue)
    }

    package func glyphPosition(
        at point: Point,
        in handle: TextLayoutHandle
    ) -> TextGlyphPosition? {
        var position = nucleus.text.TextPosition()
        guard
            nucleus.text.TextLayoutService().glyphPositionAt(
                handle.rawValue, Float(point.x), Float(point.y), &position)
        else {
            return nil
        }
        return TextGlyphPosition(
            utf16Offset: Int(position.utf16Offset),
            affinity: TextAffinity(cValue: position.affinity)
        )
    }

    package func caretGeometry(
        atUTF16Offset offset: Int,
        affinity: TextAffinity,
        in handle: TextLayoutHandle
    ) -> TextCaretGeometry? {
        var caret = nucleus.text.TextCaret()
        guard
            nucleus.text.TextLayoutService().caretForOffset(
                handle.rawValue, offset.clampedUInt32, affinity.cValue, &caret)
        else {
            return nil
        }
        return TextCaretGeometry(
            rect: Rect(
                x: Double(caret.x),
                y: Double(caret.y),
                width: 1,
                height: Double(caret.height)
            ),
            direction: TextDirection(cValue: caret.direction),
            affinity: TextAffinity(cValue: caret.affinity)
        )
    }

    package func selectionRects(
        forUTF16Range range: Range<Int>,
        in handle: TextLayoutHandle
    ) -> [TextSelectionRect]? {
        let start = range.lowerBound.clampedUInt32
        let end = max(range.lowerBound, range.upperBound).clampedUInt32
        var rectCount: UInt32 = 0
        let service = nucleus.text.TextLayoutService()
        var rects: [nucleus.text.TextRect] = []
        var emptySpan = rects.mutableSpan
        guard
            service.rectsForRange(
                handle.rawValue,
                start,
                end,
                &emptySpan,
                &rectCount
            )
        else {
            return nil
        }
        guard rectCount > 0 else { return [] }
        rects = Array(repeating: nucleus.text.TextRect(), count: Int(rectCount))
        var rectSpan = rects.mutableSpan
        let status = service.rectsForRange(
            handle.rawValue,
            start,
            end,
            &rectSpan,
            &rectCount
        )
        guard status else { return nil }
        return rects.prefix(Int(rectCount)).map { rect in
            TextSelectionRect(
                rect: Rect(
                    x: Double(rect.x),
                    y: Double(rect.y),
                    width: Double(rect.width),
                    height: Double(rect.height)
                ),
                direction: TextDirection(cValue: rect.direction)
            )
        }
    }
}

@safe package func makeCTextRuns(
    _ runs: [TextRun],
    localeIdentifier: String?
) -> nucleus.text.TextRunList? {
    var cRuns = nucleus.text.TextRunList()
    let locale = localeIdentifier ?? ""
    let localeBytes = Array(locale.utf8)
    for run in runs {
        let color = run.color ?? Color(1, 1, 1, 1)
        let background = run.style.backgroundColor ?? Color(0, 0, 0, 0)
        let decoration = run.style.decorationColor ?? color
        let textBytes = Array(run.text.utf8)
        let familyNameBytes = Array((run.font.descriptor.familyName ?? "").utf8)
        guard
            cRuns.append(
                textBytes.span,
                familyNameBytes.span,
                localeBytes.span,
                run.font.pointSize,
                Float(run.style.lineHeight ?? 0),
                Float(run.style.baselineOffset),
                Float(run.style.letterSpacing),
                run.font.weight.cValue,
                run.font.width.cValue,
                run.font.slant.cValue,
                run.style.underline,
                run.style.strikethrough,
                run.font.tabularDigits,
                color.r,
                color.g,
                color.b,
                color.a,
                background.r,
                background.g,
                background.b,
                background.a,
                run.style.decorationColor != nil,
                decoration.r,
                decoration.g,
                decoration.b,
                decoration.a
            )
        else {
            return nil
        }
    }
    return cRuns
}

private func stringFromFixedBuffer<T>(_ buffer: T, count: UInt32) -> String {
    withUnsafeBytes(of: buffer) { rawBuffer in
        let byteCount = min(Int(count), rawBuffer.count)
        return unsafe String(
            decoding: rawBuffer.prefix(byteCount), as: UTF8.self)
    }
}

extension ParagraphStyle {
    package func cValue(containerWidth: Double?) -> nucleus.text.ParagraphStyle {
        var paragraph = nucleus.text.ParagraphStyle()
        paragraph.width = Float(max(0, containerWidth ?? 0))
        paragraph.alignment = alignment.cValue
        paragraph.ellipsizeTail = lineBreakMode == .byTruncatingTail
        paragraph.maximumNumberOfLines = UInt32(max(0, maximumLineCount))
        switch lineBreakMode {
        case .byTruncatingHead:
            paragraph.ellipsisMode = .Start
        case .byTruncatingMiddle:
            paragraph.ellipsisMode = .Middle
        case .byTruncatingTail:
            paragraph.ellipsisMode = .End
        case .byClipping, .byWordWrapping, .byCharacterWrapping:
            paragraph.ellipsisMode = .None
        }
        switch baseWritingDirection {
        case .natural:
            paragraph.direction = .Automatic
        case .leftToRight:
            paragraph.direction = .Ltr
        case .rightToLeft:
            paragraph.direction = .Rtl
        }
        return paragraph
    }
}

extension TextAlignment {
    package var cValue: nucleus.text.TextAlignment {
        switch self {
        case .leading:
            .Leading
        case .center:
            .Center
        case .trailing:
            .Trailing
        }
    }
}

extension TextAffinity {
    package init(cValue: UInt32) {
        self = cValue == nucleus.text.TextAffinityUpstream ? .upstream : .downstream
    }

    package var cValue: UInt32 {
        switch self {
        case .upstream:
            nucleus.text.TextAffinityUpstream
        case .downstream:
            nucleus.text.TextAffinityDownstream
        }
    }
}

extension TextDirection {
    package init(cValue: UInt32) {
        self = cValue == nucleus.text.TextDirectionRtl ? .rightToLeft : .leftToRight
    }
}

extension TextLayoutLine {
    fileprivate init(
        _ metrics: nucleus.text.TextLineMetrics,
        sourceText: String,
        didExceedMaximumLineCount: Bool,
        lineBreakMode: LineBreakMode,
        lineIndex: Int,
        lineCount: Int,
        coordinateScale: Double
    ) {
        let start = Int(metrics.startIndex)
        let end = Int(metrics.endIndex)
        let sourceRange = sourceText.clampedUTF16Range(start: start, end: end)
        let frame = Rect(
            x: Double(metrics.x) * coordinateScale,
            y: Double(metrics.y) * coordinateScale,
            width: Double(metrics.width) * coordinateScale,
            height: Double(metrics.height) * coordinateScale
        )
        let isLastVisibleLine = metrics.isLastVisibleLine || lineIndex == lineCount - 1
        self.init(
            text: sourceText.utf16Substring(
                start: sourceRange.lowerBound, end: sourceRange.upperBound),
            frame: frame,
            baselineOffsetFromTop: Double(metrics.baseline - metrics.y) * coordinateScale,
            sourceUTF16Range: sourceRange,
            endExcludingWhitespace: sourceText.clampedUTF16Offset(
                Int(metrics.endExcludingWhitespace)),
            endIncludingNewline: sourceText.clampedUTF16Offset(Int(metrics.endIncludingNewline)),
            lineNumber: Int(metrics.lineNumber),
            typographicAscent: Double(metrics.ascent) * coordinateScale,
            typographicDescent: Double(metrics.descent) * coordinateScale,
            unscaledAscent: Double(metrics.unscaledAscent) * coordinateScale,
            isHardBreak: metrics.hardBreak,
            isLastVisibleLine: isLastVisibleLine,
            isTruncated: didExceedMaximumLineCount && isLastVisibleLine
                && lineBreakMode == .byTruncatingTail
        )
    }
}

extension Font.Weight {
    package init(cValue: UInt32) {
        self.init(rawValue: Int(cValue))
    }

    package var cValue: UInt32 {
        UInt32(rawValue)
    }
}

extension Font.Width {
    package init(cValue: UInt32) {
        switch cValue {
        case nucleus.text.FontWidthCompressed:
            self = .compressed
        case nucleus.text.FontWidthCondensed:
            self = .condensed
        case nucleus.text.FontWidthExpanded:
            self = .expanded
        default:
            self = .standard
        }
    }

    package var cValue: UInt32 {
        switch self {
        case .compressed:
            nucleus.text.FontWidthCompressed
        case .condensed:
            nucleus.text.FontWidthCondensed
        case .standard:
            nucleus.text.FontWidthStandard
        case .expanded:
            nucleus.text.FontWidthExpanded
        }
    }
}

extension Font.Slant {
    package init(cValue: UInt32) {
        switch cValue {
        case nucleus.text.FontSlantItalic:
            self = .italic
        case nucleus.text.FontSlantOblique:
            self = .oblique
        default:
            self = .upright
        }
    }

    package var cValue: UInt32 {
        switch self {
        case .upright:
            nucleus.text.FontSlantUpright
        case .italic:
            nucleus.text.FontSlantItalic
        case .oblique:
            nucleus.text.FontSlantOblique
        }
    }
}

extension String {
    fileprivate func clampedUTF16Offset(_ offset: Int) -> Int {
        max(0, min(offset, utf16.count))
    }

    fileprivate func clampedUTF16Range(start: Int, end: Int) -> Range<Int> {
        let clampedStart = clampedUTF16Offset(start)
        let clampedEnd = max(clampedStart, clampedUTF16Offset(end))
        return clampedStart..<clampedEnd
    }

    fileprivate func utf16Substring(start: Int, end: Int) -> String {
        let range = clampedUTF16Range(start: start, end: end)
        let clampedStart = range.lowerBound
        let clampedEnd = range.upperBound
        let utf16Start = utf16.index(utf16.startIndex, offsetBy: clampedStart)
        let utf16End = utf16.index(utf16.startIndex, offsetBy: clampedEnd)
        guard
            let stringStart = String.Index(utf16Start, within: self),
            let stringEnd = String.Index(utf16End, within: self)
        else {
            return ""
        }
        return String(self[stringStart..<stringEnd])
    }
}

extension Int {
    fileprivate var clampedUInt32: UInt32 {
        UInt32(clamping: self)
    }
}
