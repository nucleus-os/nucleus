#if os(macOS)
import AppKit
import BitmeadowApp
import MacHost
import BitmeadowUI
import Testing

/// Cursor, appearance, and window-role mappings, checked as values.
@Suite struct MacPresentationMappingTests {
    @Test func everyCursorHasASystemCursor() {
        let expected: [Cursor: MacCursorShape] = [
            .arrow: .arrow,
            .pointingHand: .pointingHand,
            .text: .iBeam,
            .crosshair: .crosshair,
            .notAllowed: .operationNotAllowed,
            .grab: .openHand,
            .grabbing: .closedHand,
            .resizeLeftRight: .columnResize,
            .resizeUpDown: .rowResize,
            .resizeNorthWestSouthEast: .frameResizeNorthWestSouthEast,
            .resizeNorthEastSouthWest: .frameResizeNorthEastSouthWest,
            .wait: .arrow,
            .help: .arrow,
        ]
        #expect(Set(expected.keys) == Set(Cursor.allCases))
        for cursor in Cursor.allCases {
            #expect(MacCursorShape(cursor) == expected[cursor], "\(cursor)")
        }
    }

    @Test func theEffectiveAppearanceChoosesTheColorScheme() {
        let accent = Color(0.0, 0.48, 1.0, 1)
        let dark = SystemColorScheme(
            MacAppearanceInput(appearanceName: "NSAppearanceNameDarkAqua", accentColor: accent))
        #expect(dark.environment.appearance == .dark)
        #expect(!dark.environment.increasesContrast)
        #expect(dark.palette.surface == Palette.dark.surface)

        let light = SystemColorScheme(
            MacAppearanceInput(appearanceName: "NSAppearanceNameAqua", accentColor: accent))
        #expect(light.environment.appearance == .light)
        #expect(light.palette.surface == Palette.light.surface)

        let highContrast = SystemColorScheme(
            MacAppearanceInput(
                appearanceName: "NSAppearanceNameAccessibilityHighContrastDarkAqua",
                accentColor: accent))
        #expect(highContrast.environment.appearance == .dark)
        #expect(highContrast.environment.increasesContrast)
    }

    @Test func theAccentColorIsThePalettesAccent() {
        let blue = SystemColorScheme(
            MacAppearanceInput(
                appearanceName: "NSAppearanceNameAqua", accentColor: Color(0.0, 0.48, 1.0, 1)))
        #expect(blue.palette.primary == Color(0.0, 0.48, 1.0, 1))
        #expect(SemanticColor.accent.resolve(in: blue.palette) == Color(0.0, 0.48, 1.0, 1))
        #expect(blue.palette.onPrimary == Color(1, 1, 1, 1))

        let yellow = SystemColorScheme(
            MacAppearanceInput(
                appearanceName: "NSAppearanceNameDarkAqua", accentColor: Color(1.0, 0.8, 0.0, 1)))
        #expect(yellow.palette.primary == Color(1.0, 0.8, 0.0, 1))
        #expect(yellow.palette.onPrimary == Color(0, 0, 0, 1))
    }

    @Test func accessibilityDisplayOptionsReachTheEnvironment() {
        let scheme = SystemColorScheme(
            MacAppearanceInput(
                appearanceName: "NSAppearanceNameAqua", accentColor: Color(0, 0, 1, 1),
                reducesMotion: true, reducesTransparency: true, increasesContrast: true))
        #expect(scheme.environment.reducesMotion)
        #expect(scheme.environment.reducesTransparency)
        #expect(scheme.environment.increasesContrast)
    }

    @Test func applicationScenesAreWindowsAndOtherRolesArePanels() {
        let application = MacWindowStyle(role: .application, activationPolicy: .automatic)
        #expect(application.kind == .window)
        #expect(application.styleMask.contains([.titled, .closable, .resizable]))
        #expect(application.level == .normal)

        let lock = MacWindowStyle(role: .lock, activationPolicy: .automatic)
        #expect(lock.kind == .panel)
        #expect(lock.level == .screenSaver)
        #expect(!lock.styleMask.contains(.nonactivatingPanel))

        let popup = MacWindowStyle(role: .popup, activationPolicy: .automatic)
        #expect(popup.kind == .panel)
        #expect(popup.isFloatingPanel)
    }

    @Test func aNonactivatingSceneIsANonactivatingPanel() {
        let notice = MacWindowStyle(role: .notification, activationPolicy: .nonactivating)
        #expect(notice.kind == .panel)
        #expect(notice.styleMask.contains(.nonactivatingPanel))

        let application = MacWindowStyle(role: .application, activationPolicy: .nonactivating)
        #expect(application.kind == .panel)
        #expect(application.styleMask.contains([.titled, .nonactivatingPanel]))
    }
}
#endif
