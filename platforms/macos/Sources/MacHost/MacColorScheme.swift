// The Mac's appearance as a BitmeadowUI colour scheme. The host reads the
// effective appearance, the accent colour, and the accessibility display options
// whenever any of them changes.

#if os(macOS)
package import BitmeadowUI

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

extension SystemColorScheme {
    /// Dark appearances name `DarkAqua`; the high-contrast appearances also
    /// raise contrast.
    package init(_ input: MacAppearanceInput) {
        let appearance: Appearance =
            input.appearanceName.contains("DarkAqua") ? .dark : .light
        self.init(
            environment: UIEnvironment(
                reducesMotion: input.reducesMotion,
                reducesTransparency: input.reducesTransparency,
                increasesContrast: input.increasesContrast
                    || input.appearanceName.contains("HighContrast"),
                appearance: appearance),
            accentColor: input.accentColor)
    }
}
#endif
