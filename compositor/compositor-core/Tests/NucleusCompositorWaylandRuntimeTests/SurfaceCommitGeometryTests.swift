import NucleusGraphics
import NucleusWindowing
import Testing

@testable import NucleusCompositorWaylandRuntime

@Suite struct SurfaceCommitGeometryTests {
    @Test func viewportDestinationAndBufferTransformResolveOnceAtCommit() {
        let pixels = BufferPixelSize(width: 2400, height: 1600)
        #expect(
            resolveSurfaceLogicalSize(
                pixels: pixels, bufferScale: 2, bufferTransform: 0,
                viewportDestination: nil) == SurfaceLogicalSize(width: 1200, height: 800))
        #expect(
            resolveSurfaceLogicalSize(
                pixels: pixels, bufferScale: 2, bufferTransform: 1,
                viewportDestination: nil) == SurfaceLogicalSize(width: 800, height: 1200))
        #expect(
            resolveSurfaceLogicalSize(
                pixels: pixels, bufferScale: 2, bufferTransform: 1,
                viewportDestination: WlSize(width: 1000, height: 700))
                == SurfaceLogicalSize(width: 1000, height: 700))
    }

    /// A viewport that only sizes the surface, as fractional-scale clients
    /// set even at scale 1, or whose source is the whole buffer, shows the
    /// buffer as it is; a crop or a transform does not.
    @Test func onlyACropOrATransformRemapsTheBuffer() {
        let pixels = BufferPixelSize(width: 3840, height: 2160)
        func remaps(_ source: WlFRect?, scale: Int32 = 1, transform: Int32 = 0) -> Bool {
            surfaceRemapsBuffer(
                pixels: pixels, bufferScale: scale, bufferTransform: transform,
                viewportSource: source)
        }
        #expect(!remaps(nil))
        #expect(!remaps(WlFRect(x: 0, y: 0, width: 3840, height: 2160)))
        #expect(!remaps(WlFRect(x: 0, y: 0, width: 1920, height: 1080), scale: 2))
        #expect(remaps(WlFRect(x: 0, y: 0, width: 1920, height: 1080)))
        #expect(remaps(WlFRect(x: 8, y: 0, width: 3832, height: 2160)))
        #expect(remaps(nil, transform: 2))
    }

    @Test func implicitXdgWindowGeometryUsesTheCommittedSurfaceExtent() {
        #expect(
            xdgCommittedContentSize(
                windowGeometry: nil,
                surfaceLogicalWidth: 1280,
                surfaceLogicalHeight: 720
            ) == XdgCommittedContentSize(width: 1280, height: 720))
    }

    @Test func explicitXdgWindowGeometrySelectsTheVisibleSubrectangle() {
        #expect(
            xdgCommittedContentSize(
                windowGeometry: WlRect(x: 8, y: 12, width: 960, height: 540),
                surfaceLogicalWidth: 1280,
                surfaceLogicalHeight: 720
            ) == XdgCommittedContentSize(width: 960, height: 540))
    }
}
