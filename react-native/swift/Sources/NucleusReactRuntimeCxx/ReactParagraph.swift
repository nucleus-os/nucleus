import CxxStdlib
import NucleusReactRuntimeCxxBridge
package import NucleusUI

/// A mounted paragraph's text, translated once from React Native's attributed
/// string. Fabric measures this description and the paragraph view draws it,
/// so a paragraph lays out the same way in both.
package struct ReactParagraph: Sendable, Equatable {
    /// One run of the paragraph, from the `Text` component it belongs to.
    package struct Fragment: Sendable, Equatable {
        package var text: String
        /// The `Text` component whose handlers a press on the run reaches.
        package var tag: Int
        package var style: TextStyle

        package init(text: String, tag: Int, style: TextStyle) {
            self.text = text
            self.tag = tag
            self.style = style
        }
    }

    package var fragments: [Fragment]
    package var paragraphStyle: ParagraphStyle
    /// Whether the reader may select and copy the text.
    package var selectable: Bool

    package init(
        fragments: [Fragment],
        paragraphStyle: ParagraphStyle = ParagraphStyle(maximumLineCount: 0),
        selectable: Bool = false
    ) {
        self.fragments = fragments
        self.paragraphStyle = paragraphStyle
        self.selectable = selectable
    }

    init(_ paragraph: borrowing nucleus.react.AttributedParagraph) {
        // Inline views take no text yet, so they contribute no run.
        fragments = paragraph.fragments.compactMap { fragment in
            guard !fragment.isAttachment else { return nil }
            return Fragment(
                text: String(fragment.text),
                tag: Int(fragment.tag),
                style: TextStyle(fragment))
        }
        let lineBreakMode: LineBreakMode =
            switch paragraph.ellipsizeMode {
            case .Clip: .byClipping
            case .Head: .byTruncatingHead
            case .Middle: .byTruncatingMiddle
            default: .byTruncatingTail
            }
        let alignment: TextAlignment =
            switch paragraph.alignment {
            case .Center: .center
            case .Right: .trailing
            default: .leading
            }
        let maximumLines = Int(paragraph.maximumNumberOfLines)
        paragraphStyle = ParagraphStyle(
            alignment: alignment,
            // Text wraps at word boundaries; the mode elides only the last
            // line a `numberOfLines` limit keeps.
            lineBreakMode: maximumLines > 0 ? lineBreakMode : .byWordWrapping,
            maximumLineCount: maximumLines)
        selectable = paragraph.selectable
    }

    package var attributedText: AttributedText {
        AttributedText(runs: fragments.map { TextRun(text: $0.text, style: $0.style) })
    }

    /// The `Text` component at a UTF-16 offset into the paragraph's text.
    package func tag(atUTF16Offset offset: Int) -> Int? {
        var start = 0
        for fragment in fragments {
            let end = start + fragment.text.utf16.count
            if offset < end { return fragment.tag }
            start = end
        }
        return fragments.last?.tag
    }

    /// Lays the paragraph out in `width`, unconstrained when `nil`.
    @MainActor
    package func layout(containerWidth: Double?, textSystem: TextSystem) -> TextLayout {
        TextLayout(
            attributedText: attributedText,
            containerWidth: containerWidth,
            paragraphStyle: paragraphStyle,
            textSystem: textSystem)
    }
}

extension TextStyle {
    /// A fragment's attributes as a NucleusUI text style.
    init(_ fragment: borrowing nucleus.react.TextFragment) {
        let family = String(fragment.fontFamily)
        // React Native draws text black unless a color is set.
        let foreground: Color =
            if let color = fragment.color.value { Color(color) } else { Color(0, 0, 0, 1) }
        let background: Color? =
            if let color = fragment.backgroundColor.value { Color(color) } else { nil }
        let decoration: Color? =
            if let color = fragment.decorationColor.value { Color(color) } else { nil }
        self.init(
            font: Font(
                descriptor: FontDescriptor(
                    familyName: family.isEmpty ? nil : family,
                    pointSize: fragment.fontSize,
                    weight: Font.Weight(rawValue: Int(fragment.fontWeight)),
                    slant: fragment.italic ? .italic : .upright)),
            color: foreground,
            backgroundColor: background,
            underline: fragment.underline,
            strikethrough: fragment.strikethrough,
            decorationColor: decoration,
            letterSpacing: Double(fragment.letterSpacing),
            lineHeight: fragment.lineHeight > 0 ? Double(fragment.lineHeight) : nil)
    }
}

extension Color {
    init(_ color: nucleus.react.Color) {
        self.init(color.red, color.green, color.blue, color.alpha)
    }
}

/// Fabric's text measurement, on the JavaScript thread: lays a paragraph out
/// with the text system the mounted paragraph view draws with, through its
/// measurer, so measured and drawn text agree.
package struct ReactTextMeasurer: Sendable {
    private let measurer: TextMeasurer

    package init(_ measurer: TextMeasurer) {
        self.measurer = measurer
    }

    func measure(_ request: borrowing nucleus.react.TextMeasureRequest)
        -> nucleus.react.TextMeasureResult
    {
        let paragraph = ReactParagraph(request.paragraph)
        let maximumWidth = Double(request.maximumWidth)
        let size =
            measurer.measure(
                paragraph.attributedText,
                containerWidth: maximumWidth > 0 ? maximumWidth : nil,
                paragraphStyle: paragraph.paragraphStyle)?.size ?? Size(width: 0, height: 0)
        return nucleus.react.TextMeasureResult(
            width: Float(maximumWidth > 0 ? min(size.width, maximumWidth) : size.width),
            height: Float(size.height))
    }
}
