/// What the desktop asks of its outputs beside frames and the cursor. The
/// output backend answers from what it knows of each output, without waiting
/// for the renderer.
@MainActor
package protocol OutputControls: AnyObject {
    /// The primary-plane layouts of `outputID` the renderer also samples, so a
    /// buffer in one composites when direct scanout is blocked; nil when the
    /// output has no attached plane or they share none.
    func scanoutTranche(outputID: UInt64) -> RenderDmabufScanoutTranche?
    /// The entries of `outputID`'s gamma ramp; 0 when it has none.
    func gammaRampSize(outputID: UInt64) -> UInt32
    /// Apply `ramp` from its output's next frame; false when the output takes
    /// none.
    func applyGamma(_ ramp: RenderGammaRamp) -> Bool
    /// Drop `outputID`'s gamma ramp.
    func clearGamma(outputID: UInt64)
    /// Present `outputID` on its next frame even with nothing new to draw.
    func forcePresent(outputID: UInt64)
}
