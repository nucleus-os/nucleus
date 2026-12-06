// The system appearance as a NucleusUI colour scheme. The host reads the
// effective appearance, the accent colour, and the accessibility display options
// whenever any of them changes; turning them into an environment and a palette
// is a pure function over those values.

#if os(macOS)
package import NucleusUI

/// The system appearance values the colour scheme derives from.
package struct MacAppearanceInput: Sendable, Equatable {
    /// `NSAppearance.Name.rawValue` of the effective appearance's best match
    /// among the aqua, dark aqua, and high-contrast appearances.
    package var appearanceName: String
    /// `NSColor.controlAccentColor`, in sRGB.
    package var accentColor: Color
    /// `NSWorkspace.accessibilityDisplayShouldReduceMotion`.
    package var reducesMotion: Bool
    /// `NSWorkspace.accessibilityDisplayShouldReduceTransparency`.
    package var reducesTransparency: Bool
    /// `NSWorkspace.accessibilityDisplayShouldIncreaseContrast`.
    package var increasesContrast: Bool

    package init(
        appearanceName: String,
        accentColor: Color,
        reducesMotion: Bool = false,
        reducesTransparency: Bool = false,
        increasesContrast: Bool = false
    ) {
        self.appearanceName = appearanceName
        self.accentColor = accentColor
        self.reducesMotion = reducesMotion
        self.reducesTransparency = reducesTransparency
        self.increasesContrast = increasesContrast
    }
}

/// What every scene's UI context and palette take from the system.
package struct MacColorScheme: Sendable, Equatable {
    package var environment: UIEnvironment
    package var palette: Palette

    /// Dark appearances name `DarkAqua`; the high-contrast appearances also
    /// raise contrast. The accent colour becomes the palette's primary role —
    /// what `SemanticColor.accent` resolves to — with a legible label colour on
    /// top of it.
    package init(_ input: MacAppearanceInput) {
        let appearance: Appearance =
            input.appearanceName.contains("DarkAqua") ? .dark : .light
        let increasesContrast =
            input.increasesContrast || input.appearanceName.contains("HighContrast")
        environment = UIEnvironment(
            reducesMotion: input.reducesMotion,
            reducesTransparency: input.reducesTransparency,
            increasesContrast: increasesContrast,
            appearance: appearance)
        var palette = Palette.standard(for: appearance)
        palette.primary = input.accentColor
        palette.onPrimary = Self.label(on: input.accentColor)
        self.palette = increasesContrast ? palette.increasedContrast() : palette
    }

    private static func label(on background: Color) -> Color {
        let luminance =
            0.2126 * background.r + 0.7152 * background.g + 0.0722 * background.b
        return luminance > 0.45 ? Color(0, 0, 0, 1) : Color(1, 1, 1, 1)
    }
}
#endif
