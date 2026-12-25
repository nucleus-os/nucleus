import CompositorInputC
import Testing

@testable import CompositorInput

@MainActor
@Suite struct KeyComposerTests {
    private let acute = UInt32(XKB_KEY_dead_acute)
    private let e = UInt32(XKB_KEY_e)
    private let x = UInt32(XKB_KEY_x)

    private func composer() throws -> KeyComposer {
        try #require(KeyComposer(locale: "en_US.UTF-8"))
    }

    @Test func anAccentJoinsTheLetterAfterIt() throws {
        let composer = try composer()
        #expect(composer.press(keycode: 13, keysym: acute) == .init(preedit: "´", taken: true))
        #expect(composer.isComposing)
        // Shift on the way to a capital ends nothing.
        let shift = composer.press(keycode: 42, keysym: UInt32(XKB_KEY_Shift_L))
        #expect(shift == .init(preedit: "´", taken: false))
        #expect(composer.press(keycode: 18, keysym: e) == .init(commit: "é", taken: true))
        #expect(composer.press(keycode: 18, keysym: e) == .init(taken: false))
    }

    @Test func anAccentThatFitsNoLetterStandsBeforeIt() throws {
        let composer = try composer()
        _ = composer.press(keycode: 13, keysym: acute)
        #expect(composer.press(keycode: 45, keysym: x) == .init(commit: "´", taken: false))
        #expect(!composer.isComposing)
    }

    @Test func backspaceAndEscapeTakeAnAccentBack() throws {
        let composer = try composer()
        for keysym in [UInt32(XKB_KEY_BackSpace), UInt32(XKB_KEY_Escape)] {
            _ = composer.press(keycode: 13, keysym: acute)
            #expect(composer.press(keycode: 14, keysym: keysym) == .init(taken: true))
            #expect(composer.press(keycode: 14, keysym: keysym) == .init(taken: false))
        }
    }

    @Test func aComposeSequenceMakesItsCharacter() throws {
        let composer = try composer()
        _ = composer.press(keycode: 127, keysym: UInt32(XKB_KEY_Multi_key))
        let o = UInt32(XKB_KEY_o)
        #expect(composer.press(keycode: 24, keysym: o) == .init(preedit: "o", taken: true))
        #expect(composer.press(keycode: 46, keysym: UInt32(XKB_KEY_c)).commit == "©")
    }

    @Test func aKeyTakenIsReleasedUnheard() throws {
        let composer = try composer()
        _ = composer.press(keycode: 13, keysym: acute)
        _ = composer.press(keycode: 45, keysym: x)
        #expect(composer.release(keycode: 13))
        #expect(!composer.release(keycode: 13))
        #expect(!composer.release(keycode: 45))
    }
}
