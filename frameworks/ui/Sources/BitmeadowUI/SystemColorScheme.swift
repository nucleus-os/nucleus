// The system appearance as what a scene shows. A host reads the system's
// light or dark setting, its accent colour and its accessibility display
// options; the environment and palette every scene takes from them are a
// pure function over those values, the same on every platform.

import BitmeadowGraphics

/// What every scene's UI context and palette take from the system.
package struct SystemColorScheme: Sendable, Equatable {
    package var environment: UIEnvironment
    package var palette: Palette

    /// The accent colour becomes the palette's primary role — what
    /// `SemanticColor.accent` resolves to — with a legible label colour on
    /// top of it. A system that asks for more contrast raises the palette's.
    package init(environment: UIEnvironment, accentColor: Color) {
        self.environment = environment
        var palette = Palette.standard(for: environment.appearance)
        palette.primary = accentColor
        palette.onPrimary = Self.label(on: accentColor)
        self.palette = environment.increasesContrast ? palette.increasedContrast() : palette
    }

    private static func label(on background: Color) -> Color {
        let luminance =
            0.2126 * background.r + 0.7152 * background.g + 0.0722 * background.b
        return luminance > 0.45 ? Color(0, 0, 0, 1) : Color(1, 1, 1, 1)
    }
}
