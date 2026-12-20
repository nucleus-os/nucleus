#if os(Linux)
internal import NucleusGraphics
internal import NucleusWindowClientWayland
internal import WaylandClientDispatch

struct SurfaceRoutes: Sendable {
    let surface: WaylandRenderReference<WlSurfaceClient>
    let dmaBuf: WaylandRenderReference<ZwpLinuxDmabufV1Client>
    let syncobj: WaylandRenderReference<WpLinuxDrmSyncobjManagerV1Client>?
    let syncSurface: WaylandRenderReference<WpLinuxDrmSyncobjSurfaceV1Client>?
    let timer: WaylandRenderReference<WpCommitTimerV1Client>?
    let presentation: WaylandRenderReference<WpPresentationClient>?
    let compositor: WaylandRenderReference<WlCompositorClient>?
    let color: WaylandRenderReference<WpColorManagementSurfaceV1Client>?
}

struct SurfaceConfiguration: Sendable {
    var width, height: Int32
    var x = 0.0, y = 0.0
    var logicalWidth, logicalHeight, scale: Double
    var tranches: [NucleusDesktopDmaBufTranche]
    var opaque: (width: Int32, height: Int32)?
    var description: WaylandRenderReference<WpImageDescriptionV1Client>?
    var color: OutputColorState?
    var headroom: Float = 1
}

#endif
