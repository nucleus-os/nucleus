import BitmeadowGraphics
import WaylandServer
import WaylandServerDispatch

/// The applied core content state of one wl_surface. Surface-adjacent protocol
/// state is direct `WlSurface` storage so nested mutation reaches it without a
/// forwarding copy. The pending → transaction → current ownership progression
/// remains singular for buffers, geometry, and render identity.
struct SurfaceCurrentState {
    var buffer: WaylandResourceReference<WlBufferServer>?
    var bufferPixelSize = BufferPixelSize()
    var bufferUse: SurfaceBufferUse?
    var cursorImage: (pixels: [UInt8], width: UInt32, height: UInt32)?

    var bufferScale: Int32 = 1
    var bufferTransform = BufferTransform.none
    var opaqueRegion: RegionSnapshot?
    var inputRegion: RegionSnapshot?
    var offsetX: Int32 = 0
    var offsetY: Int32 = 0
    var committed = false

    var logicalWidth: Double = 0
    var logicalHeight: Double = 0

    var renderClientSurfaceID: UInt32 = 0
    var renderContentGeneration: UInt64 = 0
    var bufferGeneration: UInt64 = 0
}
