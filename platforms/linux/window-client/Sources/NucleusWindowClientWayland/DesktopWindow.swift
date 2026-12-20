#if os(Linux)
import Glibc
public import NucleusWindowClientContracts
package import WaylandClientDispatch

/// A top-level application window: an `xdg_toplevel` surface on the desktop compositor.
///
/// Creating the window sets its title and application ID and commits the empty surface;
/// the compositor answers with a configure delivered through `onEvent`.
@MainActor
public final class NucleusDesktopWindow {
    package let surface: WaylandProxy<WlSurfaceClient>
    fileprivate let xdgSurface: WaylandProxy<XdgSurfaceClient>
    private let toplevel: WaylandProxy<XdgToplevelClient>
    private weak var connection: NucleusDesktopConnection?
    private var destination: (width: Int32, height: Int32)?
    private var opaqueBacking = false
    private var fullOpacity = true
    private var declaredOpaqueSize: (width: Int32, height: Int32)?
    private var alpha: WaylandProxy<WpAlphaModifierSurfaceV1Client>?
    private var surfaceScale: NucleusDesktopSurfaceScale?
    package private(set) var isFullScreen = false
    private var pendingFullScreen = false
    private var pendingWidth: Int32 = 0
    private var pendingHeight: Int32 = 0
    private var closed = false

    /// Receives configures, close requests, and preferred-scale changes from the
    /// compositor. The next commit acknowledges the latest configure.
    public var onEvent: ((NucleusDesktopWindowEvent) -> Void)?

    init(
        client: NucleusDesktopConnection,
        configuration: NucleusDesktopWindowConfiguration
    ) throws(NucleusDesktopWindowError) {
        connection = client
        guard let windowManagement = client.windowManagement else {
            throw .capabilityUnavailable
        }
        do {
            let surface = try client.createSurface()
            let xdgSurface = try windowManagement.getXdgSurface(
                surface: surface)
            let toplevel = try xdgSurface.getToplevel()
            self.surface = surface
            self.xdgSurface = xdgSurface
            self.toplevel = toplevel
            if let alphaModifier = client.alphaModifier {
                alpha = try alphaModifier.getSurface(
                    surface: surface)
            }
            // Bound before the first commit, so the compositor can send the
            // preferred scale with the initial configure.
            let surfaceScale = try NucleusDesktopSurfaceScale(client: client, surface: surface)
            self.surfaceScale = surfaceScale
            surface.requireConfigure(from: xdgSurface)
            try xdgSurface.installListener(self)
            try toplevel.installListener(self)
            try surface.stage(.metadata) { () throws(WaylandProxyError) in
                try toplevel.setTitle(title: configuration.title)
                try toplevel.setAppId(app_id: configuration.applicationID)
            }
            try surface.commit()
        } catch {
            throw .protocolFailure
        }
        surfaceScale?.onChange = { [weak self] scale in
            self?.onEvent?(.preferredScale(scale))
        }
    }

    isolated deinit {}

    /// Destroy the window's toplevel role; the surface itself is destroyed
    /// when its last owner, such as the swapchain presenting to it, releases
    /// it. Further calls do nothing.
    public func close() {
        guard !closed else { return }
        closed = true
        surface.revokeSurface()
        if let alpha {
            try? alpha.destroy()
            self.alpha = nil
        }
        surfaceScale?.destroy()
        surfaceScale = nil
        try? toplevel.destroy()
        try? xdgSurface.destroy()
    }

    /// Ask to fill the output the window is on, or to leave fullscreen. The
    /// compositor answers with a configure of the size to draw.
    package func setFullscreen(_ fullscreen: Bool) throws(WaylandProxyError) {
        if fullscreen {
            try toplevel.setFullscreen(output: nil)
        } else {
            try toplevel.unsetFullscreen()
        }
    }

    /// Declare the window's visible content as the rectangle from the surface origin to
    /// `width` by `height` logical pixels, and commit. Both must be positive.
    public func setContentGeometry(
        width: Int32,
        height: Int32
    ) throws(NucleusDesktopWindowError) {
        guard width > 0, height > 0 else {
            throw .protocolFailure
        }
        do {
            try surface.stage(.geometry) { () throws(WaylandProxyError) in
                try xdgSurface.setWindowGeometry(
                    x: 0,
                    y: 0,
                    width: width,
                    height: height)
            }
            try surface.commit()
        } catch {
            throw .protocolFailure
        }
    }

