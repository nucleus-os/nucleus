// The Windows appearance as a BitmeadowUI colour scheme. The host reads the
// personalization and accessibility settings when Windows reports that
// one changed; what scenes take from them is a pure function here.

#if os(Windows)
package import BitmeadowGraphics
package import BitmeadowUI

/// The settings the colour scheme derives from, as Windows stores them.
package struct WindowsAppearanceInput: Sendable, Equatable {
    /// `Themes\Personalize\AppsUseLightTheme`. Windows shows applications
    /// light when the value is absent.
    package var appsUseLightTheme: Bool
    /// `DWM\AccentColor`, `0xAABBGGRR`; nil when the user never chose one.
    package var accentColor: UInt32?
    /// `SPI_GETHIGHCONTRAST`'s `HCF_HIGHCONTRASTON`.
    package var highContrast: Bool
    /// `SPI_GETCLIENTAREAANIMATION`: Settings' "Animation effects".
    package var animatesClientArea: Bool
    /// `Themes\Personalize\EnableTransparency`.
    package var enablesTransparency: Bool
    /// `Accessibility\TextScaleFactor`: Settings' "Text size", in percent.
    package var textScalePercent: Int

    package init(
        appsUseLightTheme: Bool = true,
        accentColor: UInt32? = nil,
        highContrast: Bool = false,
        animatesClientArea: Bool = true,
        enablesTransparency: Bool = true,
        textScalePercent: Int = 100
    ) {
        self.appsUseLightTheme = appsUseLightTheme
        self.accentColor = accentColor
        self.highContrast = highContrast
        self.animatesClientArea = animatesClientArea
        self.enablesTransparency = enablesTransparency
        self.textScalePercent = textScalePercent
    }

    /// Windows' default accent, which applications show until the user
    /// chooses another.
    package static let defaultAccent = Color(r: 0, g: 120 / 255, b: 212 / 255, a: 1)

    /// A colour Windows stores as `0xAABBGGRR`, opaque: an accent has no
    /// transparency of its own.
    package static func color(abgr: UInt32) -> Color {
        Color(
            r: Float(abgr & 0xFF) / 255, g: Float(abgr >> 8 & 0xFF) / 255,
            b: Float(abgr >> 16 & 0xFF) / 255, a: 1)
    }
}

extension SystemColorScheme {
    /// Windows' high-contrast themes raise contrast. "Text size" scales
    /// text from 100 to 225 percent.
    package init(_ input: WindowsAppearanceInput) {
        self.init(
            environment: UIEnvironment(
                reducesMotion: !input.animatesClientArea,
                reducesTransparency: !input.enablesTransparency,
                increasesContrast: input.highContrast,
                appearance: input.appsUseLightTheme ? .light : .dark,
                textScale: Double(min(max(input.textScalePercent, 100), 225)) / 100),
            accentColor: input.accentColor.map(WindowsAppearanceInput.color(abgr:))
                ?? WindowsAppearanceInput.defaultAccent)
    }
}
#endif
