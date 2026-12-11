import NucleusCompositorDrmC
import Testing

@testable import NucleusCompositorRendererLinux
@testable import NucleusRenderer

// Legacy color properties held at identity, and the cursor-plane placement
// math + pixel packing. Hardware-independent.
@Suite struct DrmColorCursorTests {
    /// The legacy color properties go to identity on every commit, clearing
    /// a ramp another compositor or a gamma tool left on the CRTC.
    @Test func legacyColorPropertiesStayIdentity() {
        var builder = AtomicRequestBuilder()!
        let props = AtomicProps(
            connBroadcastRgb: 50, connMaxBpc: 54, linkBitsPerComponent: 12, crtcGammaLut: 51,
            crtcDegammaLut: 0, crtcCtm: 52, planeColorRange: 53)
        LegacyColorState.addIdentity(
            into: &builder, connectorId: 1, planeId: 2, crtcId: 3,
            props: props, includePlaneState: true)
        // Broadcast RGB + max bpc + COLOR_RANGE + GAMMA_LUT + CTM; DEGAMMA_LUT's
        // id 0 is skipped.
        #expect(builder.count == 5)
        #expect(builder.entries.contains { $0.label == "connector.max bpc" && $0.value == 12 })
        #expect(
            builder.entries.contains { $0.label == "crtc.GAMMA_LUT" && $0.value == 0 }
                && builder.entries.contains { $0.label == "crtc.CTM" && $0.value == 0 })
        #expect(
            builder.entries.contains {
                $0.label == "connector.Broadcast RGB" && $0.value == 1
            })
        var withoutPlane = AtomicRequestBuilder()!
        LegacyColorState.addIdentity(
            into: &withoutPlane, connectorId: 1, planeId: 2, crtcId: 3,
            props: props, includePlaneState: false)
        #expect(
            withoutPlane.count == 4
                && !withoutPlane.entries.contains { $0.label == "plane.COLOR_RANGE" })
    }

    @Test func cursorPlacement() {
        let rect = OutputRect(x: 0, y: 0, width: 1920, height: 1080)
        // In-bounds, scale 1, hotspot (4,4): crtc = cursor - hotspot.
        if let p = cursorPlanePlacement(
            rect: rect, fractionalScale: 1.0,
            cursorX: 100, cursorY: 200, hotspotX: 4, hotspotY: 4,
            width: 64, height: 64)
        {
            #expect(p.crtcX == 96 && p.crtcY == 196, "cursor-position")
            #expect(
                p.srcW == UInt64(64) << 16 && p.srcH == UInt64(64) << 16, "cursor-src-fixed-point")
            #expect(p.crtcW == 64 && p.crtcH == 64, "cursor-crtc-size")
        } else {
            Issue.record("cursor-position")
        }

        // Fractional scale 2.0 scales the device-pixel position.
        if let p = cursorPlanePlacement(
            rect: rect, fractionalScale: 2.0,
            cursorX: 100, cursorY: 50, hotspotX: 0, hotspotY: 0,
            width: 64, height: 64)
        {
            #expect(p.crtcX == 200 && p.crtcY == 100, "cursor-scale")
        } else {
            Issue.record("cursor-scale")
        }

        // Offset output rect: position is relative to the rect origin.
        let offset = OutputRect(x: 1920, y: 0, width: 1920, height: 1080)
        if let p = cursorPlanePlacement(
            rect: offset, fractionalScale: 1.0,
            cursorX: 2020, cursorY: 10, hotspotX: 0, hotspotY: 0,
            width: 64, height: 64)
        {
            #expect(p.crtcX == 100, "cursor-rect-relative")
        } else {
            Issue.record("cursor-rect-relative")
        }

        // Out of bounds → nil.
        #expect(
            cursorPlanePlacement(
                rect: rect, fractionalScale: 1.0,
                cursorX: 5000, cursorY: 10, hotspotX: 0, hotspotY: 0,
                width: 64, height: 64) == nil, "cursor-out-of-bounds")
        #expect(
            cursorPlanePlacement(
                rect: rect, fractionalScale: 1.0,
                cursorX: 10, cursorY: -5, hotspotX: 0, hotspotY: 0,
                width: 64, height: 64) == nil, "cursor-negative-oob")
    }

    @Test func cursorPixelPacking() {
        // 2x2 ARGB source into a 4-wide (stride 16) 2-tall dest: rows copied,
        // remainder zero.
        let src: [UInt8] = [
            1, 2, 3, 4, 5, 6, 7, 8,  // row 0: 2 px
            9, 10, 11, 12, 13, 14, 15, 16,  // row 1: 2 px
        ]
        let packed = packCursorPixels(
            source: src, sourceWidth: 2, sourceHeight: 2,
            destinationStride: 16, destinationWidth: 4, destinationHeight: 2)
        #expect(packed.count == 32, "pack-size")
        #expect(Array(packed[0..<8]) == [1, 2, 3, 4, 5, 6, 7, 8], "pack-row0")
        #expect(Array(packed[8..<16]) == [0, 0, 0, 0, 0, 0, 0, 0], "pack-row0-remainder-zero")
        #expect(Array(packed[16..<24]) == [9, 10, 11, 12, 13, 14, 15, 16], "pack-row1")
        // Larger source than dest clamps to dest dimensions.
        let big = [UInt8](repeating: 0xAB, count: 4 * 4 * 4)  // 4x4 px
        let clamped = packCursorPixels(
            source: big, sourceWidth: 4, sourceHeight: 4,
            destinationStride: 8, destinationWidth: 2, destinationHeight: 2)
        #expect(
            clamped.count == 16 && clamped.allSatisfy { $0 == 0xAB }, "pack-clamp-larger-source")
    }
}
