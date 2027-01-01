import BitmeadowUI
import UITestSupport
import Testing

@testable import WindowClientInput

/// The `zwp_text_input_v3` mapping. The protocol object itself needs a live
/// compositor, so these cover the parts that are pure translation — content
/// type, hints, and preedit cursor offsets — plus the secure-entry guarantees
/// that must hold at this boundary.
@MainActor
@Suite(.uiContext) struct BitmeadowDesktopTextInputTests {
    // MARK: - Content type

    @Test func contentTypesMapOntoProtocolPurposes() {
        // Values from the protocol's own enumeration.
        #expect(BitmeadowDesktopTextInput.contentPurpose(.normal) == 0)
        #expect(BitmeadowDesktopTextInput.contentPurpose(.number) == 3)
        #expect(BitmeadowDesktopTextInput.contentPurpose(.phone) == 4)
        #expect(BitmeadowDesktopTextInput.contentPurpose(.url) == 5)
        #expect(BitmeadowDesktopTextInput.contentPurpose(.email) == 6)
        #expect(BitmeadowDesktopTextInput.contentPurpose(.name) == 7)
        #expect(BitmeadowDesktopTextInput.contentPurpose(.password) == 8)
        #expect(BitmeadowDesktopTextInput.contentPurpose(.pin) == 9)
    }

    @Test func hintsMapOntoProtocolFlags() {
        #expect(BitmeadowDesktopTextInput.contentHint([]) == 0)

        let spellcheck = BitmeadowDesktopTextInput.contentHint([.spellcheck])
        #expect(spellcheck & 0x2 != 0)

        let multiline = BitmeadowDesktopTextInput.contentHint([.multiline])
        #expect(multiline & 0x200 != 0)
    }

    /// A sensitive field must set both flags: `sensitive_data` asks the input
    /// method not to learn from or log the content, `hidden_text` that it not
    /// display it. Either one alone leaves a leak.
    @Test func sensitiveDataSetsBothProtectionFlags() {
        let hint = BitmeadowDesktopTextInput.contentHint([.sensitiveData])
        #expect(hint & 0x80 != 0, "sensitive_data")
        #expect(hint & 0x40 != 0, "hidden_text")
    }

    /// The whole chain from a secure field to the wire: a secure `TextField`
    /// reports `.password` and only `.sensitiveData`, which becomes a purpose
    /// and hint pair that tells the input method to protect the content.
    @Test func aSecureFieldReachesTheWireAsAProtectedPassword() {
        let field = TextField(string: "hunter2", isSecure: true)
        field.contentType = .email  // deliberately wrong; secure must win

        #expect(BitmeadowDesktopTextInput.contentPurpose(field.textInputContentType) == 8)
        let hint = BitmeadowDesktopTextInput.contentHint(field.textInputHints)
        #expect(hint & 0x80 != 0)
        #expect(hint & 0x40 != 0)
        #expect(hint & 0x2 == 0, "no spellcheck on a password")
    }

    /// And it sends no surrounding text at all, rather than an empty string —
    /// which would still tell the input method the caret moved.
    @Test func aSecureFieldOffersNoSurroundingText() {
        let field = TextField(string: "hunter2", isSecure: true)
        #expect(field.textInputSurroundingContext() == nil)
    }

    // MARK: - Preedit cursor

    /// The protocol gives the preedit cursor in UTF-8 bytes into the preedit
    /// string; the framework indexes UTF-16. Text outside the BMP is where a
    /// naive pass-through breaks.
    @Test func preeditCursorConvertsFromUTF8Bytes() {
        // "a" + 4-byte emoji + "b"
        let text = "a😀b"
        #expect(BitmeadowDesktopTextInput.utf16Offset(in: text, forUTF8: 0) == 0)
        #expect(BitmeadowDesktopTextInput.utf16Offset(in: text, forUTF8: 1) == 1)
        #expect(BitmeadowDesktopTextInput.utf16Offset(in: text, forUTF8: 5) == 3)
        #expect(BitmeadowDesktopTextInput.utf16Offset(in: text, forUTF8: 6) == 4)
    }

