import BitmeadowGraphics
import Testing

@testable import CompositorWaylandRuntime

// wl_pointer.set_cursor SHM path — the alpha handling and stride repack that turn a client
// cursor surface's snapshot into tight ARGB8888 for the cursor plane.
@Suite struct CursorShmRepackTests {
    @Test func xrgbCursorIgnoresUnusedByte() {
        var pixels: [UInt8] = [1, 2, 3, 0, 4, 5, 6, 73]
        PointerCursorSurface.forceOpaque(&pixels)
        #expect(pixels == [1, 2, 3, 255, 4, 5, 6, 255])
    }

    /// The same half-covered and opaque colors, stored in each way a client
    /// can declare: 200, 100 and 0, whose light halves to 146, 72 and 0.
    @Test func everyAlphaModeBecomesTheOneThePlaneBlends() {
        let shown: [UInt8] = [100, 50, 0, 128, 200, 100, 0, 255, 0, 0, 0, 0]
        for (alpha, stored) in [
            (SurfaceAlpha.premultiplied, shown),
            (.straight, [200, 100, 0, 128, 200, 100, 0, 255, 90, 90, 90, 0]),
            (.premultipliedLight, [146, 72, 0, 128, 200, 100, 0, 255, 0, 0, 0, 0]),
        ] {
            var pixels = stored
            PointerCursorSurface.premultiply(&pixels, from: alpha)
            #expect(
                zip(pixels, shown).allSatisfy { abs(Int($0) - Int($1)) <= 1 },
                "\(alpha): \(pixels)")
        }
    }

    @Test func stripsStridePadding() {
        // 2×2, stride 12 (8 bytes of pixels + 4 bytes padding per row).
        let w = 2
        let h = 2
        let stride = 12
        var src = [UInt8](repeating: 0, count: stride * h)
        for i in 0..<8 { src[i] = UInt8(i + 1) }  // row 0 pixels
        for i in 0..<8 { src[stride + i] = UInt8(i + 100) }  // row 1 pixels (after padding)
        let out = PointerCursorSurface.repackTightARGB(
            source: src.span, width: w, height: h, sourceStride: stride)
        #expect(out.count == w * h * 4)  // 16 — tight, no padding
        #expect(Array(out[0..<8]) == (1...8).map { UInt8($0) })
        #expect(Array(out[8..<16]) == (100..<108).map { UInt8($0) })
    }

    @Test func tightSourceIsCopiedVerbatim() {
        let w = 3
        let h = 1
        let stride = 12  // 3*4 == 12, already tight
        let src = (0..<12).map { UInt8($0) }
        let out = PointerCursorSurface.repackTightARGB(
            source: src.span, width: w, height: h, sourceStride: stride)
        #expect(out == src)
    }

    @Test func rejectsUndersizedStrideWithoutOverread() {
        // stride < width*4 is invalid; return a zero-filled tight buffer, never over-read.
        let src = [UInt8](repeating: 9, count: 4)
        let out = PointerCursorSurface.repackTightARGB(
            source: src.span, width: 4, height: 1, sourceStride: 4)  // needs 16 > 4
        #expect(out.count == 16)
        #expect(out.allSatisfy { $0 == 0 })
    }

    @Test func shortSourceStopsPerRowWithoutOverread() {
        // 2 rows requested, source holds only 1.5 rows: row 0 copied, row 1 left zero.
        let w = 2
        let h = 2
        let stride = 8  // tight
        let src = [UInt8](repeating: 7, count: 8 + 4)  // one full row + a partial second
        let out = PointerCursorSurface.repackTightARGB(
            source: src.span, width: w, height: h, sourceStride: stride)
        #expect(out.count == 16)
        #expect(Array(out[0..<8]).allSatisfy { $0 == 7 })  // row 0 copied
        #expect(Array(out[8..<16]).allSatisfy { $0 == 0 })  // row 1 source absent → zero
    }

    @Test func zeroDimensionsYieldEmptyNoCrash() {
        let empty = [UInt8]()
        let out = PointerCursorSurface.repackTightARGB(
            source: empty.span, width: 0, height: 0, sourceStride: 0)
        #expect(out.isEmpty)
    }
}
