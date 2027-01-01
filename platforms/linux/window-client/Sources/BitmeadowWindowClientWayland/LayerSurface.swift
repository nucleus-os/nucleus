// A wlr-layer-shell surface — the client role a shell panel (bar, dock, background, overlay)
// assigns to its wl_surface. Owns the configure handshake and the anchor/size/exclusive-zone
// policy; the actual pixels are presented by the render backend's Vulkan swapchain onto the
// wl_surface this wraps.
//
// Lifecycle: create wl_surface → get_layer_surface → set anchor/size/exclusive zone →
// commit with NO buffer (triggers the server's initial configure) → on configure, ack and
// report the size → the render backend sizes its swapchain and presents (the WSI does the
// buffer attach + commit). Resizes re-fire onConfigure.

#if os(Linux)
package import WaylandClientDispatch
import WaylandProtocolTypes

package enum BitmeadowDesktopLayer: Sendable, Equatable {
    case background
    case bottom
    case top
    case overlay
}

package struct BitmeadowDesktopLayerAnchors:
    OptionSet, Sendable, Equatable
{
    package let rawValue: UInt32

    package init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    package static let top = Self(rawValue: 1 << 0)
    package static let bottom = Self(rawValue: 1 << 1)
    package static let left = Self(rawValue: 1 << 2)
    package static let right = Self(rawValue: 1 << 3)
    package static let all: Self = [.top, .bottom, .left, .right]
}

package enum BitmeadowDesktopLayerKeyboardPolicy: Sendable, Equatable {
    case none
    case exclusive
    case onDemand
}

/// Configuration for a layer surface, decided by the panel before its first commit.
package struct BitmeadowDesktopLayerSurfaceConfiguration {
    package var layer: BitmeadowDesktopLayer
    package var anchor: BitmeadowDesktopLayerAnchors
    /// Logical size; 0 on an anchored axis means "span the anchored edges".
    package var width: UInt32
    package var height: UInt32
    /// Reserve this many logical px of work area on the anchored edge.
    /// `-1` ignores other exclusive zones and uses the complete output.
    package var exclusiveZone: Int32
    package var keyboard: BitmeadowDesktopLayerKeyboardPolicy
    package var namespace: String
    package var marginTop: Int32
    package var marginRight: Int32
    package var marginBottom: Int32
    package var marginLeft: Int32

    package init(
        layer: BitmeadowDesktopLayer,
        anchor: BitmeadowDesktopLayerAnchors,
        width: UInt32,
        height: UInt32,
        exclusiveZone: Int32,
        keyboard: BitmeadowDesktopLayerKeyboardPolicy = .none,
        namespace: String,
        marginTop: Int32 = 0,
        marginRight: Int32 = 0,
        marginBottom: Int32 = 0,
        marginLeft: Int32 = 0
    ) {
        self.layer = layer
        self.anchor = anchor
        self.width = width
        self.height = height
        self.exclusiveZone = exclusiveZone
        self.keyboard = keyboard
        self.namespace = namespace
        self.marginTop = marginTop
        self.marginRight = marginRight
        self.marginBottom = marginBottom
        self.marginLeft = marginLeft
    }

}

