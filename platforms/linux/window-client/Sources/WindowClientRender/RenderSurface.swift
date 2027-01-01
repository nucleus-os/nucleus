#if os(Linux)
internal import BitmeadowGraphics
internal import BitmeadowWindowClientWayland
internal import WaylandClientDispatch

struct SurfaceRoutes: Sendable {
    let surface: WaylandRenderReference<WlSurfaceClient>
    let dmaBuf: WaylandRenderReference<ZwpLinuxDmabufV1Client>
    let syncobj: WaylandRenderReference<WpLinuxDrmSyncobjManagerV1Client>?
    let syncSurface: WaylandRenderReference<WpLinuxDrmSyncobjSurfaceV1Client>?
    let presentation: WaylandRenderReference<WpPresentationClient>?
    let compositor: WaylandRenderReference<WlCompositorClient>?
    let color: WaylandRenderReference<WpColorManagementSurfaceV1Client>?
}

struct SurfaceConfiguration: Sendable {
    var width, height: Int32
    var x = 0.0, y = 0.0
    var logicalWidth, logicalHeight, scale: Double
    var tranches: [BitmeadowDesktopDmaBufTranche]
    var opaque: (width: Int32, height: Int32)?
    var description: WaylandRenderReference<WpImageDescriptionV1Client>?
    var color: OutputColorState?
    var headroom: Float = 1

    /// Wayland opaque regions are in surface coordinates, independent of the
    /// render scale. Decline coverage when the destination is ambiguous.
    var logicalDestination: (width: Int32, height: Int32)? {
        guard let w = Int32(exactly: logicalWidth), let h = Int32(exactly: logicalHeight),
            w > 0, h > 0
        else { return nil }
        return (w, h)
    }
}

#endif
