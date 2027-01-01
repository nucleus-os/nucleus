// IMM32 composition as edits of a text client, and where its candidates
// show.

import BitmeadowUI
import Testing
import WindowsTranslation

struct WindowsCompositionTests {
    @Test("A composition becomes marked text with its caret and clause styles")
    func composition() {
        let edits = WindowsCompositionTranslation.edits(
            WindowsComposition(composition: "かんじ", cursor: 2, attributes: [0, 0, 0]),
            marked: false)
        #expect(
            edits == [
                .mark(
                    "かんじ", selectedRange: 2..<2,
                    styles: [TextInputPreeditSpan(range: 0..<3, style: .active)])
            ])
    }

    @Test("An update abandons the old marked text before marking the new")
    func update() {
        let edits = WindowsCompositionTranslation.edits(
            WindowsComposition(composition: "漢字", cursor: 2, attributes: [1, 1]), marked: true)
        #expect(
            edits == [
                .unmark,
                .mark(
                    "漢字", selectedRange: 2..<2,
                    styles: [TextInputPreeditSpan(range: 0..<2, style: .selected)]),
            ])
    }

    @Test("A result commits, then the composition that follows it is marked")
    func resultThenComposition() {
        let edits = WindowsCompositionTranslation.edits(
            WindowsComposition(result: "漢字", composition: "か", cursor: 1, attributes: [0]),
            marked: true)
        #expect(
            edits == [
                .unmark, .insert("漢字"),
                .mark(
                    "か", selectedRange: 1..<1,
                    styles: [TextInputPreeditSpan(range: 0..<1, style: .active)]),
            ])
    }

    @Test("A result alone commits; a cleared composition only unmarks")
    func resultAndClear() {
        #expect(
            WindowsCompositionTranslation.edits(WindowsComposition(result: "語"), marked: true)
                == [.unmark, .insert("語")])
        #expect(
            WindowsCompositionTranslation.edits(WindowsComposition(composition: ""), marked: true)
                == [.unmark])
        // A message naming neither string changes nothing.
        #expect(
            WindowsCompositionTranslation.edits(WindowsComposition(cursor: 1), marked: true).isEmpty
        )
    }

    @Test("Without a cursor the composition hides its caret; a cursor past its end is held to it")
    func cursor() {
        #expect(
            WindowsCompositionTranslation.edits(
                WindowsComposition(composition: "ab"), marked: false)
                == [.mark("ab", selectedRange: nil, styles: [])])
        #expect(
            WindowsCompositionTranslation.edits(
                WindowsComposition(composition: "ab", cursor: 9), marked: false)
                == [.mark("ab", selectedRange: 2..<2, styles: [])])
    }

    @Test("Each run of one attribute is one span, in UTF-16 units")
    func clauseStyles() {
        // Converted, the clause under conversion, then text still typed.
        #expect(
            WindowsCompositionTranslation.styles([2, 2, 1, 1, 1, 0], length: 6) == [
                TextInputPreeditSpan(range: 0..<2, style: .inactive),
                TextInputPreeditSpan(range: 2..<5, style: .selected),
                TextInputPreeditSpan(range: 5..<6, style: .active),
            ])
        #expect(
            WindowsCompositionTranslation.styles([3, 4, 5], length: 3) == [
                TextInputPreeditSpan(range: 0..<1, style: .highlighted),
                TextInputPreeditSpan(range: 1..<2, style: .incorrect),
                TextInputPreeditSpan(range: 2..<3, style: .none),
            ])
        // Attributes past the composition's end style nothing.
        #expect(
            WindowsCompositionTranslation.styles([0, 0, 1], length: 2) == [
                TextInputPreeditSpan(range: 0..<2, style: .active)
            ])
        #expect(WindowsCompositionTranslation.styles([], length: 0).isEmpty)
    }

    @Test("Candidates show below the caret, in the window's pixels")
    func candidateArea() {
        let area = WindowsCompositionTranslation.candidateArea(
            caret: Rect(x: 10.2, y: 20, width: 0, height: 15.5), scale: 2)
        #expect(area.left == 20)
        #expect(area.top == 40)
        #expect(area.right == 23)
        #expect(area.bottom == 71)
    }
}
