import Layers
import BitmeadowGraphics
import BitmeadowWindowing
import Testing
import WaylandServer

@testable import CompositorWaylandRuntime

/// Where a commit's damage lands on its surface.
struct SurfaceContentDamageTests {
    private func damage(
        surface: [WlRect] = [], buffer: [WlRect] = [], pixels: (Int32, Int32) = (200, 100),
        logical: (Double, Double) = (200, 100), scale: Int32 = 1,
        transform: BufferTransform = .none,
        source: WlFRect? = nil
    ) -> [GeometryRect]? {
        surfaceContentDamage(
            surface: surface, buffer: buffer,
            mapping: SurfaceBufferMapping(
                pixels: BufferPixelSize(width: UInt32(pixels.0), height: UInt32(pixels.1)),
                scale: scale, transform: transform, viewportSource: source),
            logical: SurfaceLogicalSize(width: logical.0, height: logical.1))
    }

    @Test func separateRectanglesStaySeparate() {
        let corners = [
            WlRect(x: 0, y: 0, width: 4, height: 4), WlRect(x: 190, y: 90, width: 10, height: 10),
        ]
        let expected = [
            GeometryRect(x: 0, y: 0, width: 5, height: 5),
            GeometryRect(x: 189, y: 89, width: 11, height: 11),
        ]
        #expect(damage(surface: corners) == expected)
        #expect(damage(buffer: corners) == expected)
    }

    @Test func bufferDamageFollowsTheScaleAndTheViewport() {
        let rect = WlRect(x: 21, y: 40, width: 10, height: 10)
        // Two buffer pixels to a point: 10.5...15.5 by 20...25.
        #expect(
            damage(buffer: [rect], logical: (100, 50), scale: 2)
                == [GeometryRect(x: 9, y: 19, width: 8, height: 7)])
        // Four points to a buffer pixel, whose neighbours blend that far.
        #expect(
            damage(
                buffer: [rect], logical: (200, 80),
                source: WlFRect(x: 20, y: 40, width: 50, height: 20))
                == [GeometryRect(x: 0, y: 0, width: 48, height: 44)])
    }

    /// The buffer's damage turns with its picture; the surface's is upright.
    @Test func damageFollowsATurnedBuffer() {
        let rect = WlRect(x: 10, y: 20, width: 30, height: 40)
        #expect(
            damage(buffer: [rect], logical: (100, 200), transform: .quarter)
                == [GeometryRect(x: 39, y: 9, width: 42, height: 32)])
        #expect(
            damage(surface: [rect], logical: (100, 200), transform: .quarter)
                == [GeometryRect(x: 9, y: 19, width: 32, height: 42)])
        #expect(
            damage(
                buffer: [rect], logical: (100, 50), scale: 2, transform: .half,
                source: WlFRect(x: 0, y: 0, width: 100, height: 50))
                == [GeometryRect(x: 79, y: 19, width: 17, height: 22)])
    }

    @Test func damageThatCannotBePlacedCoversTheSurface() {
        #expect(damage() == nil)
        #expect(damage(surface: [SurfaceDamage.whole]) == nil)
        #expect(damage(surface: [WlRect(x: 500, y: 0, width: 5, height: 5)]) == nil)
    }
}