/// A shell surface, such as a panel or overlay, placed on a compositor layer over
/// `zwlr_layer_shell_v1` and anchored to output edges.
@MainActor
@safe package final class BitmeadowDesktopLayerSurface {
    package let wlSurface: WaylandProxy<WlSurfaceClient>
    package let layerSurface: WaylandProxy<ZwlrLayerSurfaceV1Client>
    package let config: BitmeadowDesktopLayerSurfaceConfiguration
    /// The output this panel is on (nil = compositor picks).
    package let output: BitmeadowDesktopOutput?
    /// The scale the panel renders at and the logical size its buffer shows
    /// at. A scale change delivers the last configure again, so the panel
    /// renders at the new scale.
    package let scale: BitmeadowDesktopSurfaceScale

    /// The last configured logical size.
    package private(set) var configuredWidth: UInt32 = 0
    package private(set) var configuredHeight: UInt32 = 0

    /// Fired on each configure with the negotiated logical size. The render backend sizes
    /// its swapchain and presents in response.
    package var onConfigure: ((UInt32, UInt32) -> Void)?
    /// Fired when the compositor destroys the surface (output removed, session end).
    package var onClosed: (() -> Void)?

    private var configured = false

    package init?(
        client: BitmeadowDesktopConnection, config: BitmeadowDesktopLayerSurfaceConfiguration,
        output: BitmeadowDesktopOutput?
    ) {
        guard let layerShell = client.layerShell,
            let surface = try? client.createSurface()
        else {
            return nil
        }
        wlSurface = surface
        self.config = config
        self.output = output

        guard
            let layerSurface = try? layerShell.getLayerSurface(
                surface: surface,
                output: output?.proxy,
                layer: config.layer.protocolValue,
                namespace: config.namespace)
        else {
            return nil
        }
        self.layerSurface = layerSurface
        surface.requireConfigure(from: layerSurface)

        do {
            scale = try BitmeadowDesktopSurfaceScale(
                client: client, surface: surface,
                integerScale: { [weak output] in output?.scale ?? 1 })
            try surface.stage(.metadata) { () throws(WaylandProxyError) in
                try layerSurface.setAnchor(anchor: config.anchor.protocolValue)
                try layerSurface.setSize(
                    width: config.width,
                    height: config.height)
                try layerSurface.setExclusiveZone(
                    zone: config.exclusiveZone)
                try layerSurface.setMargin(
                    top: config.marginTop,
                    right: config.marginRight,
                    bottom: config.marginBottom,
                    left: config.marginLeft)
                try layerSurface.setKeyboardInteractivity(
                    keyboard_interactivity: config.keyboard.protocolValue)
            }
            try layerSurface.installListener(self)
            try surface.commit()
        } catch {
            return nil
        }
        scale.onChange = { [weak self] _ in
            guard let self, configured else { return }
            onConfigure?(configuredWidth, configuredHeight)
        }
    }

    /// Update the reserved work area (e.g. when the bar height changes).
    package func setExclusiveZone(_ zone: Int32) {
        try? wlSurface.stage(.layer) { () throws(WaylandProxyError) in
            try layerSurface.setExclusiveZone(zone: zone)
        }
        try? wlSurface.commit()
    }

    /// Destroy the layer role now, so the compositor unmaps the surface even
    /// while something still holds it. Releasing the layer surface does the
    /// same; the Wayland surface is destroyed with its last owner.
    package func destroy() {
        wlSurface.revokeSurface()
        scale.destroy()
        try? layerSurface.destroy()
    }
}

extension BitmeadowDesktopLayer {
    fileprivate var protocolValue: ZwlrLayerShellV1Layer {
        switch self {
        case .background: .background
        case .bottom: .bottom
        case .top: .top
        case .overlay: .overlay
        }
    }
}

extension BitmeadowDesktopLayerAnchors {
    fileprivate var protocolValue: ZwlrLayerSurfaceV1Anchor {
        var value: ZwlrLayerSurfaceV1Anchor = []
        if contains(.top) { value.insert(.top) }
        if contains(.bottom) { value.insert(.bottom) }
        if contains(.left) { value.insert(.left) }
        if contains(.right) { value.insert(.right) }
        return value
    }
}

extension BitmeadowDesktopLayerKeyboardPolicy {
    fileprivate var protocolValue: ZwlrLayerSurfaceV1KeyboardInteractivity {
        switch self {
        case .none: .none
        case .exclusive: .exclusive
        case .onDemand: .onDemand
        }
    }
}

extension BitmeadowDesktopLayerSurface: ZwlrLayerSurfaceV1Events {
    package func configure(
        _ proxy: WaylandBorrowedProxy<ZwlrLayerSurfaceV1Client>, serial: UInt32, width: UInt32,
        height: UInt32
    ) {
        guard
            wlSurface.decide(
                layerSurface, serial: serial,
                acknowledge: { () throws(WaylandProxyError) in
                    try layerSurface.ackConfigure(serial: serial)
                })
        else { return }
        configured = true
        configuredWidth = width
        configuredHeight = height
        onConfigure?(width, height)
    }
    package func closed(_ proxy: WaylandBorrowedProxy<ZwlrLayerSurfaceV1Client>) {
        wlSurface.revokeSurface()
        onClosed?()
    }
}
#endif
