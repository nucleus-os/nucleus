#if os(Linux)
package import WaylandClientDispatch

/// The scale one surface renders at, and the logical size its buffer shows
/// at.
///
/// The compositor names the scale over `wp_fractional_scale_v1`; the surface
/// renders a buffer of its logical size times that scale, rounded, and a
/// `wp_viewport` shows it at its logical size, one buffer pixel per output
/// pixel. Without those protocols the surface renders at its output's integer
/// scale, set as the buffer scale.
@MainActor
package final class BitmeadowDesktopSurfaceScale {
    private let surface: WaylandProxy<WlSurfaceClient>
    private var fractionalScale: WaylandProxy<WpFractionalScaleV1Client>?
    private var viewport: WaylandProxy<WpViewportClient>?
    private let integerScale: () -> Int32
    /// The compositor's preferred scale, once it has named one.
    package private(set) var preferred: Double?
    /// Called when the preferred scale changes: the surface renders again at
    /// `scale`.
    package var onChange: ((Double) -> Void)?

    /// Bind the scale protocols for `surface`, before its first commit, so the
    /// compositor can name the scale with its first configure. `integerScale`
    /// is the fallback when the compositor lacks them.
    package init(
        client: BitmeadowDesktopConnection,
        surface: WaylandProxy<WlSurfaceClient>,
        integerScale: @escaping () -> Int32 = { 1 }
    ) throws(WaylandProxyError) {
        self.surface = surface
        self.integerScale = integerScale
        if let manager = client.fractionalScale, let viewporter = client.viewporter {
            let fractionalScale = try manager.getFractionalScale(surface: surface)
            try fractionalScale.installListener(self)
            self.fractionalScale = fractionalScale
            viewport = try viewporter.getViewport(surface: surface)
        }
    }

    isolated deinit {}

    /// Whether a buffer of any pixel size can be shown at a logical size.
    package var showsBuffersAtLogicalSize: Bool { viewport != nil }

    /// The scale to render at: the compositor's preferred scale, or the
    /// output's integer scale until it names one or without the protocols.
    package var scale: Double { preferred ?? Double(max(1, integerScale())) }

    /// Show the next committed buffer at `width` × `height` logical points.
    /// Without a viewport, the buffer scale is the integer scale instead.
    package func setLogicalSize(width: Int32, height: Int32) throws(WaylandProxyError) {
        guard width > 0, height > 0 else { return }
        try surface.stage(.viewport) { () throws(WaylandProxyError) in
            if let viewport {
                try viewport.setDestination(width: width, height: height)
            } else {
                try surface.setBufferScale(scale: Int32(scale))
            }
        }
    }

    /// Release the scale protocols; the surface keeps its last buffer.
    package func destroy() {
        try? fractionalScale?.destroy()
        fractionalScale = nil
        try? viewport?.destroy()
        viewport = nil
    }
}

extension BitmeadowDesktopSurfaceScale: WpFractionalScaleV1Events {
    package func preferredScale(
        _ proxy: WaylandBorrowedProxy<WpFractionalScaleV1Client>,
        scale: UInt32
    ) {
        guard scale > 0 else { return }
        let value = Double(scale) / 120
        guard value != preferred else { return }
        preferred = value
        onChange?(value)
    }
}
#endif