    /// Display the surface's buffer at this logical size, whatever its pixel
    /// size. A window rendering at a fractional preferred scale attaches a
    /// buffer of the logical size times that scale and sets the logical size
    /// here. Takes effect with the next commit, which presenting a buffer
    /// makes.
    ///
    /// Throws `capabilityUnavailable` when the compositor lacks
    /// `wp_viewporter` or `wp_fractional_scale_manager_v1`.
    public func setDestinationSize(
        width: Int32,
        height: Int32
    ) throws(NucleusDesktopWindowError) {
        guard let surfaceScale, surfaceScale.showsBuffersAtLogicalSize else {
            throw .capabilityUnavailable
        }
        guard width > 0, height > 0 else { throw .protocolFailure }
        do {
            try surfaceScale.setLogicalSize(width: width, height: height)
            destination = (width, height)
            try updateOpaqueRegion()
        } catch {
            throw .protocolFailure
        }
    }

    /// Only the renderer of this root can guarantee its final alpha.
    /// Unmanaged buffers and child surfaces start without coverage.
    package func setOpaqueBacking(_ opaque: Bool) throws(WaylandProxyError) {
        opaqueBacking = opaque
        try updateOpaqueRegion()
    }

    private func updateOpaqueRegion() throws(WaylandProxyError) {
        guard fullOpacity, opaqueBacking, let destination,
            let compositor = connection?.compositor
        else {
            if declaredOpaqueSize != nil {
                try surface.stage(.coverage) { () throws(WaylandProxyError) in
                    try surface.setOpaqueRegion(region: nil)
                }
                declaredOpaqueSize = nil
            }
            return
        }
        if let previous = declaredOpaqueSize, previous == destination { return }
        try surface.stage(.coverage) { () throws(WaylandProxyError) in
            let region = try compositor.createRegion()
            defer { try? region.destroy() }
            try region.add(x: 0, y: 0, width: destination.width, height: destination.height)
            try surface.setOpaqueRegion(region: region)
        }
        declaredOpaqueSize = destination
    }

    /// Queue a standard compositor-side alpha multiplier. Call `commit()` to
    /// latch it with the root surface and every synchronized descendant.
    public func setOpacity(
        _ value: Double
    ) throws(NucleusDesktopWindowError) {
        guard value.isFinite, value >= 0, value <= 1 else {
            throw .protocolFailure
        }
        guard let alpha else {
            throw .capabilityUnavailable
        }
        let factor =
            value == 1
            ? UInt32.max
            : UInt32(
                (value * Double(UInt32.max)).rounded())
        do {
            try surface.stage(.opacity) { () throws(WaylandProxyError) in
                try alpha.setMultiplier(factor: factor)
            }
            fullOpacity = factor == UInt32.max
            try updateOpaqueRegion()
        } catch {
            throw .protocolFailure
        }
    }

    /// Apply this root's pending state and every cached synchronized child
    /// transaction as one standard Wayland subtree commit.
    public func commit() throws(NucleusDesktopWindowError) {
        do {
            try surface.commit()
        } catch {
            throw .protocolFailure
        }
    }

    package func configure(
        _ proxy: WaylandBorrowedProxy<XdgSurfaceClient>,
        serial: UInt32
    ) {
        guard
            surface.decide(
                xdgSurface, serial: serial,
                acknowledge: { () throws(WaylandProxyError) in
                    try xdgSurface.ackConfigure(serial: serial)
                })
        else { return }
        isFullScreen = pendingFullScreen
        onEvent?(
            .configured(
                width: pendingWidth,
                height: pendingHeight,
                serial: serial))
    }

    package func configure(
        _ proxy: WaylandBorrowedProxy<XdgToplevelClient>,
        width: Int32,
        height: Int32,
        states: WaylandClientArrayView
    ) {
        // xdg_toplevel.state.fullscreen is 2 in xdg-shell.
        pendingFullScreen = states.copiedElements(of: UInt32.self)?.contains(2) == true
        pendingWidth = max(0, width)
        pendingHeight = max(0, height)
    }

    package func close(
        _ proxy: WaylandBorrowedProxy<XdgToplevelClient>
    ) {
        onEvent?(.closeRequested)
    }

    package func configureBounds(
        _ proxy: WaylandBorrowedProxy<XdgToplevelClient>,
        width: Int32,
        height: Int32
    ) {}

    package func wmCapabilities(
        _ proxy: WaylandBorrowedProxy<XdgToplevelClient>,
        capabilities: WaylandClientArrayView
    ) {}
}

extension NucleusDesktopWindow: XdgSurfaceEvents, XdgToplevelEvents {}

