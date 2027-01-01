internal import Layers

/// A clear filter over the content drawn earlier in the same window.
/// Add subviews above it for independent outlines, controls or a tint.
@MainActor
public final class BackdropView: View {
    /// The filter applied inside the view's rounded bounds.
    public enum Effect: Sendable, Equatable {
        /// Gaussian standard deviation in logical points, limited to 128.
        /// Nonpositive or nonfinite values disable the blur.
        case gaussianBlur(sigma: Double)
    }

    /// Changing the filter invalidates the current backdrop.
    public var effect: Effect {
        didSet { if effect != oldValue { updateBackdrop() } }
    }

    /// Rounds the filter boundary using the largest corner radius.
    public override var cornerRadius: CornerRadius {
        didSet { if cornerRadius != oldValue { updateBackdrop() } }
    }

    /// Create a noninteractive backdrop. Reduce Transparency replaces it with a solid surface.
    public init(effect: Effect) {
        self.effect = effect
        super.init(layerDescriptor: LayerDescriptor(kind: .backdrop))
        isAccessibilityElement = false
        isHitTestingEnabled = false
        updateBackdrop()
    }

    isolated deinit {}

    private var material: BackdropMaterial {
        guard !uiContext.environment.reducesTransparency else { return .none }
        switch effect {
        case .gaussianBlur(let sigma):
            guard sigma.isFinite, sigma > 0 else { return .none }
            var material = BackdropMaterial(
                material: .default, blendingMode: .withinWindow, state: .active,
                cornerRadius: cornerRadius.largest, opacity: 1)
            material.clearBlurSigma = Float(min(128, sigma))
            return material
        }
    }

    private func updateBackdrop() {
        setProperties(ViewProperties(backdropMaterial: material))
        backgroundColor = uiContext.environment.reducesTransparency ? effectivePalette.surface : nil
        setNeedsDisplay()
    }

    /// Retained geometry and backdrop for the current environment.
    public override var properties: ViewProperties {
        ViewProperties(frame: frame, isHidden: isHidden, backdropMaterial: material)
    }

    /// Changes that affect the filter and opaque fallback.
    public override var environmentDependencies: UIEnvironmentChanges {
        [.reducedTransparency, .appearance]
    }

    /// Refreshes the backdrop after an appearance or accessibility change.
    public override func environmentDidChange(_ changes: UIEnvironmentChanges) {
        updateBackdrop()
        super.environmentDidChange(changes)
    }
}
