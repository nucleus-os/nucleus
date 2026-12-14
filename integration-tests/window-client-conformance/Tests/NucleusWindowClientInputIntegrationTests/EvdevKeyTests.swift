import NucleusUI
import NucleusUITestSupport
import NucleusWindowClientWayland
import Testing

/// Native numbers can coincide with unrelated framework constants.
/// For example, evdev 2 names the digit 1 but raw value 2 means Return.
@Suite(.uiContext) struct EvdevKeyTests {
    // MARK: - The vocabulary is closed

    /// The defect, stated directly: no key on a keyboard may arrive as a
    /// framework code it does not mean.
    @Test func noEvdevCodeCollidesWithAnUnrelatedNamedKey() {
        // Every evdev code a PC keyboard produces, mapped, must either be the
        // key it actually is or `.unknown` — never something else.
        let expectations: [(UInt32, PhysicalKey)] = [
            (2, .digit1), (3, .digit2), (4, .digit3), (10, .digit9), (11, .digit0),
            (16, .letterQ), (17, .letterW), (30, .letterA), (44, .letterZ),
            (12, .minus), (13, .equal),
        ]
        for (code, expected) in expectations {
            #expect(
                PhysicalKey(linuxEvdevCode: code) == expected,
                "evdev \(code) must not resolve to anything else")
        }
    }

    /// The specific historical failures, kept as named cases because each one
    /// was a key a user could not type.
    @Test func digitsAreNotControlKeys() {
        #expect(PhysicalKey(linuxEvdevCode: 2) != .return, "the 1 key is not Return")
        #expect(PhysicalKey(linuxEvdevCode: 3) != .tab, "the 2 key is not Tab")
        #expect(PhysicalKey(linuxEvdevCode: 4) != .space, "the 3 key is not Space")
        #expect(PhysicalKey(linuxEvdevCode: 10) != .leftArrow, "the 9 key is not Left")
        #expect(PhysicalKey(linuxEvdevCode: 11) != .rightArrow, "the 0 key is not Right")
    }

    @Test func lettersAreNotNavigationKeys() {
        #expect(PhysicalKey(linuxEvdevCode: 16) != .pageUp, "q is not Page Up")
        #expect(PhysicalKey(linuxEvdevCode: 17) != .pageDown, "w is not Page Down")
    }

    /// An unmapped code resolves to nothing rather than to whatever constant
    /// happens to share its number. `characters` still carries the text.
    @Test func anUnmappedCodeIsUnknown() {
        #expect(PhysicalKey(linuxEvdevCode: 60000) == .unknown)
    }

    // MARK: - Control keys still map

    @Test func controlKeysMapAsBefore() {
        #expect(PhysicalKey(linuxEvdevCode: 1) == .escape)
        #expect(PhysicalKey(linuxEvdevCode: 14) == .delete, "backspace is delete")
        #expect(PhysicalKey(linuxEvdevCode: 15) == .tab)
        #expect(PhysicalKey(linuxEvdevCode: 28) == .return)
        #expect(PhysicalKey(linuxEvdevCode: 96) == .return, "keypad enter")
        #expect(PhysicalKey(linuxEvdevCode: 57) == .space)
        #expect(PhysicalKey(linuxEvdevCode: 111) == .forwardDelete)
    }

    @Test func navigationKeysMap() {
        #expect(PhysicalKey(linuxEvdevCode: 102) == .home)
        #expect(PhysicalKey(linuxEvdevCode: 103) == .upArrow)
        #expect(PhysicalKey(linuxEvdevCode: 104) == .pageUp)
        #expect(PhysicalKey(linuxEvdevCode: 105) == .leftArrow)
        #expect(PhysicalKey(linuxEvdevCode: 106) == .rightArrow)
        #expect(PhysicalKey(linuxEvdevCode: 107) == .end)
        #expect(PhysicalKey(linuxEvdevCode: 108) == .downArrow)
        #expect(PhysicalKey(linuxEvdevCode: 109) == .pageDown)
        #expect(PhysicalKey(linuxEvdevCode: 110) == .insert)
    }

    // MARK: - Letters, digits, function keys

    @Test func everyLetterMaps() {
        // evdev letter rows are not alphabetical, which is why the mapping is a
        // table rather than arithmetic.
        let rows: [(UInt32, PhysicalKey)] = [
            (16, .letterQ), (18, .letterE), (25, .letterP),
            (30, .letterA), (38, .letterL),
            (44, .letterZ), (50, .letterM),
        ]
        for (code, key) in rows {
            #expect(PhysicalKey(linuxEvdevCode: code) == key)
        }
    }

    @Test func everyDigitMaps() {
        for (index, code) in (UInt32(2)...UInt32(10)).enumerated() {
            #expect(PhysicalKey(linuxEvdevCode: code) == PhysicalKey.digit(index + 1))
        }
        #expect(PhysicalKey(linuxEvdevCode: 11) == .digit0, "0 sits after 9 on the row")
    }

    @Test func functionKeysMap() {
        #expect(PhysicalKey(linuxEvdevCode: 59) == .f1)
        #expect(PhysicalKey(linuxEvdevCode: 68) == .f10)
        // F11 and F12 are not contiguous with F1–F10 in evdev.
        #expect(PhysicalKey(linuxEvdevCode: 87) == .f11)
        #expect(PhysicalKey(linuxEvdevCode: 88) == .f12)
    }
}

/// A text field must insert the character a key produced, not act on a control
/// key that happened to share its platform code.
@MainActor
@Suite(.uiContext) struct TextFieldDigitEntryTests {
    private func makeField() -> TextField {
        let field = TextField()
        field.frame = Rect(x: 0, y: 0, width: 200, height: 24)
        return field
    }

    private func type(_ field: TextField, evdev: UInt32, characters: String) {
        var event = Event(type: .keyDown, location: .zero, timestampNanoseconds: 0)
        event.keyCode = PhysicalKey(linuxEvdevCode: evdev)
        event.characters = characters
        _ = field.handleEvent(event)
    }

    /// Typing a digit used to submit the field, move the caret, or insert a tab,
    /// depending on the digit — because the digit row resolved to control keys.
    @Test func digitsAreTypedRatherThanActedOn() {
        let field = makeField()
        var submitted = false
        field.onSubmit = { _ in submitted = true }

        // "1234567890" across the whole digit row.
        let row: [(UInt32, String)] = [
            (2, "1"), (3, "2"), (4, "3"), (5, "4"), (6, "5"),
            (7, "6"), (8, "7"), (9, "8"), (10, "9"), (11, "0"),
        ]
        for (code, character) in row { type(field, evdev: code, characters: character) }

        #expect(field.stringValue == "1234567890")
        #expect(!submitted, "no digit is Return")
    }

    @Test func composedTextSurvivesUnknownAndRemappedKeys() {
        let field = makeField()
        type(field, evdev: 60000, characters: "é")
        type(field, evdev: 16, characters: "a")
        #expect(field.stringValue == "éa")
    }

    @Test func lettersAreTypedRatherThanActedOn() {
        let field = makeField()
        type(field, evdev: 16, characters: "q")
        type(field, evdev: 17, characters: "w")
        #expect(field.stringValue == "qw")
    }

    /// The control keys must keep working, which is the other half of the
    /// contract.
    @Test func controlKeysStillAct() {
        let field = makeField()
        var submitted = false
        field.onSubmit = { _ in submitted = true }

        type(field, evdev: 2, characters: "1")
        type(field, evdev: 14, characters: "")  // backspace
        #expect(field.stringValue == "")

        type(field, evdev: 28, characters: "")  // return
        #expect(submitted)
    }
}
