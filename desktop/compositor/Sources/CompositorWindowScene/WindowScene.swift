package import Layers

package struct WindowScene: Sendable, Equatable {
    package var surfaceID: UInt64
    /// The window's frame: its position and size, shadow, corner radii, and
    /// border. A window motion is a spring on this layer alone; every other
    /// layer follows its presented bounds.
    package var rootLayer: LayerID
    /// The content viewport inside the chrome insets, which autoresizes with
    /// the root and clips the client's content to the window's corners.
    package var contentLayer: LayerID
    /// The client's surface tree: the viewport's model size, scaled to fill
    /// the viewport's presented bounds, so the content rests unscaled and
    /// stretches with the frame while it moves.
    package var surfaceLayer: LayerID
    package var popupLayer: LayerID
    package var backingLayer: LayerID?
    /// The part of the client's buffer the backing layer shows, which a
    /// snapshot of that buffer shows too.
    package var contentSample: ContentSample?
    package var frame: GeometryRect
    /// While a resize waits for or dissolves into the client's new content:
    /// the snapshot of its old content, at the viewport size it was taken
    /// at, scaled to fill the viewport above the surface tree. Nil otherwise.
    package var snapshotLayer: LayerID?
    /// The snapshot itself inside `snapshotLayer`, where the client's buffer
    /// was when it was taken.
    package var snapshotContentLayer: LayerID?
    /// Server-drawn titlebar band (the `NSThemeFrame` titlebar). A child of root in the
    /// reserved top inset, carrying a `.titlebar` backdrop material. Nil for borderless /
    /// fullscreen windows (no chrome).
    package var titlebarLayer: LayerID?
    /// Traffic-light control cluster — a fixed-size paint layer in the titlebar holding the
    /// close/minimize/maximize circles. Nil when the window has no titlebar.
    package var titlebarButtonLayer: LayerID?
    /// The focus state the button cluster was last painted for, so the circles repaint only
    /// when key-window focus flips rather than every frame. Nil until first painted.
    package var titlebarButtonsFocused: Bool?
    /// The hovered / pressed control button the cluster was last painted for, as the 1-based
    /// button code (0 = none, 1 = close, 2 = minimize, 3 = maximize). Driven by
    /// `setChromeButtonState` independently of layout so a hover or press repaints just the
    /// cluster.
    package var titlebarButtonsHovered: UInt32 = 0
    package var titlebarButtonsPressed: UInt32 = 0
    /// Titlebar band height, cached at layout so the layout-independent button repaint
    /// (`setChromeButtonState`) can size the cluster without a fresh layout pass.
    package var titlebarHeight: Double = 0

    package init(
        surfaceID: UInt64,
        rootLayer: LayerID,
        contentLayer: LayerID,
        surfaceLayer: LayerID,
        popupLayer: LayerID = LayerID(rawValue: 0),
        backingLayer: LayerID? = nil,
        frame: GeometryRect = .zero,
        titlebarLayer: LayerID? = nil,
        titlebarButtonLayer: LayerID? = nil,
        titlebarButtonsFocused: Bool? = nil
    ) {
        self.surfaceID = surfaceID
        self.rootLayer = rootLayer
        self.contentLayer = contentLayer
        self.surfaceLayer = surfaceLayer
        self.popupLayer = popupLayer
        self.backingLayer = backingLayer
        self.frame = frame
        self.titlebarLayer = titlebarLayer
        self.titlebarButtonLayer = titlebarButtonLayer
        self.titlebarButtonsFocused = titlebarButtonsFocused
    }
}
