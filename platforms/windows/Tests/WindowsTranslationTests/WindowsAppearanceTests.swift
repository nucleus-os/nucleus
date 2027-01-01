// Windows' personalization and accessibility settings as the environment
// and palette every scene takes, and BitmeadowUI cursors as system cursors.

import BitmeadowGraphics
import BitmeadowUI
import Testing
import WindowsTranslation

struct WindowsAppearanceTests {
    @Test("Applications are light unless the user chose dark")
    func lightOrDark() {
        #expect(SystemColorScheme(WindowsAppearanceInput()).environment.appearance == .light)
        let dark = SystemColorScheme(WindowsAppearanceInput(appsUseLightTheme: false))
        #expect(dark.environment.appearance == .dark)
        #expect(dark.palette.surface == Palette.standard(for: .dark).surface)
    }

    @Test("The accent, stored as ABGR, becomes the primary role with a legible label")
    func accent() {
        // Settings' orange, #FF8C00, as Windows stores it.
        let orange = SystemColorScheme(WindowsAppearanceInput(accentColor: 0xFF00_8CFF))
        #expect(orange.palette.primary == Color(r: 1, g: 140 / 255, b: 0, a: 1))
        #expect(orange.palette.onPrimary == Color(r: 0, g: 0, b: 0, a: 1))

        // A stored alpha is not the accent's: Windows shows it opaque.
        let navy = SystemColorScheme(WindowsAppearanceInput(accentColor: 0x0050_2000))
        #expect(navy.palette.primary == Color(r: 0, g: 32 / 255, b: 80 / 255, a: 1))
        #expect(navy.palette.onPrimary == Color(r: 1, g: 1, b: 1, a: 1))
    }

    @Test("Without a chosen accent, applications show Windows' default blue")
    func defaultAccent() {
        let scheme = SystemColorScheme(WindowsAppearanceInput())
        #expect(scheme.palette.primary == WindowsAppearanceInput.defaultAccent)
    }

    @Test("Accessibility settings reach the environment")
    func accessibility() {
        let plain = SystemColorScheme(WindowsAppearanceInput()).environment
        #expect(!plain.reducesMotion && !plain.reducesTransparency && !plain.increasesContrast)
        #expect(plain.textScale == 1)

        let environment = SystemColorScheme(
            WindowsAppearanceInput(
                highContrast: true, animatesClientArea: false, enablesTransparency: false,
                textScalePercent: 150)
        ).environment
        #expect(environment.reducesMotion)
        #expect(environment.reducesTransparency)
        #expect(environment.increasesContrast)
        #expect(environment.textScale == 1.5)
    }

    @Test("High contrast raises the palette's contrast")
    func highContrast() {
        let input = WindowsAppearanceInput(accentColor: 0xFFD7_7800)
        var raised = input
        raised.highContrast = true
        #expect(
            SystemColorScheme(raised).palette
                == SystemColorScheme(input).palette.increasedContrast())
    }

    @Test("Text size outside Settings' range is held to it")
    func textScaleRange() {
        #expect(
            SystemColorScheme(WindowsAppearanceInput(textScalePercent: 50)).environment.textScale
                == 1)
        #expect(
            SystemColorScheme(WindowsAppearanceInput(textScalePercent: 400)).environment.textScale
                == 2.25)
    }

    @Test("Each cursor shows a system cursor of its kind")
    func cursors() {
        #expect(WindowsCursor.resource(.arrow) == 32512)
        #expect(WindowsCursor.resource(.text) == 32513)
        #expect(WindowsCursor.resource(.pointingHand) == 32649)
        #expect(WindowsCursor.resource(.resizeLeftRight) == 32644)
        #expect(WindowsCursor.resource(.resizeUpDown) == 32645)
        #expect(WindowsCursor.resource(.notAllowed) == 32648)
        #expect(WindowsCursor.resource(.grabbing) == 32646)
        // Every cursor names one of Windows' system cursors.
        let all: [Cursor] = [
            .arrow, .pointingHand, .text, .crosshair, .notAllowed, .grab, .grabbing,
            .resizeLeftRight, .resizeUpDown, .resizeNorthWestSouthEast, .resizeNorthEastSouthWest,
            .wait, .help,
        ]
        #expect(all.allSatisfy { (32512...32651).contains(WindowsCursor.resource($0)) })
    }
}
