import CxxStdlib
import NucleusReactRuntimeCxxBridge
internal import NucleusUI
import NucleusUIEmbedder

/// The mounted view for an RN text component.
///
/// A real `View` subclass drawing through `draw(in:)`, like any other client of
/// the framework. It was previously a standalone text holder living *beside* a
/// plain `View`, because RN had no way to author content — the reason the
/// parallel commit path existed at all.
@MainActor
package final class ReactParagraphView: ReactHostView {
    private var textRuns: [TextRun] = []

    /// The paragraph's text, every run in order.
    package var text: String { textRuns.map(\.text).joined() }
    private var alignment: TextAlignment = .leading
    private var lineBreakMode: LineBreakMode = .byClipping
    private var numberOfLines: Int = 1
    private var lineHeight: Double?
    private var fallbackColor = Color(1, 1, 1, 1)

    func applyText(_ text: String, attributes: TextAttributesSnapshot?) {
        defer { setNeedsDisplay() }
        guard let attributes else {
            textRuns = []
            return
        }
        let font = attributes.font
        fallbackColor =
            attributes.textColor.map { Color($0.red, $0.green, $0.blue, $0.alpha) }
            ?? Color(1, 1, 1, 1)
        textRuns =
            text.isEmpty
            ? []
            : [
                TextRun(text: text, font: font, color: fallbackColor)
            ]
        alignment = attributes.nucleonAlignment
        lineBreakMode = attributes.nucleonLineBreakMode
        numberOfLines = max(1, attributes.maximumNumberOfLines)
        lineHeight = attributes.lineHeight > 0 ? attributes.lineHeight : nil
    }

    override var intrinsicContentSize: Size {
        let layout = textLayout(containerWidth: nil)
        return Size(
            width: layout.intrinsicSize.width,
            height: max(layout.intrinsicSize.height, lineHeight ?? 0)
        )
    }

    override func draw(in context: GraphicsContext) {
        guard !textRuns.isEmpty else { return }
        let width = frame.size.width
        let layout = textLayout(containerWidth: width > 0 ? width : nil)
        // Centre the line box vertically when the component asked for a line
        // height taller than the text needs.
        let targetLineHeight = lineHeight ?? layout.usedRect.size.height
        let y = max(0, (targetLineHeight - layout.usedRect.size.height) * 0.5)
        context.fillColor = fallbackColor
        context.draw(
            layout,
            in: Rect(
                x: 0, y: y,
                width: layout.usedRect.size.width,
                height: layout.usedRect.size.height))
    }

    private func textLayout(containerWidth: Double?) -> TextLayout {
        TextLayout(
            runs: textRuns,
            containerWidth: containerWidth,
            alignment: alignment,
            lineBreakMode: lineBreakMode,
            numberOfLines: numberOfLines,
            textSystem: uiContext.services.textSystem
        )
    }
}

extension TextAttributesSnapshot {
    fileprivate var font: Font {
        Font(
            descriptor: FontDescriptor(
                familyName: fontFamily.isEmpty ? nil : fontFamily,
                pointSize: fontSize > 0 ? fontSize : 14,
                weight: nucleonWeight,
                slant: nucleonSlant
            ))
    }

    fileprivate var nucleonAlignment: TextAlignment {
        switch alignment {
        case .center:
            .center
        case .trailing:
            .trailing
        case .natural, .leading:
            .leading
        }
    }

    fileprivate var nucleonLineBreakMode: LineBreakMode {
        switch lineBreakMode {
        case .truncatingTail:
            .byTruncatingTail
        case .wordWrapping:
            .byWordWrapping
        case .clipping:
            .byClipping
        }
    }

    private var nucleonWeight: Font.Weight {
        switch fontWeight {
        case 700...:
            .bold
        case 600..<700:
            .semibold
        case 500..<600:
            .medium
        default:
            .regular
        }
    }

    private var nucleonSlant: Font.Slant {
        switch fontSlant {
        case 1:
            .italic
        case 2:
            .oblique
        default:
            .upright
        }
    }
}