/// A popup surface, such as a menu, anchored to a rectangle within a parent window.
@MainActor
public final class NucleusDesktopPopup {
    package let surface: WaylandProxy<WlSurfaceClient>
    private let xdgSurface: WaylandProxy<XdgSurfaceClient>
    private let popup: WaylandProxy<XdgPopupClient>
    private var pendingGeometry:
        (
            x: Int32, y: Int32, width: Int32, height: Int32
        ) = (0, 0, 0, 0)
    private var closed = false

    /// Receives the compositor's placement configures and the popup's dismissal. A
    /// configure is acknowledged by the next commit.
    public var onEvent: ((NucleusDesktopPopupEvent) -> Void)?

    init(
        client: NucleusDesktopConnection,
        parent: NucleusDesktopWindow,
        configuration: NucleusDesktopPopupConfiguration
    ) throws(NucleusDesktopWindowError) {
        guard let windowManagement = client.windowManagement else {
            throw .capabilityUnavailable
        }
        do {
            let positioner = try windowManagement.createPositioner()
            try positioner.setSize(
                width: configuration.width,
                height: configuration.height)
            try positioner.setAnchorRect(
                x: configuration.anchorX,
                y: configuration.anchorY,
                width: configuration.anchorWidth,
                height: configuration.anchorHeight)
            let surface = try client.createSurface()
            let xdgSurface = try windowManagement.getXdgSurface(
                surface: surface)
            let popup = try xdgSurface.getPopup(
                parent: parent.xdgSurface,
                positioner: positioner)
            try positioner.destroy()
            self.surface = surface
            self.xdgSurface = xdgSurface
            self.popup = popup
            surface.requireConfigure(from: xdgSurface)
            try xdgSurface.installListener(self)
            try popup.installListener(self)
            try surface.commit()
        } catch {
            throw .protocolFailure
        }
    }

    isolated deinit {}

    /// Destroy the popup's role; the surface itself is destroyed when its
    /// last owner releases it. Further calls do nothing.
    public func close() {
        guard !closed else { return }
        closed = true
        surface.revokeSurface()
        try? popup.destroy()
        try? xdgSurface.destroy()
    }

    package func configure(
        _ proxy: WaylandBorrowedProxy<XdgSurfaceClient>,
        serial: UInt32
    ) {
        guard
            surface.decide(
                xdgSurface, serial: serial,
                acknowledge: { () throws(WaylandProxyError) in
                    try xdgSurface.ackConfigure(serial: serial)
                })
        else { return }
        onEvent?(
            .configured(
                x: pendingGeometry.x,
                y: pendingGeometry.y,
                width: pendingGeometry.width,
                height: pendingGeometry.height,
                serial: serial))
    }

    package func configure(
        _ proxy: WaylandBorrowedProxy<XdgPopupClient>,
        x: Int32,
        y: Int32,
        width: Int32,
        height: Int32
    ) {
        pendingGeometry = (x, y, max(0, width), max(0, height))
    }

    package func popupDone(
        _ proxy: WaylandBorrowedProxy<XdgPopupClient>
    ) {
        onEvent?(.dismissed)
    }

    package func repositioned(
        _ proxy: WaylandBorrowedProxy<XdgPopupClient>,
        token: UInt32
    ) {}
}

extension NucleusDesktopPopup: XdgSurfaceEvents, XdgPopupEvents {}

extension NucleusDesktopConnection {
    package func createWindow(
        configuration: NucleusDesktopWindowConfiguration
    ) throws(NucleusDesktopWindowError) -> NucleusDesktopWindow {
        try NucleusDesktopWindow(
            client: self,
            configuration: configuration)
    }

    package func createPopup(
        parent: NucleusDesktopWindow,
        configuration: NucleusDesktopPopupConfiguration
    ) throws(NucleusDesktopWindowError) -> NucleusDesktopPopup {
        try NucleusDesktopPopup(
            client: self,
            parent: parent,
            configuration: configuration)
    }

    package func createSubsurface(
        parent: NucleusDesktopWindow,
        configuration: NucleusDesktopSubsurfaceConfiguration = .init()
    ) throws(NucleusDesktopWindowError) -> NucleusDesktopSubsurface {
        try NucleusDesktopSubsurface(
            client: self,
            parentSurface: parent.surface,
            configuration: configuration)
    }

    package func createSubsurface(
        parent: NucleusDesktopSubsurface,
        configuration: NucleusDesktopSubsurfaceConfiguration = .init()
    ) throws(NucleusDesktopWindowError) -> NucleusDesktopSubsurface {
        try NucleusDesktopSubsurface(
            client: self,
            parentSurface: parent.surface,
            configuration: configuration)
    }
}
#endif
