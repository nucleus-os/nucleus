import BitmeadowGraphics
import BitmeadowWindowing
import Testing

@testable import CompositorWaylandRuntime

@Suite struct SurfaceCommitGeometryTests {
    @Test func viewportDestinationAndBufferTransformResolveOnceAtCommit() {
        let pixels = BufferPixelSize(width: 2400, height: 1600)
        var mapping = SurfaceBufferMapping(pixels: pixels, scale: 2, transform: .none)
        #expect(
            mapping.logicalSize(destination: nil) == SurfaceLogicalSize(width: 1200, height: 800))
        mapping.transform = .quarter
        #expect(
            mapping.logicalSize(destination: nil) == SurfaceLogicalSize(width: 800, height: 1200))
        #expect(
            mapping.logicalSize(destination: WlSize(width: 1000, height: 700))
                == SurfaceLogicalSize(width: 1000, height: 700))
        // A crop alone sizes the surface.
        mapping.viewportSource = WlFRect(x: 10, y: 20, width: 300, height: 400)
        #expect(
            mapping.logicalSize(destination: nil) == SurfaceLogicalSize(width: 300, height: 400))
    }

    /// A crop is in points of the upright picture, and what is sampled in
    /// pixels of the buffer as the client stored it.
    @Test func aCropFindsItsPixelsInAScaledTurnedBuffer() {
        func shown(_ transform: BufferTransform) -> WlFRect {
            SurfaceBufferMapping(
                pixels: transform.swapsAxes
                    ? BufferPixelSize(width: 80, height: 200)
                    : BufferPixelSize(width: 200, height: 80),
                scale: 2, transform: transform,
                viewportSource: WlFRect(x: 5, y: 10, width: 20, height: 15)
            ).shown
        }
        #expect(shown(.none) == WlFRect(x: 10, y: 20, width: 40, height: 30))
        #expect(shown(.quarter) == WlFRect(x: 20, y: 150, width: 30, height: 40))
        #expect(shown(.half) == WlFRect(x: 150, y: 30, width: 40, height: 30))
        #expect(shown(.threeQuarters) == WlFRect(x: 30, y: 10, width: 30, height: 40))
        #expect(shown(.mirrored) == WlFRect(x: 150, y: 20, width: 40, height: 30))
        #expect(shown(.mirroredQuarter) == WlFRect(x: 20, y: 10, width: 30, height: 40))
        #expect(shown(.mirroredHalf) == WlFRect(x: 10, y: 30, width: 40, height: 30))
        #expect(shown(.mirroredThreeQuarters) == WlFRect(x: 30, y: 150, width: 30, height: 40))
    }

    /// Cursor pictures reach the display outside the renderer. The upright
    /// picture is three pixels wide, two high and numbered in reading order.
    @Test func pixelsTurnUprightAndCrop() {
        func upright(_ stored: [UInt8], _ transform: BufferTransform, crop: WlFRect? = nil)
            -> [UInt8]
        {
            let result = SurfaceBufferMapping(
                pixels: transform.swapsAxes
                    ? BufferPixelSize(width: 2, height: 3) : BufferPixelSize(width: 3, height: 2),
                scale: 1, transform: transform, viewportSource: crop
            ).uprightPixels(stored.flatMap { [$0, $0, $0, 255] })
            #expect(result.pixels.count == Int(result.width * result.height) * 4)
            return stride(from: 0, to: result.pixels.count, by: 4).map { result.pixels[$0] }
        }
        let picture: [UInt8] = [1, 2, 3, 4, 5, 6]
        #expect(upright(picture, .none) == picture)
        #expect(upright([3, 6, 2, 5, 1, 4], .quarter) == picture)
        #expect(upright([6, 5, 4, 3, 2, 1], .half) == picture)
        #expect(upright([4, 1, 5, 2, 6, 3], .threeQuarters) == picture)
        #expect(upright([3, 2, 1, 6, 5, 4], .mirrored) == picture)
        #expect(upright([1, 4, 2, 5, 3, 6], .mirroredQuarter) == picture)
        #expect(upright([4, 5, 6, 1, 2, 3], .mirroredHalf) == picture)
        #expect(upright([6, 3, 5, 2, 4, 1], .mirroredThreeQuarters) == picture)
        let corner = WlFRect(x: 1, y: 1, width: 2, height: 1)
        #expect(upright([3, 6, 2, 5, 1, 4], .quarter, crop: corner) == [5, 6])
    }

    /// A viewport that only sizes the surface, as fractional-scale clients
    /// set even at scale 1, or whose source is the whole buffer, shows the
    /// buffer as it is; a crop or a transform does not.
    @Test func onlyACropOrATransformRemapsTheBuffer() {
        let pixels = BufferPixelSize(width: 3840, height: 2160)
        func remaps(
            _ source: WlFRect?, scale: Int32 = 1, transform: BufferTransform = .none
        ) -> Bool {
            SurfaceBufferMapping(
                pixels: pixels, scale: scale, transform: transform, viewportSource: source
            ).remapsBuffer
        }
        #expect(!remaps(nil))
        #expect(!remaps(WlFRect(x: 0, y: 0, width: 3840, height: 2160)))
        #expect(!remaps(WlFRect(x: 0, y: 0, width: 1920, height: 1080), scale: 2))
        #expect(remaps(WlFRect(x: 0, y: 0, width: 1920, height: 1080)))
        #expect(remaps(WlFRect(x: 8, y: 0, width: 3832, height: 2160)))
        #expect(remaps(nil, transform: .half))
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
