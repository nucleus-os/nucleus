// IMM32 composition as edits of a BitmeadowUI text client. One
// WM_IME_COMPOSITION may carry a result string, which commits, and the
// composition that follows it, which becomes the client's marked text. The
// edits apply in the order the text-input-v3 adapter applies a `done`:
// abandon the old marked text, commit, then mark the new composition.

#if os(Windows)
package import BitmeadowUI

/// What the host reads of one WM_IME_COMPOSITION, in UTF-16 units as IMM32
/// and BitmeadowUI both index text.
package struct WindowsComposition: Sendable, Equatable {
    /// `GCS_RESULTSTR`: text the input method committed.
    package var result: String?
    /// `GCS_COMPSTR`: the composition now; empty when it was cleared.
    package var composition: String?
    /// `GCS_CURSORPOS`: the caret within the composition.
    package var cursor: Int?
    /// `GCS_COMPATTR`: one attribute per unit of the composition.
    package var attributes: [UInt8]

    package init(
        result: String? = nil, composition: String? = nil, cursor: Int? = nil,
        attributes: [UInt8] = []
    ) {
        self.result = result
        self.composition = composition
        self.cursor = cursor
        self.attributes = attributes
    }

    /// The `GCS_` flags of a WM_IME_COMPOSITION's lParam.
    package static let compositionString: UInt32 = 0x0008
    package static let compositionAttributes: UInt32 = 0x0010
    package static let cursorPosition: UInt32 = 0x0080
    package static let resultString: UInt32 = 0x0800
}

package enum WindowsCompositionEdit: Sendable, Equatable {
    /// Abandon the client's marked text.
    case unmark
    /// Commit text, replacing the selection.
    case insert(String)
    /// Show the composition as marked text with its caret and clause styles.
    case mark(String, selectedRange: Range<Int>?, styles: [TextInputPreeditSpan])
}

package enum WindowsCompositionTranslation {
    /// The edits one WM_IME_COMPOSITION makes of a client that holds marked
    /// text when `marked` is true.
    package static func edits(_ composition: WindowsComposition, marked: Bool)
        -> [WindowsCompositionEdit]
    {
        guard composition.result != nil || composition.composition != nil else { return [] }
        var edits: [WindowsCompositionEdit] = marked ? [.unmark] : []
        if let result = composition.result, !result.isEmpty {
            edits.append(.insert(result))
        }
        if let text = composition.composition, !text.isEmpty {
            let length = text.utf16.count
            let caret = composition.cursor.map { min(max($0, 0), length) }
            edits.append(
                .mark(
                    text, selectedRange: caret.map { $0..<$0 },
                    styles: styles(composition.attributes, length: length)))
        }
        return edits
    }

    /// Runs of equal attributes as preedit spans. The clause being converted
    /// shows selected; converted clauses around it, inactive; text still
    /// being typed, active.
    package static func styles(_ attributes: [UInt8], length: Int) -> [TextInputPreeditSpan] {
        var spans: [TextInputPreeditSpan] = []
        var start = 0
        let attributes = attributes.prefix(length)
        for (index, attribute) in attributes.enumerated()
        where index + 1 == attributes.count || attributes[index + 1] != attribute {
            spans.append(TextInputPreeditSpan(range: start..<(index + 1), style: style(attribute)))
            start = index + 1
        }
        return spans
    }

    private static func style(_ attribute: UInt8) -> TextInputPreeditStyle {
        switch attribute {
        case 0: .active  // ATTR_INPUT
        case 1: .selected  // ATTR_TARGET_CONVERTED
        case 2: .inactive  // ATTR_CONVERTED
        case 3: .highlighted  // ATTR_TARGET_NOTCONVERTED
        case 4: .incorrect  // ATTR_INPUT_ERROR
        default: .none  // ATTR_FIXEDCONVERTED
        }
    }

    /// Where the input method shows its candidates: below the caret, in
    /// the window's pixels, without covering the caret's line.
    package static func candidateArea(caret: Rect, scale: Double) -> (
        left: Int32, top: Int32, right: Int32, bottom: Int32
    ) {
        (
            Int32((caret.x * scale).rounded(.down)), Int32((caret.y * scale).rounded(.down)),
            Int32(((caret.x + max(caret.width, 1)) * scale).rounded(.up)),
            Int32(((caret.y + caret.height) * scale).rounded(.up))
        )
    }
}
#endif