    @Test func aPreeditSelectionSpansTheGivenRange() throws {
        let range = try #require(
            BitmeadowDesktopTextInput.preeditSelection("にほんご", begin: 3, end: 6))
        #expect(range == 1..<2, "one character in, one character wide")
    }

    /// A negative cursor pair means "hide the cursor"; the field should not be
    /// handed a bogus range.
    @Test func aHiddenPreeditCursorYieldsNoSelection() {
        #expect(BitmeadowDesktopTextInput.preeditSelection("にほん", begin: -1, end: -1) == nil)
    }

    @Test func aReversedPreeditCursorIsNormalized() throws {
        let range = try #require(
            BitmeadowDesktopTextInput.preeditSelection("abcd", begin: 3, end: 1))
        #expect(range == 1..<3)
    }

    @Test func anOutOfRangePreeditCursorClampsToTheEnd() {
        #expect(BitmeadowDesktopTextInput.utf16Offset(in: "ab", forUTF8: 99) == 2)
    }

    @Test func aMidScalarOffsetClampsToThePreviousBoundary() {
        #expect(
            BitmeadowDesktopTextInput.utf16Offset(
                in: "a😀b",
                forUTF8: 3) == 1)
    }

    @Test func surroundingTextIsBoundedWithoutSplittingScalars() throws {
        let text = String(repeating: "é", count: 3_000)
        let cursor = 4_500
        let context = try #require(
            BitmeadowDesktopTextInput.boundedSurroundingContext(
                TextInputSurroundingContext(
                    text: text,
                    cursorByteOffset: cursor,
                    anchorByteOffset: cursor)))
        #expect(context.text.utf8.count <= 4_000)
        #expect(context.cursor >= 0)
        #expect(Int(context.cursor) <= context.text.utf8.count)
        #expect(
            context.text.utf8.index(
                context.text.utf8.startIndex,
                offsetBy: Int(context.cursor)
            ).samePosition(in: context.text) != nil)
    }

    @Test func malformedSurroundingOffsetsAndGeometryAreRejected() {
        #expect(
            BitmeadowDesktopTextInput.boundedSurroundingContext(
                TextInputSurroundingContext(
                    text: "a😀b",
                    cursorByteOffset: 3,
                    anchorByteOffset: 3)) == nil)
        #expect(
            BitmeadowDesktopTextInput.wireRectangle(
                Rect(
                    x: .nan,
                    y: 0,
                    width: 1,
                    height: 1)) == nil)
        #expect(
            BitmeadowDesktopTextInput.wireRectangle(
                Rect(
                    x: Double(Int32.max) * 2,
                    y: 0,
                    width: 1,
                    height: 1)) == nil)
    }

    // MARK: - The client contract the protocol drives

    /// The protocol's commit/preedit sequence drives the field through
    /// `TextInputClient`, the same API a keystroke uses — there is no second
    /// editing path for composed text.
    @Test func theProtocolSequenceDrivesTheFieldThroughTheClientSeam() {
        let field = TextField(string: "ab")
        field.setSelectedRange(2..<2)

        // preedit → commit, as an input method composing "日本" would send.
        field.setMarkedText("にほん", selectedRange: 3..<3)
        #expect(field.stringValue == "abにほん")
        #expect(field.hasMarkedText)

        field.insertText("日本")
        #expect(field.stringValue == "ab日本")
        #expect(!field.hasMarkedText)
    }

    /// `delete_surrounding_text` is applied before the commit string, because
    /// its byte offsets were computed against the pre-delete text.
    @Test func deleteSurroundingAppliesBeforeTheCommit() {
        let field = TextField(string: "abcd")
        field.setSelectedRange(4..<4)

        field.deleteSurroundingText(beforeBytes: 2, afterBytes: 0)
        field.insertText("XY")
        #expect(field.stringValue == "abXY")
    }

    /// The composite scrolling editor projects through the same protocol seam;
    /// the shell never depends on TextField inheritance.
    @Test func multilineTextViewUsesTheSharedShellInputContract() {
        let editor = TextView(string: "first\nsecond")
        editor.setSelectedRange(editor.stringValue.utf16.count..<editor.stringValue.utf16.count)

        #expect(editor.textInputHints.contains(.multiline))
        #expect(
            BitmeadowDesktopTextInput.contentHint(editor.textInputHints) & 0x200
                != 0)
        editor.setMarkedText("にほん", selectedRange: 3..<3)
        #expect(editor.hasMarkedText)
        editor.insertText("日本\nthird")

        #expect(editor.stringValue == "first\nsecond日本\nthird")
        #expect(!editor.hasMarkedText)
        let context = editor.textInputSurroundingContext()
        #expect(context?.text == editor.stringValue)
        #expect(context?.cursorByteOffset == editor.stringValue.utf8.count)
    }
}
