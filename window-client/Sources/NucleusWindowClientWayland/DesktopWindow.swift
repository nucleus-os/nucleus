#if os(Linux)
import Glibc
public import NucleusAppHostProtocols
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
    private var alpha: WaylandProxy<WpAlphaModifierSurfaceV1Client>?
    private var fractionalScale: WaylandProxy<WpFractionalScaleV1Client>?
    private var viewport: WaylandProxy<WpViewportClient>?
    private var pendingWidth: Int32 = 0
    private var pendingHeight: Int32 = 0
    private var presentationFrameCallback: WaylandProxy<WlCallbackClient>?
    private var presentationFrameCompletion: (@MainActor @Sendable (UInt64) -> Void)?
    private var presentationFrameTimestamp =
        NucleusPresentationFrameTimestamp()
    private var closed = false

    /// Receives configures, close requests, and preferred-scale changes from the
    /// compositor. A configure is acknowledged before it is delivered.
    public var onEvent: ((NucleusDesktopWindowEvent) -> Void)?

    init(
        client: NucleusDesktopConnection,
        configuration: NucleusDesktopWindowConfiguration
    ) throws(NucleusDesktopWindowError) {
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
            // Both exist before the first commit, so the compositor can send
            // the preferred scale with the initial configure.
            if let manager = client.fractionalScale, let viewporter = client.viewporter {
                let fractionalScale = try manager.getFractionalScale(surface: surface)
                try fractionalScale.installListener(self)
                self.fractionalScale = fractionalScale
                viewport = try viewporter.getViewport(surface: surface)
            }
            try xdgSurface.installListener(self)
            try toplevel.installListener(self)
            try toplevel.setTitle(title: configuration.title)
            try toplevel.setAppId(app_id: configuration.applicationID)
            try surface.commit()
        } catch {
            throw .protocolFailure
        }
    }

    isolated deinit {}

    /// Destroy the window and its surface, cancelling any pending presentation frame.
    /// Further calls do nothing.
    public func close() {
        guard !closed else { return }
        closed = true
        cancelPresentationFrame()
        if let alpha {
            try? alpha.destroy()
            self.alpha = nil
        }
        try? fractionalScale?.destroy()
        fractionalScale = nil
        try? viewport?.destroy()
        viewport = nil
        try? toplevel.destroy()
        try? xdgSurface.destroy()
        try? surface.destroy()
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
            try xdgSurface.setWindowGeometry(
                x: 0,
                y: 0,
                width: width,
                height: height)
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
        guard let viewport else { throw .capabilityUnavailable }
        guard width > 0, height > 0 else { throw .protocolFailure }
        do {
            try viewport.setDestination(width: width, height: height)
        } catch {
            throw .protocolFailure
        }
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
            try alpha.setMultiplier(factor: factor)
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

    /// Ask the compositor for a frame callback and commit the surface. `completion` runs
    /// once, on the main actor, with the frame time in monotonic-clock nanoseconds.
    ///
    /// Throws `protocolFailure` when the window is closed or a request is already pending.
    public func requestPresentationFrame(
        _ completion: @escaping @MainActor @Sendable (UInt64) -> Void
    ) throws(NucleusDesktopWindowError) {
        guard !closed, presentationFrameCallback == nil else {
            throw .protocolFailure
        }
        do {
            let callback = try surface.frame()
            try callback.installListener(self)
            presentationFrameCompletion = completion
            presentationFrameCallback = callback
            try surface.commit()
        } catch {
            presentationFrameCompletion = nil
            presentationFrameCallback = nil
            throw .protocolFailure
        }
    }

    /// Drop the pending presentation frame request so its completion never runs.
    public func cancelPresentationFrame() {
        presentationFrameCompletion = nil
        presentationFrameCallback = nil
    }

    package func withUnsafeNativeSurface<Result>(
        _ body: (OpaquePointer) throws -> Result
    ) throws -> Result {
        try unsafe surface.withUnsafeNativeProxy(body)
    }

    package func configure(
        _ proxy: WaylandBorrowedProxy<XdgSurfaceClient>,
        serial: UInt32
    ) {
        try? xdgSurface.ackConfigure(serial: serial)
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
        pendingWidth = max(0, width)
        pendingHeight = max(0, height)
    }

    package func close(
        _ proxy: WaylandBorrowedProxy<XdgToplevelClient>
    ) {
        onEvent?(.closeRequested)
    }

    // swift-format-ignore: AlwaysUseLowerCamelCase
    package func done(
        _ proxy: WaylandBorrowedProxy<WlCallbackClient>,
        callback_data callbackData: UInt32
    ) {
        guard presentationFrameCallback != nil else { return }
        let completion = presentationFrameCompletion
        presentationFrameCompletion = nil
        presentationFrameCallback = nil

        var timestamp = timespec(tv_sec: 0, tv_nsec: 0)
        let observedNanoseconds =
            if unsafe clock_gettime(CLOCK_MONOTONIC, &timestamp) == 0 {
                UInt64(timestamp.tv_sec) * 1_000_000_000
                    + UInt64(timestamp.tv_nsec)
            } else {
                UInt64(callbackData) * 1_000_000
            }
        completion?(
            presentationFrameTimestamp.resolve(
                protocolMilliseconds: callbackData,
                observedMonotonicNanoseconds: observedNanoseconds))
    }

    package func preferredScale(
        _ proxy: WaylandBorrowedProxy<WpFractionalScaleV1Client>,
        scale: UInt32
    ) {
        guard scale > 0 else { return }
        onEvent?(.preferredScale(Double(scale) / 120))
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

extension NucleusDesktopWindow: NucleusPresentationFrameSource {}
extension NucleusDesktopWindow:
    WlCallbackEvents, XdgSurfaceEvents, XdgToplevelEvents,
    WpFractionalScaleV1Events
{}

/// A popup surface, such as a menu, anchored to a rectangle within a parent window.
@MainActor
public final class NucleusDesktopPopup {
    private let surface: WaylandProxy<WlSurfaceClient>
    private let xdgSurface: WaylandProxy<XdgSurfaceClient>
    private let popup: WaylandProxy<XdgPopupClient>
    private var pendingGeometry:
        (
            x: Int32, y: Int32, width: Int32, height: Int32
        ) = (0, 0, 0, 0)
    private var closed = false

    /// Receives the compositor's placement configures and the popup's dismissal. A
    /// configure is acknowledged before it is delivered.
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
            try xdgSurface.installListener(self)
            try popup.installListener(self)
            try surface.commit()
        } catch {
            throw .protocolFailure
        }
    }

    isolated deinit {}

    /// Destroy the popup and its surface. Further calls do nothing.
    public func close() {
        guard !closed else { return }
        closed = true
        try? popup.destroy()
        try? xdgSurface.destroy()
        try? surface.destroy()
    }

    package func withUnsafeNativeSurface<Result>(
        _ body: (OpaquePointer) throws -> Result
    ) throws -> Result {
        try unsafe surface.withUnsafeNativeProxy(body)
    }

    package func configure(
        _ proxy: WaylandBorrowedProxy<XdgSurfaceClient>,
        serial: UInt32
    ) {
        try? xdgSurface.ackConfigure(serial: serial)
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
