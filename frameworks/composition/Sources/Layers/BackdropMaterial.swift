package import BitmeadowComposition
internal import BitmeadowGraphics

// Backdrop discriminators and the semantic visual-effect value pass unchanged
// through authoring and commit, so BitmeadowComposition owns them.

package typealias BackdropMaterialKind = BitmeadowComposition.BackdropMaterialKind
package typealias BackdropBlendingMode = BitmeadowComposition.BackdropBlendingMode
package typealias BackdropState = BitmeadowComposition.BackdropState
package typealias BackdropAppearance = BitmeadowComposition.BackdropAppearance
package typealias BackdropMask = BitmeadowComposition.BackdropMask
package typealias EffectShape = BitmeadowComposition.EffectShape

/// Producer-side description of a backdrop. Role-level only — kernel
/// parameters (passes/offset/noise/saturation/alpha) are decided by the
/// consumer-side BackdropCatalog from `(material, state, appearance)` plus
/// the per-appearance intensity override.
package typealias BackdropMaterial = BitmeadowComposition.VisualEffect

extension BitmeadowComposition.VisualEffect {
    // The consumer ignores blending mode when the material is `.none`.
    package static let none = BackdropMaterial(
        material: .none, blendingMode: .behindWindow, opacity: 0)
    package static let popover = BackdropMaterial(
        material: .popover, blendingMode: .behindWindow, cornerRadius: 18, opacity: 1)
    package static let hudWindow = BackdropMaterial(
        material: .hudWindow, blendingMode: .behindWindow, cornerRadius: 18, opacity: 1)

    /// Returns this material with `tint.a` (mix factor) attenuated by
    /// `factor` (clamped to [0, 1]).
    package func attenuatingTint(by factor: Float) -> BackdropMaterial {
        withTint(
            BitmeadowGraphics.Color(
                r: tint.r, g: tint.g, b: tint.b, a: tint.a * max(0, min(1, factor)),
                in: .extendedSRGB))
    }
}
